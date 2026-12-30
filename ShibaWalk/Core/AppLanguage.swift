import Foundation

enum AppLanguage {
    static var isPolish: Bool {
        guard let preferred = Locale.preferredLanguages.first else { return false }
        return Locale.Language(identifier: preferred).languageCode?.identifier == "pl"
    }

    static var locale: Locale { Locale(identifier: isPolish ? "pl_PL" : "en_US") }
    private static let english: Bundle? = Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))

    static func text(_ key: String, _ arguments: CVarArg...) -> String {
        let template = isPolish ? key : english?.localizedString(forKey: key, value: nil, table: nil) ?? key
        return arguments.isEmpty ? template : String(format: template, locale: locale, arguments: arguments)
    }

    static func event(_ message: String) -> String {
        guard !isPolish else { return message }
        let prefix = "Kroki spełniły próg. Pominięto start. "
        if message.hasPrefix(prefix) {
            return text(prefix) + text(String(message.dropFirst(prefix.count)))
        }
        let finishZonePrefix = "Zakończono po wejściu do strefy. "
        if message.hasPrefix(finishZonePrefix) {
            return text(finishZonePrefix) + message.dropFirst(finishZonePrefix.count)
        }
        let numbers = message.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        if message.hasPrefix("Autostart. Kroki "), numbers.count == 3 {
            return text("Autostart. Kroki %lld/%lld w ciągu %lld min.", numbers[0], numbers[1], numbers[2])
        }
        if message.hasPrefix("Pominięto Stravę."), let minutes = numbers.first {
            return text("Pominięto Stravę. Czas nagrania poniżej %lld min.", minutes)
        }
        if message.hasPrefix("Zakończono po bezruchu."), numbers.count == 2 {
            return text("Zakończono po bezruchu. Mniej niż %lld kroków przez %lld min.", numbers[0], numbers[1])
        }
        return text(message)
    }
}
