import Foundation

/// Display texts for the monitor, German unless another language is named. Raw
/// protocol values stay visible where they are the precise name (problem codes).
public enum Labels {
    public enum Language: Sendable, CaseIterable {
        case german, english
    }

    /// The text of an error of this package, else the error's own description.
    public static func error(_ error: any Error, in language: Language) -> String {
        guard language == .german, let error = error as? ProviderHostError else { return String(describing: error) }
        return switch error {
        case .alreadyRunning: "Der Provider läuft bereits."
        case .notRunning: "Der Provider läuft nicht."
        case .didNotStart(let reason): "Der Provider ist nicht gestartet: \(reason)"
        case .incompleteTLS: "TLS braucht beide Dateien: Zertifikat und privaten Schlüssel."
        }
    }

    public static func operation(_ raw: String?) -> String { operation(raw, in: .german) }

    public static func operation(_ raw: String?, in language: Language) -> String {
        let german = language == .german
        return switch raw {
        case "discovery": "Discovery"
        case "provision": "Provision"
        case "activate": german ? "Aktivierung" : "Activation"
        case "abort": german ? "Formation abbrechen" : "Abort formation"
        case "head": german ? "Head lesen" : "Read head"
        case "fetch": "Pull"
        case "append": "Append"
        case "leave": "Leave"
        case "rotation-register": german ? "Schlüsselrotation" : "Key rotation"
        case "rotation-confirm": german ? "Rotation bestätigen" : "Confirm rotation"
        case "push-register", "push-unregister": german ? "Push (nicht angeboten)" : "Push (not offered)"
        case nil: "—"
        case let other?: other
        }
    }

    public static func circleState(_ raw: String) -> String { circleState(raw, in: .german) }

    public static func circleState(_ raw: String, in language: Language) -> String {
        let german = language == .german
        return switch raw {
        case "pending": german ? "In Bildung" : "Forming"
        case "active": german ? "Aktiv" : "Active"
        case "closed": german ? "Geschlossen" : "Closed"
        default: raw
        }
    }

    public static func formationOutcome(_ raw: String) -> String { formationOutcome(raw, in: .german) }

    public static func formationOutcome(_ raw: String, in language: Language) -> String {
        let german = language == .german
        return switch raw {
        case "pending": german ? "offen" : "open"
        case "activated": german ? "aktiviert" : "activated"
        case "aborted": german ? "abgebrochen" : "aborted"
        case "expired": german ? "abgelaufen" : "expired"
        default: raw
        }
    }

    public static func memberState(_ raw: String) -> String { memberState(raw, in: .german) }

    public static func memberState(_ raw: String, in language: Language) -> String {
        let german = language == .german
        return switch raw {
        case "pending": german ? "Ausstehend" : "Pending"
        case "active": german ? "Aktiv" : "Active"
        case "departed": german ? "Ausgetreten" : "Left"
        default: raw
        }
    }

    /// The problem code without its `circlepost.` prefix.
    public static func problem(_ code: String?) -> String {
        guard let code else { return "" }
        return code.hasPrefix("circlepost.") ? String(code.dropFirst("circlepost.".count)) : code
    }

    /// The first characters of a 22-character CirclePost identifier.
    public static func shortID(_ id: String?, length: Int = 8) -> String {
        guard let id else { return "—" }
        return id.count > length ? String(id.prefix(length)) + "…" : id
    }

    public static func bytes(_ n: Int64) -> String {
        switch n {
        case ..<1024: "\(n) B"
        case ..<(1024 * 1024): String(format: "%.1f KiB", Double(n) / 1024)
        default: String(format: "%.1f MiB", Double(n) / 1_048_576)
        }
    }

    /// A UTC second as local wall time, with the date when it is not today.
    public static func time(_ seconds: Int64, now: Date = Date(), timeZone: TimeZone = .current,
                            in language: Language = .german) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let clock = String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return clock }
        let (day, month, year) = (c.day ?? 0, c.month ?? 0, c.year ?? 0)
        return switch language {
        case .german: String(format: "%02d.%02d.%04d ", day, month, year) + clock
        case .english: String(format: "%04d-%02d-%02d ", year, month, day) + clock
        }
    }

    /// A clock offset such as "+1 h 30 min".
    public static func offset(_ seconds: Int64, in language: Language = .german) -> String {
        guard seconds > 0 else { return language == .german ? "keiner" : "none" }
        var rest = seconds
        var parts: [String] = []
        for (unit, size) in [("d", Int64(86400)), ("h", 3600), ("min", 60), ("s", 1)] where rest >= size {
            parts.append("\(rest / size) \(unit)")
            rest %= size
        }
        return "+" + parts.joined(separator: " ")
    }
}
