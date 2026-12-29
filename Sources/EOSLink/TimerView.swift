import SwiftUI

/// Sets up the self-timer, a time lapse, a long exposure or a series.
struct TimerView: View {
    @ObservedObject var timer: ShotTimer
    /// Series need Wi-Fi, because they change settings between pictures.
    let usesWiFi: Bool
    let isBulb: Bool
    let start: () -> Void
    @Environment(\.dismiss) private var dismiss

    private let delays = [0, 2, 5, 10, 20, 30]
    private let counts = [1, 2, 3, 5, 10, 20, 30, 50, 100, 200, 300, 500, 1000, 0]
    private let intervals = [1, 2, 3, 5, 8, 10, 15, 20, 30, 60, 120, 300, 600]
    private let exposures = [1, 2, 5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 300, 600]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    choice("Wait before starting", $timer.plan.delay, delays) { ShotTimer.clock($0) }
                    choice("How many", $timer.plan.rounds, counts) { $0 == 0 ? "Until I stop it" : "\($0)" }
                    if timer.plan.rounds != 1 {
                        choice("Time between", $timer.plan.interval, intervals) { ShotTimer.clock($0) }
                    }
                } footer: {
                    if let summary { Text(summary) }
                }
                if isBulb {
                    Section {
                        choice("Exposure time", $timer.plan.bulb, exposures) { ShotTimer.clock($0) }
                    } footer: {
                        Text("Used when the camera's shutter speed is Bulb. Put the camera on something steady.")
                    }
                }
                if usesWiFi { series }
            }
            .navigationTitle("Timer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .safeAreaInset(edge: .bottom) {
                WideButton(title: "Start") {
                    dismiss()
                    start()
                }
                .padding(16)
            }
        }
        .tint(Theme.accent)
    }

    private var series: some View {
        Section {
            Picker("Take each time", selection: $timer.plan.series) {
                ForEach(ShotPlan.Series.allCases) { Text($0.rawValue).tag($0) }
            }
            switch timer.plan.series {
            case .single:
                EmptyView()
            case .exposures:
                choice("Difference", $timer.plan.stops, [1, 2, 3]) { $0 == 1 ? "1 stop" : "\($0) stops" }
            case .focus:
                choice("Pictures", $timer.plan.focusShots, [3, 5, 8, 10, 15, 20, 30]) { "\($0)" }
                choice("Step", $timer.plan.focusStep, [1, 2, 3]) { ["Small", "Medium", "Large"][$0 - 1] }
            }
            if timer.plan.series != .focus {
                Toggle("Focus before each picture", isOn: $timer.plan.refocus)
            }
        } footer: {
            Text(hint)
        }
    }

    private var hint: String {
        switch timer.plan.series {
        case .single:
            return "For a time lapse, turn off focusing so every picture matches."
        case .exposures:
            return "Normal, darker and brighter, to combine later on a computer. Use a tripod."
        case .focus:
            return "Focus on the nearest part first. Each picture then focuses a bit farther away, to combine later on a computer."
        }
    }

    private var summary: String? {
        let plan = timer.plan
        guard plan.rounds > 1 else { return nil }
        let seconds = (plan.rounds - 1) * plan.interval
        return "Takes about \(ShotTimer.clock(seconds)). Keep the app open and the iPhone unlocked."
    }

    private func choice(
        _ title: String, _ value: Binding<Int>, _ list: [Int], _ name: @escaping (Int) -> String
    ) -> some View {
        Picker(title, selection: value) {
            ForEach(list, id: \.self) { Text(name($0)).tag($0) }
        }
    }
}
