import Foundation

/// Schema versions and migrations. Each migration runs once, in its own transaction, and is recorded in `migrations`.
/// Running `migrate` on an up-to-date database changes nothing. A database written by a newer app version is refused
/// rather than misread.
enum Schema {
    static let currentVersion = 1

    struct Migration {
        let version: Int
        let name: String
        let sql: String
    }

    static let migrations: [Migration] = [
        Migration(version: 1, name: "initial schema", sql: v1),
    ]

    static func migrate(_ db: SQLiteDatabase, nowMilliseconds: Int64) throws {
        try db.exec("""
        CREATE TABLE IF NOT EXISTS migrations (
            version INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            applied_at_ms INTEGER NOT NULL
        )
        """)
        let applied = try db.query("SELECT COALESCE(MAX(version), 0) FROM migrations") { $0.int(0) }.first ?? 0
        if applied > currentVersion {
            throw StoreError.unsupportedSchema(found: Int(applied), supported: currentVersion)
        }
        for migration in migrations where Int64(migration.version) > applied {
            try db.transaction {
                try db.exec(migration.sql)
                try db.run("INSERT INTO migrations (version, name, applied_at_ms) VALUES (?, ?, ?)",
                           [.int(Int64(migration.version)), .text(migration.name), .int(nowMilliseconds)])
                try db.exec("PRAGMA user_version = \(migration.version)")
            }
        }
    }

    /// Times are integer milliseconds since the Unix epoch (UTC). Enumerations are stored as their raw names.
    /// `content_hash` lets an upsert tell "unchanged" from "changed" for records with child rows.
    static let v1 = """
    CREATE TABLE devices (
        device_key TEXT PRIMARY KEY,
        model TEXT NOT NULL,
        firmware TEXT NOT NULL,
        first_seen_ms INTEGER NOT NULL,
        last_seen_ms INTEGER NOT NULL
    );

    CREATE TABLE samples (
        sync_id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        start_ms INTEGER NOT NULL,
        end_ms INTEGER NOT NULL,
        value REAL NOT NULL,
        unit TEXT NOT NULL,
        origin TEXT NOT NULL,
        device_key TEXT NOT NULL REFERENCES devices(device_key),
        inserted_at INTEGER NOT NULL
    );
    CREATE INDEX samples_kind_start ON samples(kind, start_ms);
    CREATE INDEX samples_start ON samples(start_ms);

    CREATE TABLE sleep_sessions (
        sync_id TEXT PRIMARY KEY,
        start_ms INTEGER NOT NULL,
        end_ms INTEGER NOT NULL,
        score INTEGER,
        is_nap INTEGER NOT NULL CHECK (is_nap IN (0, 1)),
        origin TEXT NOT NULL,
        device_key TEXT NOT NULL REFERENCES devices(device_key),
        content_hash TEXT NOT NULL,
        inserted_at INTEGER NOT NULL
    );
    CREATE INDEX sleep_sessions_start ON sleep_sessions(start_ms);

    CREATE TABLE sleep_segments (
        sleep_sync_id TEXT NOT NULL REFERENCES sleep_sessions(sync_id) ON DELETE CASCADE,
        seq INTEGER NOT NULL,
        stage TEXT NOT NULL,
        start_ms INTEGER NOT NULL,
        end_ms INTEGER NOT NULL,
        PRIMARY KEY (sleep_sync_id, seq)
    );

    CREATE TABLE workouts (
        sync_id TEXT PRIMARY KEY,
        watch_workout_id INTEGER NOT NULL,
        huawei_sport_type INTEGER NOT NULL,
        activity TEXT NOT NULL,
        start_ms INTEGER NOT NULL,
        end_ms INTEGER NOT NULL,
        active_duration_s REAL,
        distance_m REAL,
        active_energy_kcal REAL,
        steps INTEGER,
        average_heart_rate REAL,
        max_heart_rate REAL,
        vo2_max REAL,
        total_ascent_m REAL,
        total_descent_m REAL,
        origin TEXT NOT NULL,
        device_key TEXT NOT NULL REFERENCES devices(device_key),
        content_hash TEXT NOT NULL,
        inserted_at INTEGER NOT NULL
    );
    CREATE INDEX workouts_start ON workouts(start_ms);

    CREATE TABLE workout_samples (
        workout_sync_id TEXT NOT NULL REFERENCES workouts(sync_id) ON DELETE CASCADE,
        seq INTEGER NOT NULL,
        sync_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        start_ms INTEGER NOT NULL,
        end_ms INTEGER NOT NULL,
        value REAL NOT NULL,
        unit TEXT NOT NULL,
        origin TEXT NOT NULL,
        PRIMARY KEY (workout_sync_id, seq)
    );

    CREATE TABLE route_points (
        workout_sync_id TEXT NOT NULL REFERENCES workouts(sync_id) ON DELETE CASCADE,
        seq INTEGER NOT NULL,
        time_ms INTEGER,
        latitude REAL NOT NULL,
        longitude REAL NOT NULL,
        altitude REAL,
        speed REAL,
        horizontal_accuracy REAL,
        PRIMARY KEY (workout_sync_id, seq)
    );

    CREATE TABLE sync_cursors (
        stream TEXT PRIMARY KEY,
        last_end_ms INTEGER NOT NULL,
        last_watch_id INTEGER,
        updated_at INTEGER NOT NULL
    );

    CREATE TABLE healthkit_exports (
        sync_id TEXT PRIMARY KEY,
        exported_at_ms INTEGER,
        healthkit_uuid TEXT,
        status TEXT NOT NULL CHECK (status IN ('exported', 'failed', 'stale'))
    );

    CREATE TABLE meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );
    """
}
