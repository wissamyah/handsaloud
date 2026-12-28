import SwiftUI

// Every control in Handsaloud. They take their light from the orb, so a focused
// field or a switch glows in the colour of what Handsaloud is doing.

extension EnvironmentValues {
    /// The colour of the orb right now.
    @Entry var light: Color = Theme.tide
}

extension Theme {
    static let quiet = frost.opacity(0.64)
    static let hairline = Color.white.opacity(0.10)
    static let move = Animation.spring(duration: 0.30, bounce: 0.14)
}

// MARK: Surfaces

/// A sheet of dark glass with light catching its upper edge.
struct Glass: ViewModifier {
    var radius: CGFloat
    var tint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background((tint ?? .white).opacity(tint == nil ? 0.055 : 0.12), in: shape)
            .overlay {
                shape.strokeBorder(LinearGradient(
                    colors: [(tint ?? .white).opacity(tint == nil ? 0.20 : 0.60), (tint ?? .white).opacity(tint == nil ? 0.05 : 0.20)],
                    startPoint: .top, endPoint: .bottom
                )).allowsHitTesting(false)
            }
    }
}

extension View {
    func glass(_ radius: CGFloat, tint: Color? = nil) -> some View { modifier(Glass(radius: radius, tint: tint)) }

    /// Lets long content dissolve at the bottom instead of being cut off.
    func fadingEdge() -> some View {
        mask(VStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24)
        })
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }
}

// MARK: Buttons

/// A capsule button. One bright button at most in any group: the next thing to do.
struct PillStyle: ButtonStyle {
    var isBright = false
    var height: CGFloat = 32

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        Pill(configuration: configuration, isBright: isBright, height: height)
    }

    private struct Pill: View {
        var configuration: ButtonStyleConfiguration
        var isBright: Bool
        var height: CGFloat
        @Environment(\.light) private var light
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(isBright ? Theme.abyss : Theme.frost)
                .padding(.horizontal, 15)
                .frame(height: height)
                .background {
                    if isBright {
                        Capsule(style: .circular).fill(LinearGradient(colors: [.white, Color(hex: 0xC9DEFF)], startPoint: .top, endPoint: .bottom))
                            .shadow(color: light.opacity(isHovering ? 0.75 : 0.45), radius: isHovering ? 14 : 9)
                    } else {
                        Capsule(style: .circular).fill(.white.opacity(isHovering ? 0.17 : 0.09))
                        Capsule(style: .circular).strokeBorder(.white.opacity(isHovering ? 0.26 : 0.13))
                    }
                }
                .contentShape(Capsule(style: .circular))
                .contentShape(.focusEffect, Capsule(style: .circular))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { isHovering = $0 }
                .animation(.easeOut(duration: 0.14), value: isHovering)
                .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
        }
    }
}

/// A round button with a symbol. Always has a name for VoiceOver and a tooltip.
struct RoundButton: View {
    var title: String
    var symbol: String
    var size: CGFloat
    var isBright: Bool
    var action: () -> Void
    @Environment(\.light) private var light
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    init(_ title: String, symbol: String, size: CGFloat = 30, isBright: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.size = size
        self.isBright = isBright
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.40, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isBright ? Theme.abyss : Theme.frost.opacity(isHovering ? 1 : 0.78))
                .frame(width: size, height: size)
                .background {
                    if isBright {
                        Circle().fill(LinearGradient(colors: [.white, Color(hex: 0xC9DEFF)], startPoint: .top, endPoint: .bottom))
                            .shadow(color: light.opacity(isHovering ? 0.85 : 0.5), radius: isHovering ? 15 : 10)
                    } else {
                        Circle().fill(.white.opacity(isHovering ? 0.16 : 0.07))
                    }
                }
                .contentShape(Circle())
                .contentShape(.focusEffect, Circle())
        }
        .buttonStyle(Press())
        .opacity(isEnabled ? 1 : 0.35)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .help(title)
        .accessibilityLabel(title)
    }

    private struct Press: ButtonStyle {
        func makeBody(configuration: ButtonStyleConfiguration) -> some View {
            configuration.label.scaleEffect(configuration.isPressed ? 0.92 : 1).animation(.easeOut(duration: 0.10), value: configuration.isPressed)
        }
    }
}

/// A full-width row you can click. It lights up under the pointer.
struct RowStyle: ButtonStyle {
    var isSelected = false

    func makeBody(configuration: ButtonStyleConfiguration) -> some View { Row(configuration: configuration, isSelected: isSelected) }

    private struct Row: View {
        var configuration: ButtonStyleConfiguration
        var isSelected: Bool
        @State private var isHovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .background(.white.opacity(configuration.isPressed ? 0.14 : isSelected ? 0.10 : isHovering ? 0.07 : 0), in: shape)
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
                .onHover { isHovering = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovering)
        }
    }
}

// MARK: Fields

/// The body of every text field. Its edge lights up while you type.
struct FieldShell<Content: View, Trailing: View>: View {
    var isFocused: Bool
    var height: CGFloat = 44
    @ViewBuilder var content: Content
    @ViewBuilder var trailing: Trailing
    @Environment(\.light) private var light

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: height / 2, style: .circular)
        HStack(spacing: 8) {
            content
                .textFieldStyle(.plain)
                .font(.system(size: height > 50 ? 15 : 14))
                .foregroundStyle(Theme.frost)
                .padding(.vertical, 10)
            trailing
        }
        .padding(.leading, height * 0.40)
        .padding(.trailing, 6)
        .frame(minHeight: height)
        .background(.black.opacity(0.30), in: shape)
        .background(shape.fill(light.opacity(isFocused ? 0.40 : 0)).blur(radius: 14))
        .overlay {
            shape.strokeBorder(isFocused ? light.opacity(0.95) : .white.opacity(0.14), lineWidth: isFocused ? 1.5 : 1).allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}

/// Saves when you press Return or leave the field, not on every letter.
struct CommitField: View {
    var title: String
    var prompt: String
    var value: String
    var save: (String) -> Void
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldTitle(title)
            FieldShell(isFocused: isFocused) {
                TextField(title, text: $draft, prompt: Text(prompt).foregroundStyle(Theme.frost.opacity(0.5)))
                    .focused($isFocused)
                    .onSubmit(commit)
            } trailing: {
                if draft != value { Button("Save", action: commit).buttonStyle(PillStyle(isBright: true)) }
            }
        }
        .onAppear { draft = value }
        .onChange(of: value) { _, new in draft = new }
        .onChange(of: isFocused) { _, focused in if !focused { commit() } }
    }

    private func commit() {
        let clean = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean != value { save(clean) }
    }
}

struct FieldTitle: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.frost) }
}

struct Note: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.quiet).lineSpacing(1.5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Choices

/// A few choices side by side, with a light that slides to the chosen one.
struct Segments<Value: Hashable>: View {
    var title: String
    var options: [(value: Value, name: String)]
    @Binding var selection: Value
    var height: CGFloat = 36
    /// More choices than this continue on the next line.
    var perRow = Int.max
    @Namespace private var space
    @Environment(\.light) private var light
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: height / 2, style: .circular)
        VStack(spacing: 2) {
            ForEach(Array(stride(from: 0, to: options.count, by: min(perRow, options.count))), id: \.self) { start in
                row(Array(options[start..<min(start + min(perRow, options.count), options.count)]))
            }
        }
        .padding(3)
        .background(.black.opacity(0.30), in: shape)
        .overlay(shape.strokeBorder(Theme.hairline).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func row(_ options: [(value: Value, name: String)]) -> some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button {
                    withAnimation(reduceMotion ? nil : Theme.move) { selection = option.value }
                } label: {
                    Text(option.name)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Theme.frost : Theme.quiet)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .frame(height: height - 6)
                        .background {
                            if isSelected {
                                Capsule(style: .circular).fill(.white.opacity(0.13))
                                    .overlay(Capsule(style: .circular).strokeBorder(light.opacity(0.70)))
                                    .shadow(color: light.opacity(0.45), radius: 8)
                                    .matchedGeometryEffect(id: "light", in: space)
                            }
                        }
                        .contentShape(Capsule(style: .circular))
                        .contentShape(.focusEffect, Capsule(style: .circular))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

struct Option: Identifiable, Hashable {
    var id: String
    var name: String
    var note = ""
}

/// Choices as rows, for a list short enough to show at once.
struct OptionList: View {
    var options: [Option]
    @Binding var selection: String
    var onChoose: () -> Void = {}
    @Environment(\.light) private var light

    var body: some View {
        VStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option.id == selection
                Button { selection = option.id; onChoose() } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.name).font(.system(size: 14, weight: isSelected ? .semibold : .regular)).foregroundStyle(Theme.frost)
                            if !option.note.isEmpty { Text(option.note).font(.system(size: 12.5)).foregroundStyle(Theme.quiet) }
                        }
                        Spacer(minLength: 8)
                        // A small orb marks the choice.
                        Circle()
                            .fill(RadialGradient(colors: [.white, light], center: .center, startRadius: 0, endRadius: 6))
                            .frame(width: 10, height: 10)
                            .shadow(color: light, radius: 6)
                            .opacity(isSelected ? 1 : 0)
                    }
                    .padding(.vertical, option.note.isEmpty ? 8 : 9)
                }
                .buttonStyle(RowStyle(isSelected: isSelected))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

/// A longer list that unfolds in place. Very long ones can be searched.
struct Chooser: View {
    var title: String
    var options: [Option]
    @Binding var selection: String
    @State private var isOpen = false
    @State private var search = ""
    @FocusState private var isSearching: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldTitle(title)
            VStack(spacing: 6) {
                Button { withAnimation(reduceMotion ? nil : Theme.move) { isOpen.toggle(); search = "" } } label: {
                    HStack {
                        Text(options.first { $0.id == selection }?.name ?? selection).font(.system(size: 14)).foregroundStyle(Theme.frost).lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.quiet)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                    }
                    .frame(height: 34)
                }
                .buttonStyle(RowStyle())
                .accessibilityLabel(title)
                .accessibilityValue(options.first { $0.id == selection }?.name ?? selection)
                .accessibilityHint(isOpen ? "Closes the list" : "Opens the list")

                if isOpen {
                    if options.count > 8 {
                        FieldShell(isFocused: isSearching, height: 36) {
                            TextField("Search", text: $search, prompt: Text("Search").foregroundStyle(Theme.frost.opacity(0.5))).focused($isSearching)
                        } trailing: { EmptyView() }
                    }
                    if matches.isEmpty {
                        Note("Nothing matches “\(search)”.").padding(12)
                    } else if options.count > 8 {
                        ScrollView { OptionList(options: matches, selection: $selection, onChoose: close) }
                            .scrollIndicators(.never).frame(height: 220).fadingEdge()
                    } else {
                        OptionList(options: matches, selection: $selection, onChoose: close)
                    }
                }
            }
            .padding(5)
            .background(.black.opacity(0.30), in: .rect(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.14)).allowsHitTesting(false))
        }
    }

    private var matches: [Option] {
        search.isEmpty ? options : options.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }
    private func close() { withAnimation(reduceMotion ? nil : Theme.move) { isOpen = false } }
}

/// Moves a number through sensible stops.
struct StopPicker: View {
    var title: String
    var note: String
    var stops: [Double]
    var value: Double
    var format: (Double) -> String
    var save: (Double) -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                FieldTitle(title)
                Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.quiet)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                RoundButton("Less", symbol: "minus", size: 28) { if let lower { save(lower) } }.disabled(lower == nil)
                Text(format(value)).font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.frost)
                    .frame(minWidth: 52).contentTransition(.numericText())
                RoundButton("More", symbol: "plus", size: 28) { if let higher { save(higher) } }.disabled(higher == nil)
            }
            .padding(4)
            .background(.black.opacity(0.30), in: Capsule(style: .circular))
            .overlay(Capsule(style: .circular).strokeBorder(Theme.hairline).allowsHitTesting(false))
        }
        .animation(.easeOut(duration: 0.18), value: value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { direction in
            if let next = direction == .increment ? higher : lower { save(next) }
        }
    }

    private var lower: Double? { stops.last { $0 < value - 0.0001 } }
    private var higher: Double? { stops.first { $0 > value + 0.0001 } }
}

struct GlowSwitch: ToggleStyle {
    func makeBody(configuration: ToggleStyleConfiguration) -> some View { Switch(configuration: configuration) }

    private struct Switch: View {
        var configuration: ToggleStyleConfiguration
        @Environment(\.light) private var light
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Button { withAnimation(reduceMotion ? nil : Theme.move) { configuration.isOn.toggle() } } label: {
                HStack(spacing: 14) {
                    configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                    Capsule(style: .circular)
                        .fill(configuration.isOn ? light : .white.opacity(0.12))
                        .overlay(Capsule(style: .circular).strokeBorder(.white.opacity(configuration.isOn ? 0.35 : 0.16)))
                        .shadow(color: light.opacity(configuration.isOn ? 0.6 : 0), radius: 9)
                        .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                            Circle().fill(.white).padding(3).shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        }
                        .frame(width: 44, height: 26)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
        }
    }
}

/// A small turning arc, for a step in progress.
struct Spinner: View {
    @Environment(\.light) private var light
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { time in
            Circle().trim(from: 0, to: 0.7)
                .stroke(light, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
        }
        .frame(width: 11, height: 11)
        .accessibilityLabel("In progress")
    }
}
