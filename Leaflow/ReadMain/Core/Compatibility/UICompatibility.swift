import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// Keep newer presentation and interaction APIs at their availability boundary.
struct LFNavigationPath: Equatable {
    fileprivate var values: [AnyHashable] = []
    private var nativeStorage: Any?
    init() {}
    var count: Int {
        if #available(iOS 16.0, *) { return native.count }
        return values.count
    }
    var isEmpty: Bool { count == 0 }
    @available(iOS 16.0, *) fileprivate var native: NavigationPath {
        get { nativeStorage as? NavigationPath ?? NavigationPath() }
        set { nativeStorage = newValue }
    }
    mutating func append<T: Hashable>(_ value: T) {
        if #available(iOS 16.0, *) { native.append(value) }
        else { values.append(AnyHashable(value)) }
    }
    mutating func removeLast(_ count: Int = 1) {
        let removalCount = max(0, min(count, self.count))
        if #available(iOS 16.0, *) { native.removeLast(removalCount) }
        else { values.removeLast(removalCount) }
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        if #available(iOS 16.0, *) { return lhs.native == rhs.native }
        return lhs.values == rhs.values
    }
}

private struct LFNavigationPathKey: EnvironmentKey {
    static let defaultValue: Binding<LFNavigationPath>? = nil
}
private struct LFNavigationDepthKey: EnvironmentKey { static let defaultValue = 0 }
private extension EnvironmentValues {
    var lfNavigationDepth: Int {
        get { self[LFNavigationDepthKey.self] }
        set { self[LFNavigationDepthKey.self] = newValue }
    }
    var lfNavigationPath: Binding<LFNavigationPath>? {
        get { self[LFNavigationPathKey.self] }
        set { self[LFNavigationPathKey.self] = newValue }
    }
}

struct LFNavigationStack<Content: View>: View {
    private let path: Binding<LFNavigationPath>?
    private let content: Content
    init(@ViewBuilder content: () -> Content) { path = nil; self.content = content() }
    init(path: Binding<LFNavigationPath>, @ViewBuilder content: () -> Content) {
        self.path = path; self.content = content()
    }
    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) {
            if let path {
                NavigationStack(path: Binding(get: { path.wrappedValue.native }, set: { path.wrappedValue.native = $0 })) {
                    content.environment(\.lfNavigationPath, path)
                }
            } else { NavigationStack { content } }
        } else {
            NavigationView { content.environment(\.lfNavigationPath, path) }
                .navigationViewStyle(.stack)
        }
    }
}

struct LFNavigationLink<Value: Hashable, Label: View>: View {
    let value: Value
    let label: Label
    @Environment(\.lfNavigationPath) private var path
    init(value: Value, @ViewBuilder label: () -> Label) { self.value = value; self.label = label() }
    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) {
            NavigationLink(value: value) { label }
        } else {
            Button { path?.wrappedValue.append(value) } label: { label }
        }
    }
}

private struct LFLegacyNavigationDestination<Value: Hashable, Destination: View>: ViewModifier {
    @Environment(\.lfNavigationPath) private var path
    @Environment(\.lfNavigationDepth) private var depth
    let destination: (Value) -> Destination
    func body(content: Content) -> some View {
        content.background {
            if let path { LFLegacyNavigationLevel(path: path, depth: depth, destination: destination) }
        }
    }
}

private struct LFLegacyNavigationLevel<Value: Hashable, Destination: View>: View {
    @Binding var path: LFNavigationPath
    let depth: Int
    let destination: (Value) -> Destination
    private var value: Value? {
        guard path.values.indices.contains(depth) else { return nil }
        return path.values[depth].base as? Value
    }
    var body: some View {
        NavigationLink(isActive: Binding(get: { value != nil }, set: { active in
            if !active, path.values.count > depth { path.removeLast(path.values.count - depth) }
        })) {
            if let value {
                destination(value)
                    .environment(\.lfNavigationDepth, depth + 1)
                    .background {
                        AnyView(LFLegacyNavigationLevel(path: $path, depth: depth + 1, destination: destination))
                    }
            }
        } label: { EmptyView() }.hidden()
    }
}

extension View {
    @ViewBuilder func lfNavigationDestination<Value: Hashable, Destination: View>(for type: Value.Type, @ViewBuilder destination: @escaping (Value) -> Destination) -> some View {
        if #available(iOS 16.0, *) {
            navigationDestination(for: type, destination: destination)
        } else { modifier(LFLegacyNavigationDestination(destination: destination)) }
    }
    @ViewBuilder func lfNavigationDestination<Destination: View>(isPresented: Binding<Bool>, @ViewBuilder destination: @escaping () -> Destination) -> some View {
        if #available(iOS 16.0, *) { navigationDestination(isPresented: isPresented, destination: destination) }
        else {
            background { NavigationLink(isActive: isPresented, destination: destination, label: { EmptyView() }).hidden() }
        }
    }
    func lfNavigationDestination<Item: Hashable, Destination: View>(item: Binding<Item?>, @ViewBuilder destination: @escaping (Item) -> Destination) -> some View {
        lfNavigationDestination(isPresented: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })) {
            if let value = item.wrappedValue { destination(value) }
        }
    }
    @ViewBuilder func lfOnChange<Value: Equatable>(of value: Value, initial: Bool = false, _ action: @escaping () -> Void) -> some View {
        if #available(iOS 17.0, *) { onChange(of: value, initial: initial, action) }
        else { modifier(LFChangeModifier(value: value, initial: initial, action: { _, _ in action() })) }
    }
    @ViewBuilder func lfOnChange<Value: Equatable>(of value: Value, initial: Bool = false, _ action: @escaping (Value) -> Void) -> some View {
        if #available(iOS 17.0, *) { onChange(of: value, initial: initial) { _, newValue in action(newValue) } }
        else { modifier(LFChangeModifier(value: value, initial: initial, action: { _, newValue in action(newValue) })) }
    }
    @ViewBuilder func lfOnChange<Value: Equatable>(of value: Value, initial: Bool = false, _ action: @escaping (Value, Value) -> Void) -> some View {
        if #available(iOS 17.0, *) { onChange(of: value, initial: initial, action) }
        else { modifier(LFChangeModifier(value: value, initial: initial, action: action)) }
    }
}

private struct LFChangeModifier<Value: Equatable>: ViewModifier {
    let value: Value
    let initial: Bool
    let action: (Value, Value) -> Void
    @State private var previous: Value
    @State private var hasAppeared = false
    init(value: Value, initial: Bool, action: @escaping (Value, Value) -> Void) {
        self.value = value; self.initial = initial; self.action = action
        _previous = State(initialValue: value)
    }
    func body(content: Content) -> some View {
        content.onChange(of: value) { newValue in
            let oldValue = previous; previous = newValue; action(oldValue, newValue)
        }.onAppear {
            guard !hasAppeared else { return }
            hasAppeared = true; previous = value
            if initial { action(value, value) }
        }
    }
}

struct LFContentUnavailableView<Label: View, Description: View, Actions: View>: View {
    let label: Label
    let description: Description
    let actions: Actions
    init(@ViewBuilder label: () -> Label, @ViewBuilder description: () -> Description, @ViewBuilder actions: () -> Actions) {
        self.label = label(); self.description = description(); self.actions = actions()
    }
    init(@ViewBuilder label: () -> Label, @ViewBuilder description: () -> Description) where Actions == EmptyView {
        self.init(label: label, description: description, actions: { EmptyView() })
    }
    init(_ title: String, systemImage: String, description: Text? = nil) where Label == SwiftUI.Label<Text, Image>, Description == Text?, Actions == EmptyView {
        label = SwiftUI.Label(title, systemImage: systemImage); self.description = description; actions = EmptyView()
    }
    @ViewBuilder var body: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView { label } description: { description } actions: { actions }
        } else {
            VStack(spacing: 16) {
                label.font(.title3.weight(.semibold)).labelStyle(.titleAndIcon)
                description.font(.subheadline).foregroundColor(.secondary).multilineTextAlignment(.center)
                actions
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension LFContentUnavailableView where Label == SwiftUI.Label<Text, Image>, Description == Text?, Actions == EmptyView {
    static func search(text: String = "") -> Self {
        Self("无搜索结果", systemImage: "magnifyingglass", description: Text(text.isEmpty ? "请尝试其他关键词" : "没有找到“\(text)”"))
    }
}

enum LFPresentationDetent: Hashable {
    case medium, large, height(CGFloat), fraction(CGFloat)
    @available(iOS 16.0, *) var native: PresentationDetent {
        switch self { case .medium: return .medium; case .large: return .large; case .height(let value): return .height(value); case .fraction(let value): return .fraction(value) }
    }
}
enum LFVisibility { case automatic, visible, hidden }
enum LFToolbarPlacement { case tabBar, navigationBar, bottomBar }
enum LFPresentationContentInteraction { case automatic, scrolls, resizes }
enum LFScrollDismissesKeyboard { case automatic, immediately, interactively, never }

extension View {
    @ViewBuilder func lfPresentationDetents(_ detents: Set<LFPresentationDetent>) -> some View {
        if #available(iOS 16.0, *) { presentationDetents(Set(detents.map(\.native))) } else { self }
    }
    @ViewBuilder func lfPresentationDetents(_ detents: Set<LFPresentationDetent>, selection: Binding<LFPresentationDetent>) -> some View {
        if #available(iOS 16.0, *) {
            presentationDetents(Set(detents.map(\.native)), selection: Binding(get: { selection.wrappedValue.native }, set: { value in
                if let match = detents.first(where: { $0.native == value }) { selection.wrappedValue = match }
            }))
        } else { self }
    }
    @ViewBuilder func lfPresentationDragIndicator(_ visibility: LFVisibility) -> some View {
        if #available(iOS 16.0, *) { presentationDragIndicator(visibility == .hidden ? .hidden : visibility == .visible ? .visible : .automatic) } else { self }
    }
    @ViewBuilder func lfPresentationContentInteraction(_ interaction: LFPresentationContentInteraction) -> some View {
        if #available(iOS 16.4, *) { presentationContentInteraction(interaction == .scrolls ? .scrolls : interaction == .resizes ? .resizes : .automatic) } else { self }
    }
    @ViewBuilder func lfPresentationCornerRadius(_ radius: CGFloat?) -> some View {
        if #available(iOS 16.4, *) { presentationCornerRadius(radius) } else { self }
    }
    @ViewBuilder func lfPresentationBackground<S: ShapeStyle>(_ style: S) -> some View {
        if #available(iOS 16.4, *) { presentationBackground(style) } else { background(style) }
    }
    @ViewBuilder func lfPresentationBackground<Background: View>(@ViewBuilder content: () -> Background) -> some View {
        if #available(iOS 16.4, *) { presentationBackground(content: content) } else { background(content()) }
    }
    @ViewBuilder func lfScrollContentBackground(_ visibility: LFVisibility) -> some View {
        if #available(iOS 16.0, *) { scrollContentBackground(visibility == .hidden ? .hidden : visibility == .visible ? .visible : .automatic) } else { self }
    }
    @ViewBuilder func lfScrollIndicators(_ visibility: LFVisibility) -> some View {
        if #available(iOS 16.0, *) { scrollIndicators(visibility == .hidden ? .hidden : visibility == .visible ? .visible : .automatic) } else { self }
    }
    @ViewBuilder func lfScrollClipDisabled(_ disabled: Bool = true) -> some View {
        if #available(iOS 17.0, *) { scrollClipDisabled(disabled) } else { self }
    }
    @ViewBuilder func lfScrollDismissesKeyboard(_ mode: LFScrollDismissesKeyboard) -> some View {
        if #available(iOS 16.0, *) { scrollDismissesKeyboard(mode == .interactively ? .interactively : mode == .immediately ? .immediately : mode == .never ? .never : .automatic) } else { self }
    }
    @ViewBuilder func lfToolbarBackground(_ visibility: LFVisibility, for placement: LFToolbarPlacement) -> some View {
        if #available(iOS 16.0, *) { toolbarBackground(visibility == .hidden ? .hidden : visibility == .visible ? .visible : .automatic, for: placement == .tabBar ? .tabBar : placement == .bottomBar ? .bottomBar : .navigationBar) } else { self }
    }
    @ViewBuilder func lfToolbarColorScheme(_ scheme: ColorScheme?, for placement: LFToolbarPlacement) -> some View {
        if #available(iOS 16.0, *) { toolbarColorScheme(scheme, for: placement == .tabBar ? .tabBar : placement == .bottomBar ? .bottomBar : .navigationBar) } else { self }
    }
    @ViewBuilder func lfNumericContentTransition() -> some View {
        if #available(iOS 17.0, *) { contentTransition(.numericText()) } else { self }
    }
    @ViewBuilder func lfSymbolReplaceTransition() -> some View {
        if #available(iOS 17.0, *) { contentTransition(.symbolEffect(.replace)) } else { self }
    }
    @ViewBuilder func lfVariableColorSymbolEffect(isActive: Bool = true) -> some View {
        if #available(iOS 17.0, *) { symbolEffect(.variableColor.iterative.reversing, isActive: isActive) } else { self }
    }
    @ViewBuilder func lfListSectionSpacing(_ spacing: CGFloat) -> some View {
        if #available(iOS 17.0, *) { listSectionSpacing(spacing) } else { self }
    }
    @ViewBuilder func lfListRowSpacing(_ spacing: CGFloat?) -> some View {
        if #available(iOS 17.0, *) { listRowSpacing(spacing) } else { self }
    }
    @ViewBuilder func lfLineLimit(_ range: ClosedRange<Int>) -> some View {
        if #available(iOS 16.0, *) { lineLimit(range) } else { lineLimit(range.upperBound) }
    }
    @ViewBuilder func lfLineLimit(_ limit: Int, reservesSpace: Bool) -> some View {
        if #available(iOS 16.0, *) { lineLimit(limit, reservesSpace: reservesSpace) } else { lineLimit(limit) }
    }
    func lfAutocorrectionDisabled(_ disabled: Bool = true) -> some View { disableAutocorrection(disabled) }
    @ViewBuilder func lfFontWeight(_ weight: Font.Weight?) -> some View {
        if #available(iOS 16.0, *) { fontWeight(weight) } else { font(.body.weight(weight ?? .regular)) }
    }
}

extension Animation {
    static func lfSmooth(duration: TimeInterval = 0.5, extraBounce: Double = 0) -> Animation {
        if #available(iOS 17.0, *) { return .smooth(duration: duration, extraBounce: extraBounce) }
        return .easeInOut(duration: duration)
    }
    static func lfSnappy(duration: TimeInterval = 0.5, extraBounce: Double = 0) -> Animation {
        if #available(iOS 17.0, *) { return .snappy(duration: duration, extraBounce: extraBounce) }
        return .spring(response: duration, dampingFraction: 0.85)
    }
    static func lfBouncy(duration: TimeInterval = 0.5, extraBounce: Double = 0) -> Animation {
        if #available(iOS 17.0, *) { return .bouncy(duration: duration, extraBounce: extraBounce) }
        return .spring(response: duration, dampingFraction: 0.65)
    }
    static func lfSpring(duration: TimeInterval = 0.5, bounce: Double = 0) -> Animation {
        if #available(iOS 17.0, *) { return .spring(duration: duration, bounce: bounce) }
        return .spring(response: duration, dampingFraction: max(0.1, 1 - bounce))
    }
}

struct LFTextField: View {
    let title: String
    let text: Binding<String>
    let axis: Axis
    init(_ title: String, text: Binding<String>, axis: Axis = .horizontal) { self.title = title; self.text = text; self.axis = axis }
    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) { TextField(title, text: text, axis: axis) }
        else if axis == .vertical { TextEditor(text: text).frame(minHeight: 72).accessibilityLabel(title) }
        else { TextField(title, text: text) }
    }
}

struct LFPhotosPickerItem: Equatable {
    private let id = UUID()
    private let nativeItem: Any?
    private let provider: NSItemProvider?
    var supportedContentTypes: [UTType] {
        if #available(iOS 16.0, *), let item = nativeItem as? PhotosPickerItem { return item.supportedContentTypes }
        return provider?.registeredTypeIdentifiers.compactMap { UTType($0) } ?? []
    }
    @available(iOS 16.0, *) init(_ item: PhotosPickerItem) { nativeItem = item; provider = nil }
    init(provider: NSItemProvider) { nativeItem = nil; self.provider = provider }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func loadTransferable(type: Data.Type) async throws -> Data? {
        if #available(iOS 16.0, *), let item = nativeItem as? PhotosPickerItem { return try await item.loadTransferable(type: type) }
        guard let provider, let identifier = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { return nil }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: data) }
            }
        }
    }
}
enum LFPhotosPickerFilter { case images }

private struct LFPhotoPickerSheet: UIViewControllerRepresentable {
    let limit: Int
    let completion: ([LFPhotosPickerItem]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images; configuration.selectionLimit = limit
        let picker = PHPickerViewController(configuration: configuration); picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}
    class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let completion: ([LFPhotosPickerItem]) -> Void
        init(completion: @escaping ([LFPhotosPickerItem]) -> Void) { self.completion = completion }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            completion(results.map { LFPhotosPickerItem(provider: $0.itemProvider) })
        }
    }
}

struct LFPhotosPicker<Label: View>: View {
    let selection: Binding<LFPhotosPickerItem?>
    let label: Label
    @State private var showing = false
    init(selection: Binding<LFPhotosPickerItem?>, matching: LFPhotosPickerFilter, @ViewBuilder label: () -> Label) {
        self.selection = selection; self.label = label()
    }
    var body: some View {
        Button { showing = true } label: { label }
            .lfPhotosPicker(isPresented: $showing, selection: selection, matching: .images)
    }
}

extension View {
    @ViewBuilder func lfPhotosPicker(isPresented: Binding<Bool>, selection: Binding<LFPhotosPickerItem?>, matching: LFPhotosPickerFilter) -> some View {
        if #available(iOS 16.0, *) {
            modifier(LFNativeSinglePhotoPicker(isPresented: isPresented, selection: selection))
        } else {
            sheet(isPresented: isPresented) {
                LFPhotoPickerSheet(limit: 1) { items in
                    if let item = items.first { selection.wrappedValue = item }; isPresented.wrappedValue = false
                }.ignoresSafeArea()
            }
        }
    }
    @ViewBuilder func lfPhotosPicker(isPresented: Binding<Bool>, selection: Binding<[LFPhotosPickerItem]>, matching: LFPhotosPickerFilter, maxSelectionCount: Int? = nil) -> some View {
        if #available(iOS 16.0, *) {
            modifier(LFNativeMultiplePhotoPicker(isPresented: isPresented, selection: selection, limit: maxSelectionCount))
        } else {
            sheet(isPresented: isPresented) {
                LFPhotoPickerSheet(limit: maxSelectionCount ?? 0) { items in
                    if !items.isEmpty { selection.wrappedValue = items }; isPresented.wrappedValue = false
                }.ignoresSafeArea()
            }
        }
    }
}

@available(iOS 16.0, *)
private struct LFNativeSinglePhotoPicker: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var selection: LFPhotosPickerItem?
    @State private var nativeSelection: PhotosPickerItem?
    func body(content: Content) -> some View {
        content.photosPicker(isPresented: $isPresented, selection: $nativeSelection, matching: .images)
            .onChange(of: isPresented) { showing in
                if showing { nativeSelection = nil }
            }
            .onChange(of: nativeSelection) { item in
                if let item { selection = LFPhotosPickerItem(item) }
            }
    }
}

@available(iOS 16.0, *)
private struct LFNativeMultiplePhotoPicker: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var selection: [LFPhotosPickerItem]
    let limit: Int?
    @State private var nativeSelection: [PhotosPickerItem] = []
    func body(content: Content) -> some View {
        content.photosPicker(isPresented: $isPresented, selection: $nativeSelection, maxSelectionCount: limit, matching: .images)
            .onChange(of: isPresented) { showing in
                if showing { nativeSelection = [] }
            }
            .onChange(of: nativeSelection) { items in
                if !items.isEmpty { selection = items.map { LFPhotosPickerItem($0) } }
            }
    }
}

struct LFSharePreview {
    let title: String
    let image: Image?
    init(_ title: String) { self.title = title; image = nil }
    init(_ title: String, image: Image) { self.title = title; self.image = image }
}
struct LFShareLink<ShareLabel: View>: View {
    let item: String
    let preview: LFSharePreview
    let label: ShareLabel
    @State private var showing = false
    init(item: String, preview: LFSharePreview) where ShareLabel == Label<Text, Image> {
        self.item = item; self.preview = preview; label = Label("分享", systemImage: "square.and.arrow.up")
    }
    init(item: String, preview: LFSharePreview, @ViewBuilder label: () -> ShareLabel) {
        self.item = item; self.preview = preview; self.label = label()
    }
    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) {
            if let image = preview.image {
                ShareLink(item: item, preview: SharePreview(preview.title, image: image)) { label }
            } else {
                ShareLink(item: item, preview: SharePreview(preview.title)) { label }
            }
        } else {
            Button { showing = true } label: { label }
                .sheet(isPresented: $showing) { LFActivitySheet(items: [item]) }
        }
    }
}
private struct LFActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct LFGeometryValueKey<Value: Equatable>: PreferenceKey {
    static var defaultValue: Value? { nil }
    static func reduce(value: inout Value?, nextValue: () -> Value?) { value = nextValue() ?? value }
}
extension View {
    @ViewBuilder func lfOnGeometryChange<Value: Equatable>(for type: Value.Type, of transform: @escaping (GeometryProxy) -> Value, action: @escaping (Value) -> Void) -> some View {
        if #available(iOS 16.0, *) {
            onGeometryChange(for: type, of: transform, action: action)
        } else {
            background { GeometryReader { proxy in Color.clear.preference(key: LFGeometryValueKey<Value>.self, value: transform(proxy)) } }
                .onPreferenceChange(LFGeometryValueKey<Value>.self) { if let value = $0 { action(value) } }
        }
    }
}
enum LFSensoryFeedback {
    enum Flexibility { case soft, solid, rigid }
    case impact(flexibility: Flexibility)
}
extension View {
    @ViewBuilder func lfSensoryFeedback<Value: Equatable>(_ feedback: LFSensoryFeedback, trigger: Value) -> some View {
        if #available(iOS 17.0, *) {
            sensoryFeedback(.impact(flexibility: .soft), trigger: trigger)
        } else {
            lfOnChange(of: trigger) { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
        }
    }
}
