// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import Foundation

struct LyricLine {
    let time: TimeInterval
    let text: String
}

/// Time-synced lyrics from LRCLIB (lrclib.net, free community database, no key needed).
/// Only the song title, artist and duration are sent. Many songs — especially Thai or
/// less popular ones — have no synced lyrics; then nothing is shown.
final class LyricsService {
    /// App Store builds (`-D APPSTORE`) leave lyrics out until a licensed provider is used.
    #if APPSTORE
    static let isAvailable = false
    #else
    static let isAvailable = true
    #endif

    var onUpdate: (() -> Void)?
    var onLog: ((String) -> Void)?
    private var cache: [String: [LyricLine]] = [:]
    private var pending: Set<String> = []

    /// Cached lines for the song, starting a lookup the first time it is asked for.
    func lines(title: String, artist: String, duration: TimeInterval) -> [LyricLine]? {
        let key = "\(title.lowercased())|\(artist.lowercased())"
        if let cached = cache[key] { return cached.isEmpty ? nil : cached }
        if !pending.contains(key) {
            pending.insert(key)
            fetch(key: key, title: title, artist: artist, duration: duration)
        }
        return nil
    }

    private func fetch(key: String, title: String, artist: String, duration: TimeInterval) {
        var get = URLComponents(string: "https://lrclib.net/api/get")!
        get.queryItems = [URLQueryItem(name: "track_name", value: title),
                          URLQueryItem(name: "artist_name", value: artist)]
        if duration > 0 { get.queryItems?.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }
        request(get.url!) { [weak self] json in
            if let synced = (json as? [String: Any])?["syncedLyrics"] as? String {
                self?.finish(key: key, lines: Self.parse(synced), title: title)
                return
            }
            // No exact match: fall back to a search and take the first synced result.
            var search = URLComponents(string: "https://lrclib.net/api/search")!
            search.queryItems = [URLQueryItem(name: "track_name", value: title),
                                 URLQueryItem(name: "artist_name", value: artist)]
            self?.request(search.url!) { json in
                let first = (json as? [[String: Any]])?.lazy.compactMap { $0["syncedLyrics"] as? String }.first
                self?.finish(key: key, lines: first.map(Self.parse) ?? [], title: title)
            }
        }
    }

    private func request(_ url: URL, completion: @escaping (Any?) -> Void) {
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("ScreenZT/1.0 (https://github.com/nithisak/ScreenZT)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            completion(data.flatMap { try? JSONSerialization.jsonObject(with: $0) })
        }.resume()
    }

    private func finish(key: String, lines: [LyricLine], title: String) {
        DispatchQueue.main.async {
            self.cache[key] = lines
            self.pending.remove(key)
            self.onLog?(lines.isEmpty ? "No synced lyrics for \"\(title)\"" : "Lyrics found for \"\(title)\" (\(lines.count) lines)")
            self.onUpdate?()
        }
    }

    /// Parses LRC: "[mm:ss.xx] text", possibly several time tags per line.
    static func parse(_ lrc: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for raw in lrc.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw)
            var times: [TimeInterval] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close].split(separator: ":")
                if tag.count == 2, let m = Double(tag[0]), let s = Double(tag[1]) { times.append(m * 60 + s) }
                rest = rest[rest.index(after: close)...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for t in times { out.append(LyricLine(time: t, text: text)) }
        }
        return out.sorted { $0.time < $1.time }
    }
}
