import Foundation

struct BetaExpirationStatus: Sendable {
    let isExpired: Bool
    let expirationDate: Date?
    let message: String?

    nonisolated static let unrestricted = BetaExpirationStatus(
        isExpired: false,
        expirationDate: nil,
        message: nil
    )
}

enum BetaExpirationPolicy {
    static let isEnabledKey = "BetaExpirationEnabled"
    static let buildDateKey = "BetaBuildDate"
    static let validityDaysKey = "BetaValidityDays"
    static let defaultValidityDays = 90

    static func fromBundle(
        _ bundle: Bundle = .main,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> BetaExpirationStatus {
        if let enabled = bundle.object(forInfoDictionaryKey: isEnabledKey) as? Bool, !enabled {
            return .unrestricted
        }

        guard let buildDateString = bundle.object(forInfoDictionaryKey: buildDateKey) as? String,
              !buildDateString.isEmpty else {
            return .unrestricted
        }

        let days = max(
            bundle.object(forInfoDictionaryKey: validityDaysKey) as? Int ?? defaultValidityDays,
            1
        )

        guard let expirationDate = expirationDate(
            from: buildDateString,
            validityDays: days,
            calendar: calendar
        ) else {
            return .unrestricted
        }

        let isExpired = now >= expirationDate
        guard isExpired else {
            return BetaExpirationStatus(
                isExpired: false,
                expirationDate: expirationDate,
                message: nil
            )
        }

        let displayFormatter = DateFormatter()
        displayFormatter.calendar = calendar
        displayFormatter.locale = .current
        displayFormatter.timeZone = .current
        displayFormatter.dateStyle = .long

        return BetaExpirationStatus(
            isExpired: true,
            expirationDate: expirationDate,
            message: "This beta build expired on \(displayFormatter.string(from: expirationDate)). Install a newer build."
        )
    }

    static func expirationDate(
        from buildDateString: String,
        validityDays: Int = defaultValidityDays,
        calendar: Calendar = .current
    ) -> Date? {
        let buildDateFormatter = DateFormatter()
        buildDateFormatter.calendar = Calendar(identifier: .gregorian)
        buildDateFormatter.locale = Locale(identifier: "en_US_POSIX")
        buildDateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        buildDateFormatter.dateFormat = "yyyy-MM-dd"

        guard let buildDate = buildDateFormatter.date(from: buildDateString) else {
            return nil
        }

        let normalizedBuildDate = calendar.startOfDay(for: buildDate)
        return calendar.date(byAdding: .day, value: max(validityDays, 1), to: normalizedBuildDate)
    }
}
