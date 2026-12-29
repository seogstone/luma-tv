import SwiftUI

/// v0.2.2 used a dark Material AlertDialog with one title and six plain text rows.
struct ServiceMenu: View {
    @EnvironmentObject var session: Session
    @State private var confirming = false
    @AccessibilityFocusState private var focused: Bool
    @ScaledMetric private var maxHeight: CGFloat = 414

    private var signOut: String {
        if session.sample { return "Leave sample guide" }
        return session.library.viewer == nil ? "Sign out of this iPhone" : "Unlink this profile"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture { session.menu = false }.accessibilityHidden(true)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("TV service  ·  Luma TV " + AppInfo.version)
                        .font(.title3.weight(.medium)).padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 14)
                        .accessibilityAddTraits(.isHeader).accessibilityFocused($focused)
                    option("Refresh channels") {
                        if let selected = session.library.selection { session.select(selected) }
                    }
                    option("Check for updates") { session.page = .updates }
                    option("Customise") { session.page = .customise }
                    option("TV guide") { session.page = .guide }
                    option(session.library.viewer.map { "Profiles  ·  " + $0.name } ?? "Profiles") { session.page = .profiles }
                    option(signOut, dismiss: false) { confirming = true }
                }
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: 356, maxHeight: maxHeight)
            .background(Color(white: 0.19), in: RoundedRectangle(cornerRadius: 8))
            .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
            .padding(22)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { session.menu = false }
            .onAppear { focused = true }
        }
        .confirmationDialog(signOut + "?", isPresented: $confirming, titleVisibility: .visible) {
            Button(signOut, role: .destructive) {
                guard let selected = session.library.selection else { return }
                Task {
                    do {
                        try await session.remove(selected)
                        session.menu = false
                    } catch { session.failure = session.message(error) }
                }
            }
        } message: {
            if session.sample {
                Text("This clears sample favourites. Your TV logins stay on this iPhone.")
            } else {
                Text(session.library.viewer == nil ? "This removes the current login and its saved preferences from this iPhone." : "Other devices will stay linked.")
            }
        }
    }

    private func option(_ text: String, dismiss: Bool = true, perform: @escaping () -> Void) -> some View {
        Button {
            if dismiss { session.menu = false }
            perform()
        } label: {
            Text(text).multilineTextAlignment(.leading).padding(.vertical, 10).padding(.horizontal, 24)
                .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(DialogOption()).disabled(session.syncing)
    }

    private struct DialogOption: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.foregroundStyle(.white).background(.white.opacity(configuration.isPressed ? 0.13 : 0))
        }
    }
}

struct Customise: View {
    @EnvironmentObject var session: Session
    @State private var settings: Preferences
    @State private var error: String?
    init(initial: Preferences) { _settings = State(initialValue: initial) }

    var body: some View {
        Form {
            Section {
                Toggle("Channel preview", isOn: $settings.preview)
                Picker("Accent colour", selection: $settings.accent) {
                    ForEach(Palette.names, id: \.self) { name in
                        Label { Text(name) } icon: { Image(systemName: "circle.fill").foregroundStyle(Palette.accent(name)) }
                    }
                }
            } footer: {
                Text(session.library.viewer == nil ? "These settings stay on this iPhone." : "Changes sync to the linked viewer’s other devices.")
            }
            if let error { Text(error).foregroundStyle(.orange) }
            Section("Visible categories") {
                Button("Show all") { settings.hidden = [] }
                ForEach(session.categories, id: \.self) { category in
                    Toggle(category, isOn: Binding(
                        get: { !settings.hidden.contains(category) },
                        set: { show in
                            if show { settings.hidden.remove(category) } else { settings.hidden.insert(category) }
                        }))
                }
            }
        }
        .navigationTitle("Customise")
        .tint(Palette.accent(settings.accent))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task {
                        do { try await session.update(settings); session.page = nil }
                        catch { self.error = session.message(error) }
                    }
                }.disabled(session.syncing)
            }
        }
    }
}

struct GuideOptions: View {
    @EnvironmentObject var session: Session
    var body: some View {
        Form {
            Section(session.sample ? "Sample channels" : "XMLTV") {
                Text(session.guideStatus)
                if session.catalogue?.guideURL != nil {
                    Button("Refresh listings") { session.refreshGuide() }
                }
            }
            Section {
                Text("Tap a channel to watch. Use the list button beside a channel for its schedule. The guide uses your iPhone’s time zone.")
                Text("Listings depend on your service. Luma checks the playlist for a guide on the same server or uses the XMLTV address you provided.")
            }
        }
        .navigationTitle("TV guide")
    }
}

struct AppInfo: View {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    static let project = URL(string: "https://github.com/seogstone/luma-tv/tree/codex/ios-native/ios")!
    var body: some View {
        Form {
            Section {
                Text("Development builds update through Xcode. Open the iPhone project to check for changes and follow the installation guide.")
                Link("Check iPhone source and updates", destination: Self.project)
                ShareLink(item: Self.project) { Label("Share Luma TV for iPhone", systemImage: "square.and.arrow.up") }
            } header: {
                Text("Luma TV for iPhone · " + Self.version)
            } footer: {
                Text("Shares the public iPhone project only. Each viewer signs their own development build and links their own profile.")
            }
        }
        .navigationTitle("Check for updates")
    }
}
