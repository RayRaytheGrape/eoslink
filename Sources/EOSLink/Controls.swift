import SwiftUI

/// A value with its name underneath, like on a camera's top display.
struct ReadoutItem: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title).font(.caption2).foregroundStyle(Theme.dim)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct RoundButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 50, height: 50)
                .background(Theme.panel, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// A small symbol with its name underneath.
struct ToolLabel: View {
    let symbol: String
    let title: String
    var isOn = false

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .frame(height: 22)
            Text(title).font(.caption2)
        }
        .foregroundStyle(isOn ? Theme.accent : Color.white)
        .frame(minWidth: 54, minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Two words, the chosen one in yellow.
struct TextSwitch: View {
    let left: String
    let right: String
    let isRight: Bool
    let choose: (Bool) -> Void

    var body: some View {
        HStack(spacing: 4) {
            option(left, isChosen: !isRight) { choose(false) }
            option(right, isChosen: isRight) { choose(true) }
        }
    }

    private func option(_ title: String, isChosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isChosen ? Theme.accent : Color.white)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// The wide yellow button at the bottom of a screen.
struct WideButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}

/// The four corners of a focus frame.
struct FocusBrackets: Shape {
    var arm: CGFloat = 22

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (x, dx) in [(rect.minX, arm), (rect.maxX, -arm)] {
            for (y, dy) in [(rect.minY, arm), (rect.maxY, -arm)] {
                path.move(to: CGPoint(x: x + dx, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
        return path
    }
}

/// The shutter button. It tells when the finger goes down and when it lifts, and
/// whether it slid off first, which means "never mind".
struct ShutterButton: View {
    enum Look {
        case picture
        case video
        case stop
    }

    let look: Look
    var isLit = false
    let down: () -> Void
    let up: (_ cancelled: Bool) -> Void

    private let size: CGFloat = 78
    @GestureState private var isPressed = false
    @State private var isHeld = false
    @State private var liftedOnButton = false

    var body: some View {
        ZStack {
            Circle().stroke(isLit ? Theme.accent : Color.white, lineWidth: 4)
            core.scaleEffect(isPressed ? 0.88 : 1)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($isPressed) { _, pressed, _ in pressed = true }
                .onEnded { finger in
                    let distance = hypot(finger.location.x - size / 2, finger.location.y - size / 2)
                    liftedOnButton = distance < size
                }
        )
        .onChange(of: isPressed) { _, pressed in pressed ? press() : lift() }
        .onDisappear { lift() }
        .animation(.easeOut(duration: 0.1), value: isPressed)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            down()
            up(false)
        }
    }

    @ViewBuilder private var core: some View {
        switch look {
        case .picture:
            Circle().fill(.white).padding(7)
        case .video:
            Circle().fill(Theme.recording).padding(7)
        case .stop:
            RoundedRectangle(cornerRadius: 6).fill(Theme.recording).frame(width: 30, height: 30)
        }
    }

    private var label: String {
        switch look {
        case .picture: return "Take a picture"
        case .video: return "Record"
        case .stop: return "Stop"
        }
    }

    private func press() {
        isHeld = true
        liftedOnButton = false
        down()
    }

    /// Also runs when iOS takes the touch away, for example for a phone call.
    private func lift() {
        guard isHeld else { return }
        isHeld = false
        up(!liftedOnButton)
    }
}

/// A row of values to slide through. The one in the middle is chosen.
struct ValueRuler: View {
    let title: String
    let names: [String]
    let index: Int
    let pick: (Int) -> Void

    private let step: CGFloat = 66
    @State private var start: Int?          // where the finger went down
    @State private var moved: CGFloat = 0

    var body: some View {
        GeometryReader { area in
            let position = CGFloat(start ?? index) - moved / step
            ZStack {
                ForEach(names.indices, id: \.self) { item in
                    let distance = CGFloat(item) - position
                    if abs(distance) * step < area.size.width / 2 + step {
                        value(item)
                            .position(x: area.size.width / 2 + distance * step, y: area.size.height / 2)
                    }
                }
            }
            .frame(width: area.size.width, height: area.size.height)
            .contentShape(Rectangle())
            .gesture(slide)
        }
        .frame(height: 48)
        .clipped()
        .sensoryFeedback(.selection, trigger: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(names.indices.contains(index) ? names[index] : "")
        .accessibilityAdjustableAction { direction in
            pick(limited(CGFloat(direction == .increment ? index + 1 : index - 1)))
        }
    }

    private func value(_ item: Int) -> some View {
        Text(names[item])
            .font(.system(size: item == index ? 20 : 15, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(item == index ? Theme.accent : Theme.dim)
            .frame(width: step - 6, height: 44)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { pick(item) } }
    }

    private var slide: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { finger in
                let from = start ?? index
                start = from
                moved = finger.translation.width
                pick(limited(CGFloat(from) - moved / step))
            }
            .onEnded { finger in
                // A flick goes on for a bit.
                let from = CGFloat(start ?? index)
                withAnimation(.easeOut(duration: 0.3)) {
                    pick(limited(from - finger.predictedEndTranslation.width / step))
                    start = nil
                    moved = 0
                }
            }
    }

    private func limited(_ position: CGFloat) -> Int {
        min(max(Int(position.rounded()), 0), max(names.count - 1, 0))
    }
}
