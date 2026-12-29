import ImageIO
import SwiftUI

struct TVGuide: View {
    @EnvironmentObject var session: Session
    let catalogue: Catalogue
    @ObservedObject var playback: Playback
    @State private var search = false
    @FocusState private var focus: Bool
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { clock in
            VStack(spacing: 0) {
                header
                if playback.channel != nil {
                    PlayerPanel(playback: playback,
                        programme: playback.channel.flatMap { catalogue.guide.current($0, at: clock.date) },
                        expand: { session.fullscreen = true }, close: playback.stop)
                        .padding(.horizontal).padding(.bottom, 8)
                }
                if search { searchField }
                filters
                listings(at: clock.date)
            }
        }
        .background(LinearGradient(colors: [Palette.panel, Palette.background], startPoint: .top, endPoint: .center)
            .ignoresSafeArea())
    }

    private var header: some View {
        HStack(spacing: 6) {
            Brand()
            Spacer()
            Button {
                search.toggle()
                focus = search
                if !search { session.query = "" }
            } label: {
                Image(systemName: search ? "xmark" : "magnifyingglass").frame(width: 44, height: 44)
            }
            .accessibilityLabel(search ? "Close search" : "Search")
            .accessibilityIdentifier("search")
            Button {
                focus = false
                session.menu = true
            } label: {
                Label("Service", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Palette.row, in: Capsule()).frame(minHeight: 44)
            }
            .disabled(session.syncing)
            .accessibilityIdentifier("service")
        }
        .buttonStyle(.plain).padding(.horizontal).padding(.vertical, height == .compact ? 0 : 6)
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass")
            TextField("Channels and programmes", text: $session.query)
                .focused($focus).autocorrectionDisabled().submitLabel(.search)
                .accessibilityIdentifier("query")
            if !session.query.isEmpty {
                Button { session.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }.accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 46)
        .background(Palette.row, in: RoundedRectangle(cornerRadius: 12)).padding(.horizontal)
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(.all)
                chip(.favourites, icon: "star.fill")
                if !session.history.isEmpty { chip(.recent, icon: "clock") }
                chip(.sports, icon: "sportscourt")
                ForEach(session.categories.filter { !session.preferences.hidden.contains($0) }, id: \.self) { name in
                    if name != "Sports" { chip(.category(name)) }
                }
            }
            .padding(.horizontal).padding(.vertical, 4)
        }
    }

    private func chip(_ item: SectionFilter, icon: String? = nil) -> some View {
        let selected = session.filter == item
        return Button { session.filter = item } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.caption) }
                Text(item.title)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .foregroundStyle(selected ? Palette.ink : Palette.cool)
            .background(selected ? Palette.accent(session.preferences.accent) : Palette.row, in: Capsule())
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("filter." + item.title)
    }

    private func listings(at now: Date) -> some View {
        let channels = session.filter.channels(in: catalogue, preferences: session.preferences, history: session.history,
                                               query: session.query, now: now)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(session.sample ? "Sample guide" : "TV guide").font(.title2.bold())
                    if session.syncing { ProgressView().controlSize(.small) }
                    Spacer()
                    Text(now, style: .time).font(.subheadline.monospacedDigit()).foregroundStyle(Palette.cool)
                }
                .padding(.vertical, 12)
                .accessibilityAddTraits(.isHeader)
                if !session.sample, session.guideStatus.contains("unavailable") {
                    Button("Listings unavailable · Retry", action: session.refreshGuide).font(.footnote).padding(.bottom)
                }
                if channels.isEmpty {
                    ContentUnavailableView(
                        session.filter == .favourites && session.query.isEmpty ? "No favourites yet" : "No matching channels",
                        systemImage: session.filter == .favourites ? "star" : "magnifyingglass",
                        description: Text(session.filter == .favourites ? "Tap the star beside a channel to save it." : "Try another search or category. Check hidden categories in Customise."))
                }
                ForEach(channels) { channel in
                    let schedule = catalogue.guide.schedule(for: channel, at: now)
                    ChannelRow(channel: channel, now: now,
                               current: schedule.first(where: { $0.start <= now }),
                               next: schedule.first(where: { $0.start > now }),
                               selected: playback.channel == channel)
                    Divider().overlay(Palette.row)
                }
            }
            .padding(.horizontal)
        }
        .scrollDismissesKeyboard(.interactively)
        .id(session.filter)
    }
}

private struct ChannelRow: View {
    @EnvironmentObject var session: Session
    @Environment(\.dynamicTypeSize) private var type
    let channel: Channel
    let now: Date
    let current: Programme?
    let next: Programme?
    let selected: Bool
    private var favourite: Bool { session.preferences.favourites.contains(channel.familyID) }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            Button { session.watch(channel) } label: {
                HStack(spacing: 12) {
                    if !type.isAccessibilitySize { StationMark(channel: channel, playing: selected) }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(channel.name).font(.headline).lineLimit(2)
                            .foregroundStyle(selected ? Palette.accent(session.preferences.accent) : Color.white)
                        if let current {
                            Text(current.title).font(.subheadline).lineLimit(2)
                            let length = current.end.timeIntervalSince(current.start)
                            ProgressView(value: min(1, max(0, now.timeIntervalSince(current.start) / max(1, length))))
                                .accessibilityLabel("Programme progress")
                        } else {
                            Text(channel.category).font(.subheadline).foregroundStyle(Palette.cool)
                        }
                        if let next {
                            Text("\(next.start, style: .time)  \(next.title)").font(.caption).foregroundStyle(Palette.cool).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 16).padding(.trailing, 6).frame(minHeight: 60).contentShape(Rectangle())
            }
            .accessibilityHint(selected || !session.preferences.preview ? "Watch full screen" : "Start preview")
            .accessibilityIdentifier("watch." + channel.id)

            VStack(spacing: 0) {
                Button { session.toggle(channel) } label: {
                    Image(systemName: favourite ? "star.fill" : "star")
                        .foregroundStyle(favourite ? Palette.accent(session.preferences.accent) : Palette.cool)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .disabled(session.syncing)
                .accessibilityIdentifier("favourite." + channel.id)
                .accessibilityLabel((favourite ? "Remove from favourites, " : "Add to favourites, ") + channel.name)

                Button { session.page = .schedule(channel) } label: {
                    Image(systemName: "list.bullet.rectangle").foregroundStyle(Palette.cool)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Schedule for " + channel.name)
                .accessibilityIdentifier("schedule." + channel.id)
            }
        }
        .buttonStyle(.plain)
    }
}

private struct StationMark: View {
    let channel: Channel
    let playing: Bool
    @State private var logo: UIImage?
    private var initials: String {
        let words = channel.name.split(separator: " ")
        if words.count < 2 { return String(channel.name.prefix(2)).uppercased() }
        return words.prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    var body: some View {
        let index = channel.name.utf8.reduce(0) { ($0 + Int($1)) % Palette.names.count }
        let colour = Palette.accent(Palette.names[index])
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(colour.opacity(0.13))
            if playing {
                Image(systemName: "waveform").foregroundStyle(.tint).font(.title2)
            } else if let logo {
                Image(uiImage: logo).resizable().scaledToFit().padding(4)
            } else {
                Text(initials).font(.headline.bold()).foregroundStyle(colour).lineLimit(1)
            }
        }
        .frame(width: 48, height: 48).accessibilityHidden(true)
        .task(id: channel.logo) {
            logo = nil
            guard let url = channel.logo, Provider.sameOrigin(channel.url, url),
                  let bytes = try? await Provider.download(url, limit: 500_000),
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 150
                  ] as CFDictionary), !Task.isCancelled else { return }
            logo = UIImage(cgImage: image)
        }
    }
}

struct ScheduleView: View {
    @EnvironmentObject var session: Session
    let channel: Channel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { clock in
            let schedule = session.catalogue?.guide.schedule(for: channel, at: clock.date) ?? []
            List {
                Button {
                    session.page = nil
                    session.watch(channel)
                } label: { Label("Watch " + channel.name, systemImage: "play.fill").font(.headline) }
                if schedule.isEmpty { Text("No listings for this channel.").foregroundStyle(.secondary) }
                ForEach(schedule) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            if item.start <= clock.date { Text("ON NOW").foregroundStyle(.tint).bold() }
                            Text(item.start, format: .dateTime.weekday().hour().minute())
                            Text("– \(item.end, style: .time)")
                        }.font(.caption)
                        Text(item.title).font(.headline)
                        if let summary = item.summary { Text(summary).font(.subheadline).foregroundStyle(.secondary) }
                    }.padding(.vertical, 6)
                }
            }
        }
        .navigationTitle(channel.name)
    }
}
