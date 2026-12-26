import SwiftUI

// MARK: - Dashboard edit mode
//
// Reordering the dashboard in place, as on the iOS Home Screen: long-press a card →
// "Edit Dashboard", then drag cards and sections, or take one off with its minus.
// `DashboardLayoutView` stays the place to add cards.
//
// Pinned cards move with SwiftUI's `reorderable`. Sections can't: a reorder container
// around another one traps as soon as one of its items is lifted. They follow a
// `SectionDrag` instead.

extension EnvironmentValues {
    /// Whether the dashboard is in its edit mode; nil on every other screen.
    @Entry var dashboardEditing: Binding<Bool>?
}

extension View {
    /// A dashboard card that can be edited: while editing its own controls are off, it
    /// wiggles, and a minus removes it. `editingHeight` cuts a tall card short, so
    /// sections can be dragged past each other.
    func editableCard(_ isEditing: Bool, editingHeight: CGFloat? = nil, onRemove: @escaping () -> Void) -> some View {
        modifier(EditableCard(isEditing: isEditing, editingHeight: editingHeight, onRemove: onRemove))
    }

    /// Shows only the top of a taller view, fading into `surface` so the cut reads as "more".
    func cutShort(_ limit: CGFloat?, surface: Color) -> some View { modifier(CutShort(limit: limit, surface: surface)) }

    /// The long-press menu of a dashboard card without one of its own.
    func editDashboardMenu() -> some View { modifier(EditDashboardMenu()) }
}

/// The minus on a card's top left corner.
nonisolated enum RemoveBadge {
    static let size: CGFloat = 26
    /// From the card's corner to the middle of the minus.
    static let inset: CGFloat = 5
    /// How far it reaches over the card's edge, wiggle included.
    static let overhang: CGFloat = 12
}

/// A card with its minus, within a frame that is `RemoveBadge.overhang` larger on every
/// side: what is lifted is this and not the frame around it. The path still spans the
/// whole frame, because the gap left behind takes its size from it.
nonisolated struct EditedCardShape: Shape {
    let isEditing: Bool
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let card = rect.insetBy(dx: RemoveBadge.overhang, dy: RemoveBadge.overhang)
        var path = Path(roundedRect: card, cornerRadius: cornerRadius, style: .continuous)
        if isEditing {
            // A little larger than the minus, which the wiggle moves.
            let middle = CGPoint(x: card.minX + RemoveBadge.inset, y: card.minY + RemoveBadge.inset)
            let badge = CGRect(origin: middle, size: .zero).insetBy(dx: -RemoveBadge.size / 2 - 1, dy: -RemoveBadge.size / 2 - 1)
            path = path.union(Path(ellipseIn: badge))
        }
        for corner in [rect.origin, CGPoint(x: rect.maxX, y: rect.maxY)] {
            path.addRect(CGRect(origin: corner, size: .zero))
        }
        return path
    }
}

private struct EditableCard: ViewModifier {
    let isEditing: Bool
    let editingHeight: CGFloat?
    let onRemove: () -> Void

    private var badgeOffset: CGFloat { RemoveBadge.inset - RemoveBadge.size / 2 - Theme.Spacing.s }

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!isEditing)
            .cutShort(isEditing ? editingHeight : nil, surface: .appSecondaryBackground)
            .overlay {
                // Takes the drag for the card, whose content is off.
                if isEditing { Color.clear.contentShape(.rect) }
            }
            .overlay(alignment: .topLeading) {
                if isEditing {
                    Button(action: onRemove) {
                        Image(systemName: "minus")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.primary)
                            .frame(width: RemoveBadge.size, height: RemoveBadge.size)
                            // Not glass: it moves with every card on every frame.
                            .background(Color.appAdaptive(light: 0xD1D1D6, dark: 0x545458), in: .circle)
                            .padding(Theme.Spacing.s)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .offset(x: badgeOffset, y: badgeOffset)
                    .accessibilityLabel("Remove")
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .modifier(Wiggle(isOn: isEditing))
    }
}

private struct CutShort: ViewModifier {
    let limit: CGFloat?
    let surface: Color
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        let isCut = limit.map { height > $0 } == true
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .frame(height: isCut ? limit : nil, alignment: .top)
            .mask {
                // Reaches past the edges for the minus of a card inside.
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, isCut ? .clear : .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: Theme.Spacing.xl)
                }
                .padding([.top, .horizontal], -Theme.Spacing.l)
                .padding(.bottom, isCut ? 0 : -Theme.Spacing.l)
            }
            .background(isCut ? surface : .clear, in: .rect(cornerRadius: Theme.Radius.l, style: .continuous))
    }
}

/// A section on its way to a new place: a copy follows the finger while the section
/// itself holds the gap open.
struct SectionDrag: Equatable {
    let section: DashboardSection
    /// The visible sections as they would be dropped.
    var order: [DashboardSection]
    /// From the finger to the section's top.
    let grab: CGFloat
    var isLanding = false

    /// Takes the place among the others that the middle of the copy at `top` has reached.
    mutating func reorder(top: CGFloat, frames: [DashboardSection: CGRect]) {
        guard let height = frames[section]?.height else { return }
        let middle = top + height / 2
        let others = order.filter { $0 != section }
        let index = others.lastIndex { (frames[$0]?.midY ?? .infinity) < middle }.map { $0 + 1 } ?? 0
        order = Array(others[..<index]) + [section] + Array(others[index...])
    }
}

/// Where the copy is. Apart from `SectionDrag`, because it changes with every move of the
/// finger and only the copy may redraw then, not the dashboard.
@Observable
final class LiftedPosition { var top: CGFloat = 0 }

struct FollowsFinger: ViewModifier {
    let position: LiftedPosition

    func body(content: Content) -> some View { content.offset(y: position.top) }
}

/// Press and hold (on the Mac: drag) to move a section; locations are in `space`.
struct SectionHandle: ViewModifier {
    let isEnabled: Bool
    let space: String
    let onChange: (CGPoint) -> Void
    let onEnd: () -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            #if os(iOS)
            .gesture(HoldAndDrag(isEnabled: isEnabled, space: space, onChange: onChange, onEnd: onEnd))
            #else
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
                .onChanged { onChange($0.location) }
                .onEnded { _ in onEnd() }, isEnabled: isEnabled)
            #endif
    }
}

/// Where the sections are, kept out of observation: it changes on every scrolled frame.
final class SectionFrames { var frames: [DashboardSection: CGRect] = [:] }

#if os(iOS)
/// UIKit's long press rather than a SwiftUI sequence, which would keep the page from
/// scrolling under a swipe that starts on a card.
private struct HoldAndDrag: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let space: String
    let onChange: (CGPoint) -> Void
    let onEnd: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.3
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: onChange(context.converter.location(in: .named(space)))
        case .ended, .cancelled, .failed: onEnd()
        default: break
        }
    }
}
#endif

/// The Home Screen's wiggle, held still under Reduce Motion and on the Mac.
private struct Wiggle: ViewModifier {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 1
    /// Out of step with its neighbours.
    @State private var phase = Double.random(in: 0..<1)

    func body(content: Content) -> some View {
        #if os(iOS)
        // The same travel at the edge for a tile and a full-width card.
        let swing = 1.6 / max(width, 1)
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .keyframeAnimator(initialValue: 0.0, repeating: isOn && !reduceMotion) { view, angle in
                view.rotationEffect(.radians(angle * swing))
            } keyframes: { _ in
                let period = 0.26 + phase * 0.06
                CubicKeyframe(1, duration: period / 4)
                CubicKeyframe(-1, duration: period / 2)
                CubicKeyframe(0, duration: period / 4)
            }
        #else
        content
        #endif
    }
}

struct EditDashboardButton: View {
    @Binding var isEditing: Bool

    var body: some View {
        Button("Edit Dashboard", systemImage: "square.grid.2x2") { isEditing = true }
    }
}

private struct EditDashboardMenu: ViewModifier {
    @Environment(\.dashboardEditing) private var editing

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .contentShape(.contextMenuPreview, .rect(cornerRadius: Theme.Radius.l, style: .continuous))
            #endif
            .contextMenu {
                if let editing { EditDashboardButton(isEditing: editing) }
            }
    }
}

extension Array where Element: Identifiable {
    /// Moves the elements before `target`, or after the last shown one when nil. The
    /// drag knows only what `isShown`; the others keep their neighbours.
    mutating func move(_ ids: [Element.ID], before target: Element.ID?, isShown: (Element) -> Bool) {
        let moved = ids.compactMap { id in first { $0.id == id } }
        guard !moved.isEmpty, target.map({ !ids.contains($0) }) ?? true else { return }
        var rest = filter { !ids.contains($0.id) }
        let index = target.map { target in rest.firstIndex { $0.id == target } }
            ?? rest.lastIndex(where: isShown).map { $0 + 1 }
        rest.insert(contentsOf: moved, at: index ?? rest.endIndex)
        self = rest
    }
}
