import SwiftUI

/// The live picture with everything drawn over it. A tap focuses there.
struct Viewfinder: View {
    @ObservedObject var camera: CameraModel
    @ObservedObject var live: LiveView
    let showsGrid: Bool
    /// The timer's countdown, if it is running.
    let countdown: String?

    var body: some View {
        ZStack {
            Color(white: 0.05)
            if let picture = live.picture {
                Image(uiImage: picture.image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay { drawing(picture) }
                    .overlay { touchArea }
                    .overlay(alignment: .bottomTrailing) { histogram(picture.histogram) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Live picture")
            } else {
                Text("Waiting for the picture")
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
            }
        }
        .overlay(alignment: .top) { status.padding(10) }
        .overlay(alignment: .bottom) { message.padding(10) }
        .clipped()
    }

    // MARK: On the picture

    private func drawing(_ picture: LiveView.Picture) -> some View {
        let tapped = live.tapped
        let isFocusing = camera.isFocusing
        return Canvas { context, size in
            if showsGrid { context.stroke(Self.thirds(size), with: .color(.white.opacity(0.35)), lineWidth: 1) }
            for frame in picture.frame.focusFrames {
                let box = CGRect(
                    x: CGFloat(frame.x) * size.width, y: CGFloat(frame.y) * size.height,
                    width: CGFloat(frame.width) * size.width, height: CGFloat(frame.height) * size.height)
                let color = frame.isFocused ? Theme.ready : (isFocusing ? Theme.accent : Color.white)
                context.stroke(Self.brackets(box), with: .color(color), lineWidth: 2)
            }
            if let tapped {
                let side = size.height * 0.16
                let box = CGRect(
                    x: tapped.x * size.width - side / 2, y: tapped.y * size.height - side / 2,
                    width: side, height: side)
                context.stroke(Self.brackets(box), with: .color(Theme.accent), lineWidth: 2)
            }
        }
        .allowsHitTesting(false)
    }

    private static func brackets(_ box: CGRect) -> Path {
        FocusBrackets(arm: min(box.width, box.height) * 0.28).path(in: box)
    }

    private static func thirds(_ size: CGSize) -> Path {
        var path = Path()
        for part in [CGFloat(1) / 3, CGFloat(2) / 3] {
            path.move(to: CGPoint(x: size.width * part, y: 0))
            path.addLine(to: CGPoint(x: size.width * part, y: size.height))
            path.move(to: CGPoint(x: 0, y: size.height * part))
            path.addLine(to: CGPoint(x: size.width, y: size.height * part))
        }
        return path
    }

    private var touchArea: some View {
        GeometryReader { area in
            Color.clear
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    camera.focus(at: CGPoint(
                        x: tap.location.x / max(area.size.width, 1),
                        y: tap.location.y / max(area.size.height, 1)))
                })
        }
    }

    /// Dark parts on the left, bright parts on the right.
    @ViewBuilder private func histogram(_ bars: [Double]) -> some View {
        if !bars.isEmpty {
            Canvas { context, size in
                let width = size.width / CGFloat(bars.count)
                for (index, bar) in bars.enumerated() {
                    let height = size.height * CGFloat(bar.squareRoot())
                    let column = CGRect(
                        x: CGFloat(index) * width, y: size.height - height, width: width, height: height)
                    context.fill(Path(column), with: .color(.white.opacity(0.85)))
                }
            }
            .frame(width: 96, height: 44)
            .background(.black.opacity(0.45))
            .padding(8)
            .allowsHitTesting(false)
        }
    }

    // MARK: Over the picture

    @ViewBuilder private var status: some View {
        if let countdown {
            Text(countdown)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .modifier(OverPicture())
        } else if let since = camera.recordingSince {
            TimelineView(.periodic(from: since, by: 1)) { now in
                HStack(spacing: 6) {
                    Circle().fill(Theme.recording).frame(width: 9, height: 9)
                    Text(Self.clock(now.date.timeIntervalSince(since))).monospacedDigit()
                }
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .modifier(OverPicture())
            }
        }
    }

    @ViewBuilder private var message: some View {
        if let note = camera.note {
            Text(note)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .modifier(OverPicture())
                .allowsHitTesting(false)
        }
    }

    private static func clock(_ time: TimeInterval) -> String {
        let seconds = max(0, Int(time))
        return String(format: "%02ld:%02ld", seconds / 60, seconds % 60)
    }
}

/// Keeps text readable on any picture.
private struct OverPicture: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
    }
}
