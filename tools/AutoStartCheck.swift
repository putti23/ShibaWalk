import Foundation

// Run from the project root using the swiftc command in README.md.
@main
struct AutoStartRegression {
    static func main() {
        var settings = DetectionSettings()
        settings.startSteps = 70
        settings.startMinutes = 2
        let home = Coordinate(latitude: 50, longitude: 20)
        let outside = Coordinate(latitude: 50.002, longitude: 20)
        let boundary = Coordinate(latitude: 50.00068, longitude: 20)

        func action(_ steps: Int, _ wifi: Bool?, inside: Bool = false,
                    recheck: Bool = true) -> AutoStartCheck.Decision {
            AutoStartCheck.decision(settings: settings, count: steps, wifi: wifi,
                                    cachedInside: inside, recheckHome: recheck)
        }
        precondition(action(90, false) == .wait)
        settings.autoStart = true
        precondition(settings.startWindow == 120)
        precondition(action(69, false) == .wait)
        precondition(action(70, nil) == .wait)
        precondition(action(70, true) == .wait)
        precondition(action(70, false) == .start)
        settings.home = home
        settings.homeRadius = 75
        precondition(action(70, false, inside: true, recheck: false) == .wait)
        precondition(action(70, false, inside: true) == .checkPosition)
        precondition(action(70, false) == .checkPosition)
        precondition(action(90, true) == .wait)
        precondition(action(90, nil) == .wait)
        precondition(action(60, false) == .wait)
        precondition(!settings.permitsAutoStart(at: home, accuracy: 3))
        precondition(!settings.permitsAutoStart(at: boundary, accuracy: 10))
        precondition(!settings.permitsAutoStart(at: outside, accuracy: 250))
        precondition(settings.permitsAutoStart(at: outside, accuracy: 10))
        settings.startZones = [StartZone(name: "Park", center: outside, radius: 100)]
        precondition(!settings.permitsAutoStart(at: home, accuracy: 5))
        precondition(!settings.permitsAutoStart(at: Coordinate(latitude: 50.005, longitude: 20), accuracy: 5))
        precondition(settings.permitsAutoStart(at: outside, accuracy: 5))
        settings.home = nil
        precondition(action(70, false) == .checkPosition)

        let now = Date()
        let wake = AutoStartCheck(started: now)
        precondition(wake.isValid(at: now))
        precondition(wake.isValid(at: now.addingTimeInterval(Double(AutoStartCheck.retrySeconds))))
        precondition(!wake.isValid(at: now.addingTimeInterval(Double(AutoStartCheck.lifetime))))
        precondition(!wake.isValid(at: now.addingTimeInterval(-1)))
        precondition(AutoStartCheck.isFreshFix(now, requested: now, now: now.addingTimeInterval(2)))
        precondition(!AutoStartCheck.isFreshFix(now.addingTimeInterval(-1), requested: now, now: now))
        precondition(!AutoStartCheck.isFreshFix(now.addingTimeInterval(21), requested: now, now: now.addingTimeInterval(22)))
        precondition(!AutoStartCheck.isFreshFix(now.addingTimeInterval(5), requested: now, now: now))
        for mask in 0..<16 {
            let enabled = AutoStartCheck.shouldMonitor(armed: mask & 1 != 0, always: mask & 2 != 0,
                                                       recording: mask & 4 != 0, supported: mask & 8 != 0)
            precondition(enabled == (mask == 11))
        }
        print("PASS: wake lifecycle, Wi-Fi, step threshold, home boundary, start zones and monitoring eligibility.")
    }
}
