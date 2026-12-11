import Foundation

/// Converts a trip's JSONL into CSV (all channels) and GPX (GPS track).
/// Files go to a temp folder named after the trip start, ready to share.
nonisolated enum TripExport {
    enum Format: String, CaseIterable, Identifiable {
        case jsonl, csv, gpx
        var id: String { rawValue }
        var fileExtension: String { rawValue }
    }

    /// CSV columns, in order. `raw` (ECU RAM hex) is left out: it stays in JSONL.
    private static let columns = [
        "t", "rpm", "spd", "ect", "iat", "map", "tps", "load", "bat", "o2", "inj", "ign",
        "igl", "stft", "ltft", "knk", "iacv", "idlt", "baro", "altf", "eld", "fsys",
        "vtec", "vtps", "cl", "mil", "brk", "acsw", "acc", "fan", "mis", "dtc", "age",
        "lat", "lon", "alt", "gspd", "crs", "hacc", "vacc", "gage",
    ]

    static func baseName(start: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        return "Dash92 \(f.string(from: start))"
    }

    /// Writes the export and returns its URL. JSONL is a copy of the log.
    static func export(_ format: Format, source: URL, start: Date) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent(baseName(start: start)).appendingPathExtension(format.fileExtension)
        try? FileManager.default.removeItem(at: out)

        switch format {
        case .jsonl:
            try FileManager.default.copyItem(at: source, to: out)
        case .csv:
            try csv(from: rows(source)).write(to: out, atomically: true, encoding: .utf8)
        case .gpx:
            try gpx(from: rows(source), name: baseName(start: start)).write(to: out, atomically: true, encoding: .utf8)
        }
        return out
    }

    private static func rows(_ source: URL) throws -> [[String: Any]] {
        let text = try String(contentsOf: source, encoding: .utf8)
        return text.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    static func csv(from rows: [[String: Any]]) -> String {
        var out = (["time"] + columns).joined(separator: ",") + "\n"
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for row in rows {
            let time = (row["t"] as? Double).map { iso.string(from: Date(timeIntervalSince1970: $0)) } ?? ""
            let cells = columns.map { cell(row[$0]) }
            out += ([time] + cells).joined(separator: ",") + "\n"
        }
        return out
    }

    private static func cell(_ value: Any?) -> String {
        switch value {
        case nil, is NSNull: ""
        // JSONSerialization gives NSNumber for both; check for a real Bool first.
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): n.boolValue ? "1" : "0"
        case let n as NSNumber: "\(n)"
        case let a as [Any]: a.map { "\($0)" }.joined(separator: ";")
        case let s as String: s.contains(",") ? "\"\(s)\"" : s
        default: "\(value!)"
        }
    }

    static func gpx(from rows: [[String: Any]], name: String) -> String {
        let iso = ISO8601DateFormatter()
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Dash92" xmlns="http://www.topografix.com/GPX/1/1">
          <trk><name>\(name)</name><trkseg>

        """
        for row in rows {
            guard let lat = row["lat"] as? Double, let lon = row["lon"] as? Double,
                  let t = row["t"] as? Double else { continue }
            out += "    <trkpt lat=\"\(lat)\" lon=\"\(lon)\">"
            if let alt = row["alt"] as? Double { out += "<ele>\(alt)</ele>" }
            out += "<time>\(iso.string(from: Date(timeIntervalSince1970: t)))</time></trkpt>\n"
        }
        out += "  </trkseg></trk>\n</gpx>\n"
        return out
    }
}
