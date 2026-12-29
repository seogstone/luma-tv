#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif

func isAllowed(_ url: URL) -> Bool {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
          parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
          parts.fragment == nil, (1...65535).contains(parts.port ?? 443),
          let host = parts.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
          !host.isEmpty, !host.contains(where: \.isWhitespace),
          host.rangeOfCharacter(from: CharacterSet(charactersIn: "\\/@?#%").union(.controlCharacters)) == nil
    else { return false }
    // Check literal addresses without resolving arbitrary names during import.
    // DNS resolution and network policy are separate from this check.
    if host.contains(":") {
        let literal = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var address = in6_addr()
        guard inet_pton(AF_INET6, literal, &address) == 1 else { return false }
        return withUnsafeBytes(of: address) { $0[0] & 0xe0 == 0x20 }
    }
    var address = in_addr()
    if inet_aton(host, &address) != 0 {
        let ip = UInt32(bigEndian: address.s_addr)
        let first = ip >> 24, second = (ip >> 16) & 255
        return first > 0 && first < 224 && first != 10 && first != 127 &&
            !(first == 169 && second == 254) && !(first == 192 && second == 168) &&
            !(first == 172 && (16...31).contains(second)) && !(first == 100 && (64...127).contains(second))
    }
    return host.contains(".") && !host.hasSuffix(".localhost") && !host.hasSuffix(".local")
}

struct Channel: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let category: String
    let url: URL
    let logo: URL?
    let guideID: String?
    let familyID: String

    init(id: String, name: String, category: String, url: URL, logo: URL? = nil,
         guideID: String? = nil, familyID: String? = nil) {
        self.id = id
        self.name = name
        self.category = category
        self.url = url
        self.logo = logo
        self.guideID = guideID
        self.familyID = familyID ?? id
    }
}

// Luma Profiles uses one favourite/alias key for all resolutions of a station.
// Only the display name, country and language enter the shared key.
private enum StationKey {
    private static let countries = Set(Locale.Region.isoRegions.map(\.identifier))
    private static let prefix = try! NSRegularExpression(
        pattern: #"(?i)^[\[|(]?\s*([a-z]{2}|usa)\s*(?:[\]|):•]|-\s|$)"#
    )
    private static let quality: NSRegularExpression = {
        let rate = #"[0-9]{2,3}(?:[.,][0-9]{1,3})?"#
        let spaced = #"\s+(?:23|24|25|29|30|47|48|49|50|59|60|100|119|120)(?:[.,][0-9]{1,3})?(?=\s*(?:$|[\])|/_-]))"#
        let fps = #"(?:@?\#(rate)(?:\s*(?:fps|hz))?|\#(spaced))?"#
        let pixels = #"(?:(?:3840x)?2160|(?:1920x)?1080|(?:1280x)?720|576|480)(?:[pi]\#(fps))?|360p\#(fps)"#
        let format = #"4k|uhd|ultra[ -]?hd|fhd|full[ -]?hd|hd|sd|hevc|avc|av1|[hx][. -]?26[45]|mpeg[ -]?[24]"#
        return try! NSRegularExpression(
            pattern: #"(?i)(?<![\p{L}\d])(?:\#(format)|\#(pixels)|\#(rate)\s*(?:fps|hz))(?![\p{L}\d])"#
        )
    }()
    private static let separators = CharacterSet(charactersIn: " \t,|:/_-•")
    private static let hex = Array("0123456789abcdef".utf8)

    static func digest(_ text: String) -> String {
        let bytes = SHA256.hash(data: Data(text.utf8))
        return String(decoding: bytes.flatMap { [hex[Int($0 >> 4)], hex[Int($0 & 15)]] }, as: UTF8.self)
    }

    private static func country(_ code: String) -> String {
        switch code.uppercased() {
        case "USA": return "US"
        case "UK": return "GB"
        default: return code
        }
    }

    private static func split(_ text: String) -> (code: String, rest: String) {
        let indicators = text.unicodeScalars.prefix(2)
        if indicators.count == 2, indicators.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) {
            let code = String(decoding: indicators.map { UInt8($0.value - 0x1F1E6 + 65) }, as: UTF8.self)
            if countries.contains(code) { return (code, String(text.dropFirst())) }
        }
        if let match = prefix.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let codeRange = Range(match.range(at: 1), in: text), let full = Range(match.range, in: text) {
            let code = country(text[codeRange].uppercased())
            if code != "SD", code != "TV", countries.contains(code) {
                return (code, String(text[full.upperBound...]))
            }
        }
        return ("", text)
    }

    static func family(name: String, category: String, region: String, language: String) -> String {
        let label = split(name)
        let inferred = label.code.isEmpty ? split(category).code : label.code
        let code = region.isEmpty ? inferred : country(region)
        let rest = label.rest.trimmingCharacters(in: separators)
        let base = !label.code.isEmpty && label.code == code.uppercased() && !rest.isEmpty ? rest : name
        var display = quality.stringByReplacingMatches(in: base, range: NSRange(base.startIndex..., in: base),
                                                       withTemplate: " ")
        if display != base {
            display = display.replacingOccurrences(of: #"[\[(][\s,|:/._-]*[\])]"#, with: " ",
                                                   options: .regularExpression)
                .trimmingCharacters(in: separators)
        }
        let station = (display.isEmpty ? base : display).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return digest("\(station)\n\(code)\n\(language)".lowercased())
    }
}

private extension String {
    var cleaned: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonEmpty: String? { isEmpty ? nil : self }
}

enum Playlist {
    enum Failure: LocalizedError {
        case invalid, stream, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: return "No playable HTTPS channels found. Check your playlist or service details."
            case .stream: return "This is a single HLS stream. Enter an M3U channel list."
            case .tooLarge: return "This list is too large. Try a smaller channel list."
            }
        }
    }

    private static func resolve(_ value: String?, from base: URL?) -> URL? {
        guard let value = value?.cleaned.nonEmpty, !value.hasPrefix("?"), !value.contains("\\"),
              let url = URL(string: value, relativeTo: base)?.absoluteURL, isAllowed(url) else { return nil }
        return url
    }

    private struct Catalog {
        var channels = [Channel]()
        var seen = Set<String>()
        var size = 0

        mutating func add(name: String, group: String, url: URL, logo: URL?, guideID: String?,
                          country: String?, language: String?) throws {
            let id = StationKey.digest(url.absoluteString)
            guard seen.insert(id).inserted else { return }
            size += name.utf8.count + group.utf8.count + url.absoluteString.utf8.count
            size += (logo?.absoluteString.utf8.count ?? 0) + (guideID?.utf8.count ?? 0)
            guard channels.count < 30_000, size <= 16_777_216 else { throw Failure.tooLarge }
            let family = StationKey.family(name: name, category: group, region: country ?? "", language: language ?? "")
            channels.append(Channel(id: id, name: name, category: group.nonEmpty ?? "Other", url: url,
                                    logo: logo, guideID: guideID?.nonEmpty, familyID: family))
        }
    }

    // A quoted attribute may contain a comma. The first comma outside the attributes
    // starts the channel title, which can itself contain commas.
    private static func metadata(_ line: Substring) -> [String: String] {
        var attributes = [String: String]()
        var tail = line
        while !tail.isEmpty {
            if tail.first == "," {
                attributes["title"] = String(tail.dropFirst()).cleaned
                break
            }
            if tail.first?.isWhitespace == true { tail.removeFirst(); continue }
            let key = tail.prefix { !$0.isWhitespace && $0 != "=" && $0 != "," }.lowercased()
            tail = tail.drop(while: { !$0.isWhitespace && $0 != "=" && $0 != "," }).drop(while: \.isWhitespace)
            guard tail.first == "=" else { continue }
            tail = tail.dropFirst().drop(while: \.isWhitespace)
            var value = ""
            if let quote = tail.first, quote == "\"" || quote == "'" {
                tail.removeFirst()
                while let next = tail.popFirst(), next != quote {
                    if next == "\\", tail.first == quote { value.append(tail.removeFirst()) }
                    else { value.append(next) }
                }
            } else {
                value = String(tail.prefix { !$0.isWhitespace && $0 != "," })
                tail = tail.drop(while: { !$0.isWhitespace && $0 != "," })
            }
            attributes[key] = value.cleaned
        }
        return attributes
    }

    static func parse(_ data: Data, relativeTo url: URL) throws -> (channels: [Channel], guideURL: URL?) {
        guard data.count <= 16_777_216 else { throw Failure.tooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw Failure.invalid }
        var catalog = Catalog()
        var guideURL: URL?
        var info = [String: String]()
        var extended = false
        var remaining = text.drop(while: { $0 == "\u{FEFF}" })
        while !remaining.isEmpty {
            try Task.checkCancellation()
            let raw = remaining.prefix { !$0.isNewline }
            remaining = remaining[raw.endIndex...].dropFirst()
            guard raw.utf8.count <= 16_384 else { throw Failure.tooLarge }
            let line = String(raw).cleaned
            if line.isEmpty { continue }
            let marker = line.prefix(8).uppercased()
            if marker.hasPrefix("#EXT-X-") { throw Failure.stream }
            if marker.hasPrefix("#EXTM3U") {
                let header = metadata(line.dropFirst(7))
                if !extended, let links = header["url-tvg"] ?? header["x-tvg-url"] {
                    let feeds = links.replacingOccurrences(of: #"(?i),\s*(?=https?://)"#, with: "\n",
                                                           options: .regularExpression)
                    guideURL = feeds.split(separator: "\n").lazy.compactMap { resolve(String($0), from: url) }.first
                }
                extended = true
            } else if marker == "#EXTINF:" {
                info = metadata(line.dropFirst(8))
            } else if marker == "#EXTGRP:" {
                info["group-title"] = String(line.dropFirst(8)).cleaned
            } else if !line.hasPrefix("#") {
                guard !line.hasPrefix("<") else { throw Failure.invalid }
                defer { info = [:] }
                let relative = !info.isEmpty || (extended && (line.contains("/") || line.contains(".")))
                guard let stream = resolve(line, from: relative ? url : nil) else { continue }
                let name = info["title"]?.nonEmpty ?? info["tvg-name"]?.nonEmpty
                    ?? "Channel \(info["tvg-chno"] ?? String(catalog.channels.count + 1))"
                try catalog.add(name: name, group: info["group-title"] ?? "", url: stream,
                                logo: resolve(info["tvg-logo"], from: url), guideID: info["tvg-id"],
                                country: info["tvg-country"], language: info["tvg-language"])
            }
        }
        guard !catalog.channels.isEmpty else { throw Failure.invalid }
        return (catalog.channels, guideURL)
    }

    // Provider implementations vary between numbers and strings for the same IDs.
    private struct Row: Decodable {
        enum Key: String, CodingKey {
            case stream_id, name, category_id, category_name, stream_icon, epg_channel_id, country, language
        }
        private var fields = [Key: String]()
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Key.self)
            for key in values.allKeys {
                if let text = try? values.decode(String.self, forKey: key), text.utf8.count <= 2048 {
                    fields[key] = text.cleaned
                } else if let number = try? values.decode(UInt64.self, forKey: key) {
                    fields[key] = String(number)
                }
            }
        }
        subscript(_ key: Key) -> String { fields[key] ?? "" }
    }

    private struct Rows: Decodable {
        let items: [Row]
        init(from decoder: Decoder) throws {
            var input = try decoder.unkeyedContainer()
            guard let count = input.count, count <= 30_000 else { throw Failure.tooLarge }
            var rows = [Row]()
            rows.reserveCapacity(count)
            while !input.isAtEnd {
                try Task.checkCancellation()
                rows.append(try input.decode(Row.self))
            }
            items = rows
        }
    }

    static func xtream(streams: Data, categories: Data?, server: URL,
                       username: String, password: String) throws -> [Channel] {
        guard streams.count <= 32_000_000, (categories?.count ?? 0) <= 4_000_000 else { throw Failure.tooLarge }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard isAllowed(server), !["", ".", ".."].contains(username), !["", ".", ".."].contains(password),
              var base = URLComponents(url: server, resolvingAgainstBaseURL: true), base.query == nil,
              let user = username.addingPercentEncoding(withAllowedCharacters: allowed),
              let pass = password.addingPercentEncoding(withAllowedCharacters: allowed) else { throw Failure.invalid }
        let rows: [Row]
        do { rows = try JSONDecoder().decode(Rows.self, from: streams).items }
        catch let error as Failure { throw error }
        catch { try Task.checkCancellation(); throw Failure.invalid }
        var groups = [String: String]()
        if let categories, let items = try? JSONDecoder().decode(Rows.self, from: categories).items {
            for item in items where !item[.category_id].isEmpty {
                groups[item[.category_id]] = item[.category_name].nonEmpty
            }
        }
        let path = base.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let root = (path.isEmpty ? "" : "/\(path)") + "/live/\(user)/\(pass)/"
        var catalog = Catalog()
        for row in rows {
            try Task.checkCancellation()
            let id = row[.stream_id]
            guard (1...20).contains(id.utf8.count), id.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
            base.percentEncodedPath = root + id + ".m3u8"
            guard let stream = base.url else { continue }
            try catalog.add(name: row[.name].nonEmpty ?? "Channel \(id)",
                            group: groups[row[.category_id]] ?? row[.category_name], url: stream,
                            logo: resolve(row[.stream_icon], from: server), guideID: row[.epg_channel_id],
                            country: row[.country], language: row[.language])
        }
        guard !catalog.channels.isEmpty else { throw Failure.invalid }
        return catalog.channels
    }
}

struct Programme: Identifiable, Hashable, Sendable {
    let channelID: String
    let title: String
    let start: Date
    let end: Date
    let summary: String?
    var id: String { "\(channelID):\(start.timeIntervalSinceReferenceDate)" }
}

struct Guide: Sendable {
    private let rows: [String: [Programme]]
    private let aliases: [String: String]

    init(programmes: [Programme], aliases: [String: String] = [:]) {
        self.aliases = aliases
        rows = Dictionary(grouping: programmes, by: { $0.channelID.lowercased() }).mapValues { entries in
            var starts = Set<Date>()
            return entries.filter { $0.end > $0.start && starts.insert($0.start).inserted }
                .sorted { $0.start < $1.start }
        }
    }

    func schedule(for channel: Channel, at date: Date) -> [Programme] {
        let name = channel.name.lowercased()
        let key = channel.guideID?.lowercased() ?? channel.id.lowercased()
        let entries = rows[key] ?? rows[aliases[name] ?? name] ?? []
        return entries.filter { $0.end > date }
    }

    enum Failure: LocalizedError {
        case invalid
        var errorDescription: String? { "The TV guide is unavailable. Check the XMLTV feed." }
    }

    static func parse(_ data: Data) throws -> Guide {
        // Accept XMLTV's ordinary external DOCTYPE without loading it. Reject entity
        // declarations outright, including wide encodings that could bypass this check.
        guard data.count <= 64_000_000, !data.contains(0), data.range(of: Data("<!ENTITY".utf8)) == nil
        else { throw Failure.invalid }
        let reader = XMLTVReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        let success = parser.parse()
        try Task.checkCancellation()
        guard success, parser.parserError == nil, !reader.programmes.isEmpty else { throw Failure.invalid }
        return Guide(programmes: reader.programmes, aliases: reader.aliases)
    }
}

private final class XMLTVReader: NSObject, XMLParserDelegate {
    private(set) var programmes = [Programme]()
    private(set) var aliases = [String: String]()
    private var depth = 0
    private var element = ""
    private var attributes = [String: String]()
    private var title = ""
    private var summary = ""
    private var text = ""
    private var collecting = false
    private var dates = [String: Date]()
    private let formatter: DateFormatter = {
        let result = DateFormatter()
        result.locale = Locale(identifier: "en_US_POSIX")
        result.timeZone = TimeZone(secondsFromGMT: 0)
        result.dateFormat = "yyyyMMddHHmmss Z"
        return result
    }()

    private func date(_ value: String?) -> Date? {
        guard let value, value.utf8.count <= 32 else { return nil }
        if let date = dates[value] { return date }
        let parts = value.split(whereSeparator: \.isWhitespace)
        guard (1...2).contains(parts.count), [12, 14].contains(parts[0].count) else { return nil }
        let zone = parts.count == 1 || parts[1] == "UTC" ? "+0000" : String(parts[1])
        let stamp = parts[0].count == 12 ? String(parts[0]) + "00" : String(parts[0])
        guard let result = formatter.date(from: "\(stamp) \(zone)") else { return nil }
        if dates.count < 8192 { dates[value] = result }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes values: [String: String]) {
        depth += 1
        guard !Task.isCancelled, depth <= 32, depth > 1 || name == "tv" else {
            parser.abortParsing()
            return
        }
        if depth == 2 {
            element = name
            attributes = values
            title = ""
            summary = ""
        } else if depth == 3 {
            collecting = ["title", "desc", "display-name"].contains(name)
            text = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collecting && text.utf8.count < 4096 { text.append(contentsOf: string.prefix(4096)) }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if collecting { self.parser(parser, foundCharacters: String(decoding: data.prefix(4096), as: UTF8.self)) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { depth -= 1 }
        if depth == 3 {
            collecting = false
            if element == "channel", name == "display-name", let id = attributes["id"]?.cleaned.nonEmpty,
               id.utf8.count <= 2048, let display = text.cleaned.nonEmpty {
                aliases[display.lowercased()] = id.lowercased()
            } else if name == "title", title.isEmpty { title = text.cleaned }
            else if name == "desc", summary.isEmpty { summary = text.cleaned }
        } else if depth == 2, name == "programme", !title.isEmpty,
                  let channel = attributes["channel"]?.cleaned.nonEmpty, channel.utf8.count <= 2048,
                  let start = date(attributes["start"]), let end = date(attributes["stop"]), end > start {
            guard programmes.count < 250_000 else { parser.abortParsing(); return }
            programmes.append(Programme(channelID: channel, title: title, start: start, end: end,
                                        summary: summary.nonEmpty))
        }
    }
}
