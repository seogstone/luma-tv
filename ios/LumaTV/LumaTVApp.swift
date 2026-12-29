import SwiftUI

@main
struct LumaTVApp: App {
    @StateObject private var session = Session()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .preferredColorScheme(.dark)
                .tint(Palette.accent(session.preferences.accent))
        }
    }
}

enum Palette {
    static let background = Color(rgb: 0x090F19)
    static let panel = Color(rgb: 0x101A28)
    static let row = Color(rgb: 0x192738)
    static let ink = Color(rgb: 0x06251E)
    static let cool = Color(rgb: 0xAFC0D4)
    static let names = ["Mint", "Sky", "Blue", "Violet", "Rose", "Coral", "Gold", "Lime"]
    static func accent(_ name: String) -> Color {
        let values = [0x81F4CA, 0x6CDEFF, 0x88BAFF, 0xC4A5FF, 0xFFA1D6, 0xFF927F, 0xFFC65F, 0xB8E96C]
        return Color(rgb: values[names.firstIndex(of: name) ?? 0])
    }
}

extension Color {
    init(rgb: Int) {
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

struct Brand: View {
    var body: some View {
        HStack(spacing: 7) {
            Image("Mark").resizable().scaledToFit().frame(width: 23, height: 30)
            Text("Luma").font(.title2.bold()).tracking(-0.8)
            Text("TV").font(.subheadline.bold()).tracking(1).foregroundStyle(.tint)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Luma TV")
    }
}

struct RootView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()
            Group {
                if session.busy {
                    VStack(spacing: 24) {
                        Brand()
                        ProgressView("Loading channels…").tint(.white)
                        Button("Cancel", action: session.reset)
                    }
                } else if let catalogue = session.catalogue {
                    TVGuide(catalogue: catalogue, playback: session.playback)
                } else {
                    Welcome()
                }
            }
            .accessibilityHidden(session.menu)
            .allowsHitTesting(!session.menu)
            if session.menu { ServiceMenu() }
        }
        .sheet(item: $session.page) { page in
            NavigationStack {
                Group {
                    switch page {
                    case .provider: ProviderForm()
                    case .profiles: ProfileList()
                    case .customise: Customise(initial: session.preferences)
                    case .guide: GuideOptions()
                    case .updates: AppInfo()
                    case .schedule(let channel): ScheduleView(channel: channel)
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { session.page = nil }
                    }
                }
            }
            .privacyCover(phase)
        }
        .fullScreenCover(isPresented: $session.fullscreen) {
            Watching(playback: session.playback)
                .privacyCover(phase)
        }
        .alert("Luma TV", isPresented: Binding(get: { session.failure != nil }, set: { if !$0 { session.failure = nil } })) {
            if let choice = session.library.selection, session.catalogue == nil {
                Button("Retry") { session.select(choice) }
            }
            Button("OK", role: .cancel) { session.failure = nil }
        } message: { Text(session.failure ?? "") }
        .privacyCover(phase)
        .task { session.open() }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await session.refreshProfileIfNeeded()
                do { try await Task.sleep(for: .seconds(900)) } catch { return }
            }
        }
    }
}

private extension View {
    func privacyCover(_ phase: ScenePhase) -> some View {
        overlay {
            if phase != .active {
                Palette.background.ignoresSafeArea().overlay { Brand() }
            }
        }
    }
}

private struct Watching: View {
    @EnvironmentObject var session: Session
    @ObservedObject var playback: Playback

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { clock in
            FullScreenPlayer(playback: playback,
                programme: playback.channel.flatMap { session.catalogue?.guide.current($0, at: clock.date) },
                history: session.history, onSelect: { session.watch($0, expand: true) },
                close: { session.fullscreen = false })
        }
    }
}

private struct Welcome: View {
    @EnvironmentObject var session: Session
    @Environment(\.verticalSizeClass) private var height
    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Brand()
                    Spacer(minLength: height == .compact ? 8 : 98)
                    Text("Connect your\nTV service").font(.largeTitle.bold()).tracking(-1)
                        .accessibilityAddTraits(.isHeader)
                    Text("Use your Luma profile or sign in with a TV provider you’re authorised to use.")
                        .foregroundStyle(Palette.cool)
                    VStack(spacing: 10) {
                        if session.library.service != nil {
                            action("Use saved service", icon: "tv", main: true) { session.select(.local) }
                        }
                        action(session.library.profiles.isEmpty ? "Link a profile" : "Choose a profile",
                               icon: "person.crop.circle", main: session.library.service == nil) { session.page = .profiles }
                        action("Sign in with Xtream or M3U", icon: "rectangle.connected.to.line.below") { session.page = .provider }
                        Button { session.select(.sample) } label: {
                            Label("Explore sample channels", systemImage: "play.fill")
                                .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .accessibilityIdentifier("sample")
                    }
                    Text("No channels or subscription included.").font(.footnote)
                        .foregroundStyle(Palette.cool).frame(maxWidth: .infinity)
                }
                .padding(24)
                .frame(maxWidth: 490, minHeight: geometry.size.height, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background {
            GeometryReader { bounds in
                Image("Aurora").resizable().scaledToFill()
                    .frame(width: bounds.size.width, height: bounds.size.height * 0.67, alignment: .top)
                    .clipped().overlay {
                        LinearGradient(colors: [.black.opacity(0.35), .clear, Palette.background.opacity(0.9), Palette.background],
                                       startPoint: .top, endPoint: .bottom)
                    }
            }.ignoresSafeArea()
        }
    }

    private func action(_ title: String, icon: String, main: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                Text(title).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
            }
            .font(.headline).padding(.horizontal, 18).padding(.vertical, 14).frame(minHeight: 54)
            .foregroundStyle(main ? Palette.ink : Color.white)
            .background(main ? Palette.accent(session.preferences.accent) : Palette.row, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}
