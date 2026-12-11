import Foundation
import os

typealias State = SGLyricsAttributes.ContentState
var encodes = 0
struct CountingEncoder {
    func encode(_ state: State) throws -> Data {
        encodes += 1
        return try JSONEncoder().encode(state)
    }
}
let log = Logger(), maxStateBytes = 3800
// PRODUCTION STATE AND BUDGET

func check(_ condition: Bool, _ description: String) {
    guard condition else {
        fputs("FAIL activity state: \(description)\n", stderr)
        exit(1)
    }
}

func makeState(explicit: Bool, line: String = "lyrics", cover: Data? = nil) -> State {
    encodes = 0
    guard let state = budgetedState(
        view: 0, paused: false, line: line, nextLine: "",
        titles: ["next"], artists: [""], uris: ["spotify:track:next"],
        tab: 0, title: "Same title", artist: "", shuffle: false, repeatMode: 0,
        timerEnd: nil, timerEndOfTrack: false, timerEndOfAlbum: false,
        tint: nil, trackStart: nil, trackEnd: nil, pausedAt: nil, translation: nil,
        cover: cover, textSize: 1, alignment: 1, noLyrics: false, withoutLyrics: 0,
        colors: 0, accent: nil, progressBar: true, explicitBadge: explicit,
        staleAfter: 60, showing: nil
    ) else {
        fputs("FAIL activity state: could not fit payload\n", stderr)
        exit(1)
    }
    return state
}

let encoder = JSONEncoder()
let legacy = Data("""
{"view":0,"paused":false,"line":"","nextLine":"","tracks":[],"tab":0,"title":"Old title",
 "artist":"","shuffle":false,"repeatMode":0,"timerEndOfTrack":false,"progressBar":true}
""".utf8)
let decodedLegacy = try JSONDecoder().decode(State.self, from: legacy)
check(decodedLegacy.title == "Old title" && decodedLegacy.explicitBadge == nil, "legacy decoding without explicitBadge")

let clean = makeState(explicit: false)
check(encodes == 1, "small state encodes once")
let cleanData = try encoder.encode(clean)
let cleanJSON = try JSONSerialization.jsonObject(with: cleanData) as? [String: Any]
check(clean.explicitBadge == nil && cleanJSON?["explicitBadge"] == nil, "off badge omitted from JSON")

let explicit = makeState(explicit: true)
let explicitData = try encoder.encode(explicit)
let explicitJSON = try JSONSerialization.jsonObject(with: explicitData) as? [String: Any]
check(explicitJSON?["explicitBadge"] as? Bool == true, "explicit badge encoded as true")
let decodedExplicit = try JSONDecoder().decode(State.self, from: explicitData)
check(decodedExplicit == explicit && decodedExplicit != clean, "same-title states differ by badge")

let withoutCover = makeState(explicit: true, cover: Data(repeating: 0, count: 4000))
check(encodes == 2 && withoutCover.cover == nil && withoutCover == explicit, "oversized cover removed first")
let trimmed = makeState(explicit: true, line: String(repeating: "🎵\"\\", count: 1000))
let trimmedData = try encoder.encode(trimmed)
check(encodes > 1 && trimmedData.count <= maxStateBytes && trimmed.explicitBadge == true
      && !trimmed.line.isEmpty && trimmed.tracks.first?.uri == "spotify:track:next",
      "escaped UTF-8 fits within budget while retaining the badge and queue URI")
print("PASS activity state legacy decoding, badge encoding and equality, cover removal and escaped UTF-8 budget")
