import Foundation
import XCTest
@testable import LumaTV

final class GuideTests: XCTestCase {
    private let base = URL(string: "https://tv.example.org/list/guide.m3u?token=sample")!

    func testM3UAttributesRelativePathsAndFallbacks() throws {
        let text = """
        #EXTM3U x-tvg-url="guide.xml"
        #EXTINF:-1 tvg-name="Fallback" tvg-id='station.1' group-title="News, local" tvg-logo="a b.png",Morning, Noon
        ../live/42.m3u8
        #EXTINF:0 tvg-name="Coast" group-title=Sport,
        #EXTGRP:Local
        https://video.example.org/one
        https://video.example.org/one
        """
        let data = Data(("\u{FEFF}" + text.replacingOccurrences(of: "\n", with: "\r\n")).utf8)
        let list = try Playlist.parse(data, relativeTo: base)
        XCTAssertEqual(list.guideURL?.absoluteString, "https://tv.example.org/list/guide.xml")
        XCTAssertEqual(list.channels.map(\.name), ["Morning, Noon", "Coast"])
        XCTAssertEqual(list.channels.map(\.category), ["News, local", "Local"])
        let channel = try XCTUnwrap(list.channels.first)
        XCTAssertEqual(channel.guideID, "station.1")
        XCTAssertEqual(channel.logo?.absoluteString, "https://tv.example.org/list/a%20b.png")
        XCTAssertEqual(channel.url.absoluteString, "https://tv.example.org/live/42.m3u8")
    }

    func testFireTVFamilyKeysMatchAcrossPlaylistAndXtreamVariants() throws {
        let data = Data("""
        #EXTM3U
        #EXTINF:-1 tvg-language="English",UK: Coast [HD]
        one.m3u8
        #EXTINF:-1 tvg-country="GB" tvg-language="english",Coast 1080p50 HEVC
        two.m3u8
        #EXTINF:-1,🇺🇸 Coast 4K
        three.m3u8
        #EXTINF:-1 group-title="UK | Local",Coast
        four.m3u8
        """.utf8)
        let list = try Playlist.parse(data, relativeTo: base)
        let streams = Data(#"[{"name":"Coast (FHD)","stream_id":2,"country":"UK","language":"English"}]"#.utf8)
        let xtream = try Playlist.xtream(streams: streams, categories: nil, server: URL(string: "https://tv.example.org")!,
                                         username: "guest", password: "example")
        // Known SHA-256 values for "coast\ngb\nenglish", "coast\nus\n" and "coast\ngb\n".
        let expected = "54f90ba6885e565d386ff14e326f4efe3b8792e7e695a3ba52b36619c64f0d68"
        XCTAssertEqual(xtream.first?.familyID, expected)
        XCTAssertEqual(list.channels.map(\.familyID), [
            expected, expected,
            "d4bda8ffab849579c5c20c84a7ef76a66eff8017ff476c64d92d25fbcf9af792",
            "72d559be22be1faf9b2660524b03069cb12992d406a6a16718fbd592a4273b9a"
        ])
        XCTAssertEqual(Set(list.channels.map(\.id)).count, 4)
    }

    func testUnsafeURLsAreDiscardedWithoutLeakingTheirMetadata() throws {
        let lines = """
        #EXTM3U url-tvg="http://tv.example.org/guide.xml"
        #EXTINF:-1 tvg-id="ignored",Bad
        file:///etc/passwd
        http://tv.example.org/insecure
        https://name:password@tv.example.org/private
        https://localhost/internal
        https://[::1]/local
        https://[fd00::123]/local
        https://127.1/local
        https://192.168.1.2/local
        https://169.254.1.1/local
        https://10.10.0.1/local
        https://172.16.1.1/local
        https://tv.example.org:0/local
        https://tv.example.org:8080/user#fragment
        #EXTINF:-1 tvg-logo="http://tv.example.org/icon.png",Coast
        https://tv.example.org/good.m3u8
        """
        let list = try Playlist.parse(Data(lines.utf8), relativeTo: base)
        XCTAssertNil(list.guideURL)
        XCTAssertEqual(list.channels.map(\.name), ["Coast"])
        XCTAssertNil(list.channels.first?.guideID)
        XCTAssertNil(list.channels.first?.logo)
    }

    func testM3UGuideLinkPreservesQueryCommas() throws {
        let text = """
        #EXTM3U url-tvg="http://tv.example.org/one, https://tv.example.org/two?region=a,b,https://tv.example.org/three"
        https://tv.example.org/channel
        """
        let feed = try Playlist.parse(Data(text.utf8), relativeTo: base).guideURL
        XCTAssertEqual(feed?.absoluteString, "https://tv.example.org/two?region=a,b")
    }

    func testRejectsInvalidOrOversizedListsAndSingleHLS() {
        for text in ["", "<html>Sign in</html>", "plain words", "#EXTM3U\n#EXT-X-VERSION:3\ns.ts",
                     String(repeating: "a", count: 16_385)] {
            XCTAssertThrowsError(try Playlist.parse(Data(text.utf8), relativeTo: base))
        }
    }

    func testXtreamHLSPathEncodesCredentialsAndRejectsPathInjection() throws {
        let server = URL(string: "https://media.example.org:8443/gateway/")!
        let categories = Data(#"[{"category_id":7,"category_name":"Sport"}]"#.utf8)
        let streams = Data("""
        [{"stream_id":"42","category_id":"7","name":"Local","epg_channel_id":"local.1"},
         {"stream_id":43,"category_id":8,"name":"Coast","category_name":"News"},
         {"stream_id":"../../other","name":"Bad"},{"stream_id":false},{"stream_id":null}]
        """.utf8)
        let channels = try Playlist.xtream(streams: streams, categories: categories, server: server,
                                           username: "guest+1", password: "p/a?s#s%")
        XCTAssertEqual(channels.map(\.category), ["Sport", "News"])
        let first = try XCTUnwrap(channels.first)
        XCTAssertEqual(first.url.absoluteString, "https://media.example.org:8443/gateway/live/guest%2B1/p%2Fa%3Fs%23s%25/42.m3u8")
        XCTAssertFalse(first.id.contains("guest"))
        XCTAssertEqual(first.guideID, "local.1")
        XCTAssertThrowsError(try Playlist.xtream(streams: streams, categories: nil, server: server,
                                                  username: "..", password: "sensitive")) { error in
            XCTAssertFalse(error.localizedDescription.contains("sensitive"))
        }
    }

    func testXMLTVTimeZonesBoundariesAliasesAndDuplicateSlots() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE tv SYSTEM "xmltv.dtd">
        <tv>
          <channel id="Local.1"><display-name>Coast</display-name></channel>
          <programme channel="Local.1" start="202601010030" stop="202601010100"><title>Next</title></programme>
          <programme channel="Local.1" start="20260101010000 +0100" stop="20260101013000 +0100">
            <title>Sea &amp; Sky</title><desc><![CDATA[On <location>]]></desc>
          </programme>
          <programme channel="Local.1" start="20260101000000 +0000" stop="20260101003000 +0000"><title>Duplicate</title></programme>
          <programme channel="Local.1" start="bad" stop="bad"><title>Invalid</title></programme>
        </tv>
        """
        let guide = try Guide.parse(Data(xml.utf8))
        let channel = Channel(id: "1", name: "Provider", category: "Sport", url: base, guideID: "local.1")
        let alias = Channel(id: "2", name: "Coast", category: "Sport", url: base)
        let midnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-01T00:00:00Z"))
        let now = guide.schedule(for: channel, at: midnight)
        XCTAssertEqual(now.map(\.title), ["Sea & Sky", "Next"])
        XCTAssertEqual(now.first?.summary, "On <location>")
        XCTAssertEqual(guide.schedule(for: alias, at: midnight.addingTimeInterval(1800)).map(\.title), ["Next"])
        XCTAssertTrue(guide.schedule(for: channel, at: midnight.addingTimeInterval(3600)).isEmpty)
    }

    func testXMLTVRejectsInvalidInputAndEntityDeclarations() {
        for text in ["<tv>", "<html/>", "<tv></tv>", """
                     <!DOCTYPE tv [<!ENTITY bad SYSTEM "https://tv.example.org/forbidden">]>
                     <tv><programme channel="x" start="202601010000" stop="202601010030"><title>&bad;</title></programme></tv>
                     """] {
            XCTAssertThrowsError(try Guide.parse(Data(text.utf8)))
        }
    }
}
