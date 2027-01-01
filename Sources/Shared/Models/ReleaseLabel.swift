import Foundation

/// Met en mots une date de sortie : « Demain », « Lundi 4 janvier »,
/// « 22 février 2027 »… Toujours dans le fuseau de l'appareil.
enum ReleaseLabel {
    private static let locale = Locale(identifier: "fr_FR")

    /// Date seule : « Aujourd'hui à 21:00 », « Demain », « Lundi 4 janvier ».
    static func date(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = dayDistance(from: now, to: date, calendar: calendar)
        switch days {
        case 0: return "Aujourd’hui à \(format(date, "HH:mm", calendar))"
        case 1: return "Demain"
        case 2...6: return format(date, "EEEE d MMMM", calendar).capitalizedFirst
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            return format(date, sameYear ? "d MMMM" : "d MMMM yyyy", calendar)
        }
    }

    /// Phrase complète : « Disponible demain », « Disponible le 22 février ».
    static func availability(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = dayDistance(from: now, to: date, calendar: calendar)
        let label = self.date(date, now: now, calendar: calendar)
        return days < 2 ? "Disponible \(label.lowercasedFirst)" : "Disponible le \(label.lowercasedFirst)"
    }

    /// « dans 3 jours » ; `nil` au-delà de deux mois, où la date suffit.
    static func countdown(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String? {
        switch dayDistance(from: now, to: date, calendar: calendar) {
        case 2...60: return "dans \(dayDistance(from: now, to: date, calendar: calendar)) jours"
        default: return nil
        }
    }

    /// Date passée, courte : « 14 mars 2025 ».
    static func past(_ date: Date, calendar: Calendar = .current) -> String {
        format(date, "d MMM yyyy", calendar)
    }

    private static func dayDistance(from now: Date, to date: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
    }

    private static func format(_ date: Date, _ pattern: String, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

/// Durées lisibles à partir de millisecondes.
enum DurationLabel {
    /// « 1 h 42 min », « 8 min ».
    static func minutes(ms: UInt64) -> String {
        let total = max(1, Int((Double(ms) / 60_000).rounded()))
        guard total >= 60 else { return "\(total) min" }
        return total % 60 == 0 ? "\(total / 60) h" : "\(total / 60) h \(String(format: "%02d", total % 60))"
    }

    static func remaining(offset: UInt64, duration: UInt64) -> String? {
        guard duration > offset, offset > 0 else { return nil }
        return "\(minutes(ms: duration - offset)) restantes"
    }

    /// « 142 min » (Cinemeta) → « 2 h 22 ».
    static func runtime(_ raw: String?) -> String? {
        milliseconds(raw).map(minutes(ms:)) ?? raw
    }

    /// « 142 min », « 2h 22min », « 2 h » ou « 142 » → millisecondes.
    static func milliseconds(_ raw: String?) -> UInt64? {
        guard let raw else { return nil }
        let parts = raw.lowercased().split { !$0.isNumber && !$0.isLetter }.joined()
        guard let match = parts.firstMatch(of: /^(?:(\d{1,3})h[a-z]*)?(?:(\d{1,4})(?:m[a-z]*)?)?/) else { return nil }
        let total = (match.1.flatMap { UInt64($0) } ?? 0) * 60 + (match.2.flatMap { UInt64($0) } ?? 0)
        return total > 0 ? total * 60_000 : nil
    }
}
