import Foundation

// MARK: - Monthly limit

extension AppConfig {
    /// The optional monthly limit on the estimated cost of paid runs. Off by
    /// default. It only asks before a paid run: it never stops a recording
    /// and never holds back work on this Mac.
    struct UsageSettings: Equatable {
        var monthlyLimitEnabled = false
        /// US dollars, like the estimated costs.
        var monthlyLimitUSD: Double = 20

        static let limitRange: ClosedRange<Double> = 1...100_000
    }
}

/// `[usage]` in config.toml.
struct UsageSection: Decodable {
    // swiftlint:disable:next discouraged_optional_boolean
    var monthly_limit_enabled: Bool?
    var monthly_limit_usd: TOMLAmount?
}

/// A TOML number written as `20` or `20.5`: both parse, so a hand edit never
/// makes the whole file unreadable.
struct TOMLAmount: Decodable, Equatable {
    let value: Double

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let double = try? container.decode(Double.self) {
            value = double
        } else {
            value = Double(try container.decode(Int.self))
        }
    }
}

extension ConfigManager {
    static func applyUsage(_ section: UsageSection, to cfg: inout AppConfig) {
        cfg.usage.monthlyLimitEnabled = section.monthly_limit_enabled ?? cfg.usage.monthlyLimitEnabled
        if let amount = section.monthly_limit_usd?.value, amount.isFinite {
            cfg.usage.monthlyLimitUSD = min(max(amount, AppConfig.UsageSettings.limitRange.lowerBound),
                                            AppConfig.UsageSettings.limitRange.upperBound)
        }
    }

    /// The `[usage]` lines of config.toml.
    static func usageTOML(_ cfg: AppConfig) -> String {
        let amount = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), cfg.usage.monthlyLimitUSD)
        return """
        [usage]
        monthly_limit_enabled = \(cfg.usage.monthlyLimitEnabled)
        monthly_limit_usd = \(amount)
        """
    }
}
