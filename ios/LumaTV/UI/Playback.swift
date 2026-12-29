import AVFoundation
import AVKit
import Combine
import SwiftUI
import UIKit

/// The guide owns the player. Presenting or dismissing the cover never starts a second stream.
@MainActor
final class Playback: ObservableObject {
    enum Phase { case loading, playing, paused, failed, ended }

    @Published private(set) var channel: Channel?
    @Published private(set) var phase: Phase = .paused
    private(set) var player = AVPlayer()
    private var subscriptions = Set<AnyCancellable>()
    private var timeout: Task<Void, Never>?

    func play(_ channel: Channel) {
        resetItem()
        self.channel = channel
        if player.status == .failed { player = AVPlayer() }
        let isSample = channel.url.isFileURL && channel.url.standardizedFileURL.path
            .hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path + "/")
        guard isSample || isAllowed(channel.url) else {
            finish(.failed)
            return
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        let item = AVPlayerItem(url: channel.url)
        let notifications = NotificationCenter.default

        // KVO and end notifications can arrive off the main thread, even after a channel change.
        item.publisher(for: \.status)
            .combineLatest(player.publisher(for: \.timeControlStatus), player.publisher(for: \.status))
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, self.player.currentItem === item else { return }
                self.updatePhase(for: item)
            }
            .store(in: &subscriptions)

        notifications.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, self.player.currentItem === item else { return }
                self.finish(.failed)
            }
            .store(in: &subscriptions)

        notifications.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, self.player.currentItem === item else { return }
                if self.channel?.url.isFileURL == true, UIApplication.shared.applicationState == .active {
                    self.player.seek(to: .zero)
                    self.player.play()
                } else {
                    self.finish(.ended)
                }
            }
            .store(in: &subscriptions)

        notifications.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.player.pause() }
            .store(in: &subscriptions)

        phase = .loading
        player.replaceCurrentItem(with: item)
        player.play()
        updatePhase(for: item)
    }

    func stop() {
        finish(.paused)
        channel = nil
    }

    func toggle() {
        switch phase {
        case .failed, .ended:
            if let channel { play(channel) }
        case .paused: player.play()
        case .playing, .loading: player.pause()
        }
    }

    private func updatePhase(for item: AVPlayerItem) {
        if item.status == .failed || player.status == .failed {
            // Provider errors can include the complete stream URL. Never display or persist them.
            finish(.failed)
        } else if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            phase = .loading
            if timeout == nil {
                timeout = Task { [weak self, weak item] in
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    guard let self, let item, self.player.currentItem === item else { return }
                    self.finish(.failed)
                }
            }
        } else {
            timeout?.cancel()
            timeout = nil
            phase = player.timeControlStatus == .playing ? .playing : .paused
        }
    }

    private func resetItem() {
        timeout?.cancel()
        timeout = nil
        subscriptions.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func finish(_ phase: Phase) {
        resetItem()
        self.phase = phase
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

private struct PreviewVideo: UIViewRepresentable {
    let player: AVPlayer

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}

struct PlayerPanel: View {
    @ObservedObject var playback: Playback
    let programme: Programme?
    let expand: () -> Void
    let close: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var action: (label: String, symbol: String) {
        switch playback.phase {
        case .failed: return ("Retry", "arrow.clockwise")
        case .ended: return ("Play again", "arrow.counterclockwise")
        case .paused: return ("Play", "play.fill")
        case .loading, .playing: return ("Pause", "pause.fill")
        }
    }

    private var caption: String {
        switch playback.phase {
        case .loading: return "Connecting…"
        case .failed: return "Couldn’t play channel"
        case .ended: return "Stream ended"
        case .paused: return "Paused"
        case .playing: return programme?.title ?? playback.channel?.category ?? ""
        }
    }

    var body: some View {
        if let channel = playback.channel {
            HStack(spacing: 0) {
                Button(action: expand) {
                    HStack(spacing: 10) {
                        if !typeSize.isAccessibilitySize {
                            PreviewVideo(player: playback.player)
                                .frame(width: 112, height: 63)
                                .background(.black)
                                .overlay {
                                    if playback.phase == .loading { ProgressView().tint(.white) }
                                }
                                .overlay(alignment: .bottomTrailing) {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.caption.bold()).padding(5)
                                        .background(.black.opacity(0.65), in: Circle())
                                        .padding(4)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(channel.name).font(.subheadline.bold()).lineLimit(1)
                            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Watch \(channel.name) full screen")
                .accessibilityValue(caption)
                .accessibilityIdentifier("player.expand")

                Button(action: playback.toggle) {
                    Image(systemName: action.symbol).foregroundStyle(.tint)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(action.label)
                Button(action: close) {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Stop preview")
            }
            .buttonStyle(.plain)
            .padding(10)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

private struct VideoControls: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.updatesNowPlayingInfoCenter = false
        controller.allowsVideoFrameAnalysis = false
        controller.allowsPictureInPicturePlayback = false
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player = nil
    }
}

struct FullScreenPlayer: View {
    @ObservedObject var playback: Playback
    let programme: Programme?
    let history: [Channel]
    let onSelect: (Channel) -> Void
    let close: () -> Void
    @State private var showHistory = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.verticalSizeClass) private var verticalSize

    private var recent: [Channel] {
        Array(history.filter { $0.id != playback.channel?.id }.prefix(12))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: close) {
                    Image(systemName: "chevron.down").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Return to guide")
                .accessibilityIdentifier("player.collapse")
                VStack(alignment: .leading) {
                    Text(playback.channel?.name ?? "").font(.headline)
                    if verticalSize == .compact, let programme {
                        Text(programme.title).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                Spacer()
                if !recent.isEmpty {
                    Button { showHistory = true } label: {
                        Image(systemName: "clock.arrow.circlepath").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Recent channels")
                }
            }
            .padding(.horizontal, 8)
            .buttonStyle(.plain)

            Group {
                switch playback.phase {
                case .failed, .ended:
                    ContentUnavailableView {
                        Label(playback.phase == .failed ? "Couldn’t play channel" : "Stream ended",
                              systemImage: "tv.slash")
                    } description: {
                        if playback.phase == .failed {
                            Text("Check your connection or try another channel. Some stream formats aren’t supported on iPhone.")
                        }
                    } actions: {
                        Button(playback.phase == .failed ? "Retry" : "Play again", action: playback.toggle)
                            .buttonStyle(.borderedProminent)
                    }
                default:
                    VideoControls(player: playback.player)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if verticalSize != .compact, let programme {
                VStack(alignment: .leading, spacing: 6) {
                    Text(programme.title).font(.title3.bold()).lineLimit(2)
                    Text("\(programme.start, style: .time) – \(programme.end, style: .time)")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(verticalSize == .compact)
        .sheet(isPresented: $showHistory) {
            NavigationStack {
                List(recent) { channel in
                    Button {
                        showHistory = false
                        onSelect(channel)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(channel.name).font(.headline)
                                Text(channel.category).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "play.fill").foregroundStyle(.tint)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .navigationTitle("Recent channels")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    Button("Done") { showHistory = false }
                }
            }
            .presentationDetents([.medium, .large])
            .privacyCover(phase)
        }
    }
}
