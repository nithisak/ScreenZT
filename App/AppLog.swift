// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import Foundation

/// Persistent diagnostic log: one file per day in Documents/Logs (visible in the Files app),
/// plus the most recent lines in memory for the in-app viewer. Never log Wi-Fi passwords,
/// raw QR codes, serial numbers or HUIDs.
final class AppLog {
    static let shared = AppLog()

    private let queue = DispatchQueue(label: "ridescreen.log")
    private let lineTime: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()
    private let fileDay: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    private var handle: FileHandle?
    private var handleDay = ""

    let directory: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() { pruneOldFiles() }

    /// Appends `[time] [category] message` to today's file; returns the formatted line.
    @discardableResult
    func write(_ category: String, _ message: String) -> String {
        let now = Date()
        let line = "[\(lineTime.string(from: now))] [\(category)] \(message)"
        queue.async { [weak self] in self?.append(line, day: now) }
        return line
    }

    var files: [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "log" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func clear() {
        queue.sync {
            try? handle?.close(); handle = nil; handleDay = ""
            for url in files { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func append(_ line: String, day: Date) {
        let name = fileDay.string(from: day)
        if name != handleDay {
            try? handle?.close()
            let url = directory.appendingPathComponent("screenzt-\(name).log")
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            handle = try? FileHandle(forWritingTo: url)
            _ = try? handle?.seekToEnd()
            handleDay = name
        }
        if let data = (line + "\n").data(using: .utf8) { try? handle?.write(contentsOf: data) }
    }

    /// Keep two weeks of logs.
    private func pruneOldFiles() {
        let cutoff = Date().addingTimeInterval(-14 * 86_400)
        for url in files {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, date < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }
}
