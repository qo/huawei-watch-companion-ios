import Foundation

/// Masks personal and secret identifiers in log lines before they are shown, copied or shared.
///
/// Masked forms keep the first characters so a log stays readable, and name the kind of value:
///
///     6C:1A:2B:3C:4D:5E      -> 6C:1A:…[MAC]          Bluetooth / Wi-Fi MAC, with or without separators
///     0123456789ab…(64 hex)  -> 01…[HEX64]           UDIDs and long hex keys/tokens (32 or more hex characters)
///     1234567890123456        -> 12…[DIGITS16]        account-style digit runs (15 or more digits)
///     user@example.com        -> us…[EMAIL]
///     +49 151 2345 6789       -> +4…[PHONE]
///     known secret (serial)   -> HW…[SECRET]          any string registered at runtime, case-insensitive
///
/// Deliberately NOT masked: timestamps (ISO-8601 or epoch seconds/milliseconds, which have at most 13 digits), version
/// numbers, small numbers, short hex such as colours or error codes, dashed UUIDs (log request IDs), and words.
/// Known gaps by design: a bare 32+ hex token that is really a commit hash or an undashed UUID is masked; a bare
/// 12-hex token next to a hyphen is treated as the last group of a UUID and kept; plain 10-digit numbers are kept.
///
/// Thread-safety: the registry of known secrets is guarded by a lock; `redact` takes a snapshot and is safe to call
/// from any thread. Redaction is idempotent: `redact(redact(x)) == redact(x)`.
public final class Redactor {
    /// Process-wide instance used by the static helpers (the app's logger).
    public static let shared = Redactor()

    /// Known secrets shorter than this are rejected, so a short common word can never be masked everywhere.
    public static let minimumSecretLength = 4

    private let lock = NSLock()
    private var secrets: [KnownSecret] = []

    private struct KnownSecret {
        let value: String
        let regex: NSRegularExpression
    }

    public init(knownSecrets: [String] = []) {
        for secret in knownSecrets { _ = register(secret) }
    }

    /// Registers a secret (for example the watch serial number). Returns false when it is too short to register.
    @discardableResult
    public func register(_ secret: String) -> Bool {
        guard secret.count >= Redactor.minimumSecretLength else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard !secrets.contains(where: { $0.value == secret }) else { return true }
        let pattern = NSRegularExpression.escapedPattern(for: secret)
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        secrets.append(KnownSecret(value: secret, regex: regex))
        secrets.sort { $0.value.count > $1.value.count }   // longest first, so a secret containing another is masked whole
        return true
    }

    public func unregisterAll() {
        lock.lock()
        defer { lock.unlock() }
        secrets.removeAll()
    }

    public var registeredSecretCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return secrets.count
    }

    public func redact(_ line: String) -> String {
        lock.lock()
        let known = secrets
        lock.unlock()

        var out = line
        for secret in known {
            out = Redactor.replace(out, secret.regex) { _ in Redactor.mask(secret.value, keep: 2, label: "SECRET") }
        }
        for rule in Redactor.rules {
            out = Redactor.replace(out, rule.regex, rule.transform)
        }
        return out
    }

    /// Redacts with the shared instance.
    public static func redact(_ line: String) -> String { shared.redact(line) }

    /// Registers a secret with the shared instance.
    @discardableResult
    public static func registerSecret(_ secret: String) -> Bool { shared.register(secret) }

    // MARK: - Rules

    private struct Rule {
        let regex: NSRegularExpression
        let transform: (String) -> String?
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are constants; a failure here is a programming error caught by the tests.
        try! NSRegularExpression(pattern: pattern)
    }

    private static let rules: [Rule] = [
        // Email addresses.
        Rule(regex: regex(#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}"#)) {
            mask($0, keep: 2, label: "EMAIL")
        },
        // MAC with separators: 6 groups of two hex digits. Keep the first two octets and their separator.
        Rule(regex: regex(#"(?<![0-9A-Fa-f])(?:[0-9A-Fa-f]{2}[:\-]){5}[0-9A-Fa-f]{2}(?![0-9A-Fa-f])"#)) {
            mask($0, keep: 6, label: "MAC")
        },
        // MAC without separators: 12 hex digits containing at least one letter (all-digit runs are kept, they are
        // as likely to be numbers). Not adjacent to a hyphen, which would make it a UUID group.
        Rule(regex: regex(#"(?<![0-9A-Fa-f\-])[0-9A-Fa-f]{12}(?![0-9A-Fa-f\-])"#)) { token in
            token.contains(where: { "ABCDEFabcdef".contains($0) }) ? mask(token, keep: 4, label: "MAC") : nil
        },
        // UDIDs (64 hex) and any other hex key or token of 32 or more hex characters.
        Rule(regex: regex(#"(?<![0-9A-Fa-f])[0-9A-Fa-f]{32,}(?![0-9A-Fa-f])"#)) {
            mask($0, keep: 2, label: "HEX\($0.count)")
        },
        // Account-style digit runs: 15 or more digits. Millisecond timestamps (13 digits) are below this.
        Rule(regex: regex(#"(?<![0-9])[0-9]{15,}(?![0-9])"#)) {
            mask($0, keep: 2, label: "DIGITS\($0.count)")
        },
        // International phone numbers: "+" then 8 to 15 digits with spaces, dots, dashes or brackets between.
        Rule(regex: regex(#"\+[0-9][0-9 ().\-]{6,20}[0-9]"#)) { token in
            let digits = token.filter(\.isNumber).count
            return (8...15).contains(digits) ? mask(token, keep: 2, label: "PHONE") : nil
        },
        // National format 3-3-4 (for example 555-123-4567 or (555) 123-4567). Dates like 2026-12-10 do not match.
        Rule(regex: regex(#"(?<![0-9A-Za-z])(?:\([0-9]{3}\)|[0-9]{3})[ .\-][0-9]{3}[ .\-][0-9]{4}(?![0-9])"#)) {
            mask($0, keep: 2, label: "PHONE")
        },
    ]

    private static func mask(_ token: String, keep: Int, label: String) -> String {
        "\(token.prefix(keep))…[\(label)]"
    }

    /// Replaces every regex match for which `transform` returns a replacement; matches it returns nil for are kept.
    private static func replace(_ text: String, _ regex: NSRegularExpression,
                                _ transform: (String) -> String?) -> String {
        let ns = text as NSString
        var result = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range)
            guard let replacement = transform(token) else { continue }
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            result += replacement
            last = match.range.location + match.range.length
        }
        result += ns.substring(from: last)
        return result
    }
}
