import Foundation

// Huawei workout trajectory files (Gadgetbridge devices/huawei/HuaweiGpsParser.java and HuaweiPdrParser.java, AGPL-3.0).
// The files arrive through the file-download protocol (not part of this port): "<workoutNumber>_gps.bin" and
// "<workoutNumber>_pdr.bin", named in HuaweiWorkoutFiles. The workout count's trajectoriesData flag says whether
// they exist. Both files are little-endian with a 32-byte header that is skipped.
//
// Ported arithmetic, including two known Gadgetbridge quirks kept on purpose so output matches Gadgetbridge:
//   - the record loop runs while `remaining > recordSize` (a final record that ends exactly at the end of the
//     file is not decoded);
//   - the cumulative lat/lon start from the start coordinate, which is then added again, an offset of about
//     start_radians / R, roughly 1 m. Earth radius 6378245 m (Krassovsky) is Gadgetbridge's own choice, noted in its
//     source as unverified.
// Altitude is the raw signed 16-bit value taken as meters, as Gadgetbridge does. Gadgetbridge notes the altitude
// is absent or broken on newer watches, so it should be checked against a GT 7 capture before it is trusted.

public enum HuaweiWorkoutFiles {
    /// Trajectory file names as requested by Gadgetbridge (HuaweiFileDownloadManager). The GPS name is only used when
    /// the watch reports the new GPS sync; older watches use the legacy request with no name.
    public static func gpsFileName(workoutNumber: Int) -> String { "\(workoutNumber)_gps.bin" }
    public static func pdrFileName(workoutNumber: Int) -> String { "\(workoutNumber)_pdr.bin" }
}

/// One decoded GPS point. Pause flags are kept, since RoutePoint has no field for them.
public struct HuaweiGpsPoint: Equatable, Sendable {
    /// Epoch seconds as the watch reports them
    public var timestamp: Int
    public var latitude: Double
    public var longitude: Double
    public var pause: Bool
    /// Meters as Gadgetbridge reads them (see file header); nil when the file has no altitude block
    public var altitude: Double?
}

public enum HuaweiGpsTrack {
    private static let degToRad = 0.017453292519943
    private static let earthRadius = 6378245.0
    private static let headerOffset = 0x20

    /// Decodes a "<n>_gps.bin" file. An empty file yields no points (Gadgetbridge treats it as "no GPS").
    public static func parse(_ data: [UInt8]) throws -> [HuaweiGpsPoint] {
        if data.isEmpty { return [] }
        var r = ByteReader(data, offset: headerOffset, littleEndian: true)
        let fileType = try r.u8()
        let hasAltitude = fileType & 0x03 == 0x03
        let timestamp = Int(try r.i32())
        let lonStart = try r.float64() * degToRad
        let latStart = try r.float64() * degToRad
        if hasAltitude {
            _ = try r.float64()                   // start altitude: Gadgetbridge never uses it (points carry their own)
            try r.seek(70)
        } else {
            try r.seek(62)
        }

        let recordSize = hasAltitude ? 19 : 15
        var time = timestamp
        var lat = latStart
        var lon = lonStart
        var points: [HuaweiGpsPoint] = []
        while r.remaining > recordSize {
            let timeDelta = Int(try r.i16())
            _ = try r.u16()                       // unknown, possibly bearing
            let lonDelta = Double(try r.float32())
            let latDelta = Double(try r.float32())
            _ = try r.u8()                        // unknown, possibly accuracy
            _ = try r.u8()                        // unknown, possibly velocity
            let pause = try r.u8()

            time += timeDelta
            lat += latDelta
            lon += lonDelta

            let latitude = (lat / earthRadius + latStart) / degToRad
            let longitude = (lon / earthRadius / cos(latStart) + lonStart) / degToRad
            var altitude: Double?
            if hasAltitude {
                altitude = Double(try r.i16())
                _ = try r.u16()                   // unknown, altitude related
            }
            points.append(HuaweiGpsPoint(timestamp: time, latitude: latitude, longitude: longitude,
                                         pause: pause == 1, altitude: altitude))
        }
        return points
    }

    /// Route points in the contract's units: epoch seconds to Date (1:1), degrees, meters.
    public static func routePoints(_ points: [HuaweiGpsPoint]) -> [RoutePoint] {
        points.map {
            RoutePoint(time: Date(timeIntervalSince1970: TimeInterval($0.timestamp)),
                       latitude: $0.latitude, longitude: $0.longitude, altitude: $0.altitude)
        }
    }
}

/// One dead-reckoning point (indoor or no-GPS trajectory). The positions are relative to the start, so this is not a
/// RoutePoint: there is no anchor to place it on the map without inventing one.
public struct HuaweiPdrPoint: Equatable, Sendable {
    public var timestamp: Int
    /// Meters east and north of the start, relative (Gadgetbridge accumulates cos/sin of yaw)
    public var x: Double
    public var y: Double
    /// Meters over this step
    public var distance: Double
    /// Radians
    public var yaw: Double
    public var quality: UInt8
}

public enum HuaweiPdrTrack {
    private static let degToRad = 0.017453292519943
    private static let headerOffset = 0x20

    /// Decodes a "<n>_pdr.bin" file, using the same header skip and record loop as the GPS file.
    public static func parse(_ data: [UInt8]) throws -> [HuaweiPdrPoint] {
        if data.isEmpty { return [] }
        var r = ByteReader(data, offset: headerOffset, littleEndian: true)
        var time = Int(try r.i32())
        _ = try r.u8()
        _ = try r.u8()
        var dx = 0.0
        var dy = 0.0
        var points: [HuaweiPdrPoint] = []
        while r.remaining > 6 {
            let timeDelta = Int(try r.i16())
            let rawYaw = try r.u16()
            let rawDistance = try r.u8()
            let quality = try r.u8()
            time += timeDelta
            let yaw = Double(rawYaw) * 0.01 * degToRad
            let distance = Double(rawDistance) * 0.1
            dx += cos(yaw) * distance
            dy += sin(yaw) * distance
            points.append(HuaweiPdrPoint(timestamp: time, x: dx, y: dy, distance: distance, yaw: yaw, quality: quality))
        }
        return points
    }
}
