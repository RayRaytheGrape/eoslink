import SwiftUI

/// What the timer should do.
struct ShotPlan: Codable, Equatable {
    enum Series: String, Codable, CaseIterable, Identifiable {
        case single = "One picture"
        case exposures = "3 exposures"
        case focus = "Focus steps"
        var id: String { rawValue }
    }

    var delay = 2               // seconds before the first picture
    var rounds = 1              // 0 means until stopped
    var interval = 10           // seconds from one round to the next
    var bulb = 30               // seconds to hold the shutter when the camera is on Bulb
    var refocus = true
    var series = Series.single
    var stops = 2               // how far apart the exposures are
    var focusShots = 8
    var focusStep = 1           // 1 small to 3 large
}

/// Self-timer, time lapse, long exposures and series, over Wi-Fi or Bluetooth.
@MainActor
final class ShotTimer: ObservableObject {
    @Published var plan = ShotTimer.savedPlan {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(plan), forKey: "shotPlan") }
    }
    @Published private(set) var isRunning = false
    @Published private(set) var status = ""

    private var task: Task<Void, Never>?

    private static var savedPlan: ShotPlan {
        guard let data = UserDefaults.standard.data(forKey: "shotPlan"),
              let plan = try? JSONDecoder().decode(ShotPlan.self, from: data) else { return ShotPlan() }
        return plan
    }

    /// `round` takes one picture or one series. It is told whether to stop through cancellation.
    func start(_ round: @escaping @MainActor (ShotPlan) async throws -> Void) {
        guard !isRunning else { return }
        isRunning = true
        let plan = self.plan
        task = Task {
            let missed = await run(plan, round)
            if missed > 0 { AppLog.shared.add("Timer: \(missed) rounds didn't work") }
            isRunning = false
            status = ""
        }
    }

    func stop() { task?.cancel() }

    /// Returns how many rounds failed.
    private func run(_ plan: ShotPlan, _ round: @MainActor (ShotPlan) async throws -> Void) async -> Int {
        var missed = 0
        do {
            try await wait(until: Date().addingTimeInterval(Double(plan.delay))) { "Starting in \($0)" }
            var number = 0
            var next = Date()
            while plan.rounds == 0 || number < plan.rounds {
                number += 1
                let place = plan.rounds == 0 ? "\(number)" : "\(number) of \(plan.rounds)"
                status = plan.rounds == 1 ? "Taking the picture" : "Picture \(place)"
                next = max(next.addingTimeInterval(Double(plan.interval)), Date())
                do {
                    try await round(plan)
                } catch let error where error.leavesConnectionOpen && !(error is CancellationError) {
                    // One missed picture shouldn't end a long time lapse.
                    missed += 1
                    AppLog.shared.add("Timer, picture \(number): \(error.localizedDescription)")
                }
                if number == plan.rounds { break }
                try await wait(until: next) { "Picture \(place) done, next in \($0)" }
            }
        } catch is CancellationError {
            return missed
        } catch {
            AppLog.shared.add("Timer stopped: \(error.localizedDescription)")
        }
        return missed
    }

    private func wait(until end: Date, _ text: (String) -> String) async throws {
        while true {
            let left = end.timeIntervalSinceNow
            if left <= 0 { return }
            status = text(Self.clock(Int(left.rounded(.up))))
            try await Task.sleep(for: .seconds(min(left, 0.25)))
        }
    }

    static func clock(_ seconds: Int) -> String {
        guard seconds >= 60 else { return "\(seconds) s" }
        return String(format: "%ld:%02ld", seconds / 60, seconds % 60)
    }
}
