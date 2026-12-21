import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import QuickLookThumbnailing
import Darwin

// ---------------------------------------------------------------------------
// Paths and helpers
// ---------------------------------------------------------------------------

private let base: URL = {
    if let env = ProcessInfo.processInfo.environment["FOOTAGE_UPLOADER_BASE"], !env.isEmpty {
        return URL(fileURLWithPath: env)
    }
    if let info = Bundle.main.object(forInfoDictionaryKey: "FootageUploaderBase") as? String, !info.isEmpty {
        return URL(fileURLWithPath: info)
    }
    return URL(fileURLWithPath:
        "/Users/rejuvenation/Data C (General)/Projects/Personal/FootageUploader")
}()

private func loadRemotes() -> [String] {
    guard let text = try? String(contentsOfFile: rcloneConfigPath, encoding: .utf8) else {
        return ["gdrive"]
    }
    var out: [String] = []
    for raw in text.components(separatedBy: .newlines) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("[") && line.hasSuffix("]") && line.count > 2 {
            out.append(String(line.dropFirst().dropLast()))
        }
    }
    return out.isEmpty ? ["gdrive"] : out
}

private func openRcloneInTerminal(_ args: String) {
    let cmd = "cd '\(base.path)' && ./bin/rclone \(args) --config ./rclone.conf"
    let esc = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let script = "tell application \"Terminal\" to do script \"\(esc)\"\ntell application \"Terminal\" to activate"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", script]
    try? p.run()
}

final class DroppedFolders: ObservableObject {
    @Published var pending: [String] = []
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let dropped = DroppedFolders()
    var isRunning: (() -> Bool)?

    func application(_ application: NSApplication, open urls: [URL]) {
        let folders = urls.filter { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        }.map(\.path)
        guard !folders.isEmpty else { return }
        DispatchQueue.main.async {
            self.dropped.pending.append(contentsOf: folders)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard isRunning?() == true else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Upload or verification is still running"
        alert.informativeText = "Closing now will interrupt the current upload or Google Drive verification. Keep the app open until you see 'safe to close'."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

private func hasLegacyBatchFolders(_ sources: [String]) -> Bool {
    let fm = FileManager.default
    for src in sources {
        guard let items = try? fm.contentsOfDirectory(atPath: src) else { continue }
        if items.contains(where: { $0.range(of: #"^Batch\s+\d+"#, options: [.regularExpression, .caseInsensitive]) != nil }) {
            return true
        }
    }
    return false
}
private let guiStateURL = base.appendingPathComponent("gui_state.json")
private let configURL = base.appendingPathComponent("config.json")
private let wizardStateURL = base.appendingPathComponent("wizard_state.json")
private let stateURL = base.appendingPathComponent("state.json")
private let rclonePath = base.appendingPathComponent("bin/rclone").path
private let rcloneConfigPath = base.appendingPathComponent("rclone.conf").path

private let pythonPath: String = {
    let candidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"
}()

private func readJSON(_ url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    return obj
}

private func writeJSON(_ obj: [String: Any], to url: URL) {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
    else { return }
    try? data.write(to: url)
}

func shortPath(_ path: String) -> String {
    let name = URL(fileURLWithPath: path).lastPathComponent
    return name.isEmpty ? path : name
}

struct SavedGUI {
    var sources: [String] = []
    var destination: String = ""
    var batchGB: Double = 9.0
    var keepStructure: Bool = false
    var restoreAfterUpload: Bool = true
    var extendedMode: Bool = false
    var sourceDestinations: [String: String] = [:]
    var transfers: Int = 2
    var bwlimit: String = ""
    var verifyChecksums: Bool = false
    var reportEnabled: Bool = true
    var autoSubfolder: Bool = false
    var detectDuplicates: Bool = true
    var notifications: Bool = true
    var scheduleEnabled: Bool = false
    var scheduleAt: String = "01:00"
    var batchWorkers: Int = 1
    var maxFiles: Int = 0
    var publicViewer: Bool = true
    var finishAction: String = "none"
    var disabledSources: [String] = []
    var noMove: Bool = true
    var skipJunk: Bool = true
    var webJpeg: Bool = false
    var remote: String = "gdrive"
    var batchMode: String = "size"
    var batchCount: Int = 4
    var pinnedDestinations: [String] = []
    var recentDestinations: [String] = []
}

func loadGUISettings() -> SavedGUI {
    var s = SavedGUI()
    var hasKeepStructure = false
    if let gui = readJSON(guiStateURL) {
        if let arr = gui["sources"] as? [String] {
            s.sources = arr
        } else if let one = gui["source"] as? String, !one.isEmpty {
            s.sources = [one]
        }
        s.destination = gui["destination"] as? String ?? ""
        s.batchGB = (gui["batchGB"] as? NSNumber)?.doubleValue ?? 9.0
        if let ks = gui["keepStructure"] as? Bool {
            s.keepStructure = ks
            hasKeepStructure = true
        }
        s.restoreAfterUpload = gui["restoreAfterUpload"] as? Bool ?? true
        s.extendedMode = gui["extendedMode"] as? Bool ?? false
        s.sourceDestinations = gui["sourceDestinations"] as? [String: String] ?? [:]
        s.transfers = (gui["transfers"] as? NSNumber)?.intValue ?? 2
        s.bwlimit = gui["bwlimit"] as? String ?? ""
        s.verifyChecksums = gui["verifyChecksums"] as? Bool ?? false
        s.reportEnabled = gui["reportEnabled"] as? Bool ?? true
        s.autoSubfolder = gui["autoSubfolder"] as? Bool ?? false
        s.detectDuplicates = gui["detectDuplicates"] as? Bool ?? true
        s.notifications = gui["notifications"] as? Bool ?? true
        s.scheduleEnabled = gui["scheduleEnabled"] as? Bool ?? false
        s.scheduleAt = gui["scheduleAt"] as? String ?? "01:00"
        s.batchWorkers = (gui["batchWorkers"] as? NSNumber)?.intValue ?? 1
        s.maxFiles = (gui["maxFiles"] as? NSNumber)?.intValue ?? 0
        s.publicViewer = gui["publicViewer"] as? Bool ?? true
        s.finishAction = gui["finishAction"] as? String ?? "none"
        s.disabledSources = gui["disabledSources"] as? [String] ?? []
        s.noMove = gui["noMove"] as? Bool ?? true
        s.skipJunk = gui["skipJunk"] as? Bool ?? true
        s.webJpeg = gui["webJpeg"] as? Bool ?? false
        s.remote = gui["remote"] as? String ?? "gdrive"
        s.batchMode = gui["batchMode"] as? String ?? "size"
        s.batchCount = max(2, min(20, (gui["batchCount"] as? NSNumber)?.intValue ?? 4))
        s.pinnedDestinations = gui["pinnedDestinations"] as? [String] ?? []
        s.recentDestinations = gui["recentDestinations"] as? [String] ?? []
    }
    if s.sources.isEmpty, let wizard = readJSON(wizardStateURL),
       let last = wizard["last"] as? [String: Any],
       let src = last["source"] as? String, !src.isEmpty {
        s.sources = [src]
    }
    if s.destination.isEmpty, let wizard = readJSON(wizardStateURL),
       let last = wizard["last"] as? [String: Any] {
        let rp = last["remote_path"] as? String ?? ""
        if !rp.isEmpty { s.destination = "gdrive:" + rp }
    }
    if s.destination.isEmpty, let cfg = readJSON(configURL) {
        let remote = cfg["remote"] as? String ?? "gdrive"
        let rp = cfg["remote_path"] as? String ?? ""
        if !rp.isEmpty { s.destination = "\(remote):\(rp)" }
    }
    if !hasKeepStructure, let cfg = readJSON(configURL) {
        s.keepStructure = cfg["keep_structure"] as? Bool ?? false
    }
    if s.sources.isEmpty, let cfg = readJSON(configURL),
       let src = cfg["source_root"] as? String, !src.isEmpty {
        s.sources = [src]
    }
    return s
}

func saveGUISettings(_ s: SavedGUI) {
    writeJSON([
        "sources": s.sources,
        "destination": s.destination,
        "batchGB": s.batchGB,
        "keepStructure": s.keepStructure,
        "restoreAfterUpload": s.restoreAfterUpload,
        "extendedMode": s.extendedMode,
        "sourceDestinations": s.sourceDestinations,
        "transfers": s.transfers,
        "bwlimit": s.bwlimit,
        "verifyChecksums": s.verifyChecksums,
        "reportEnabled": s.reportEnabled,
        "autoSubfolder": s.autoSubfolder,
        "detectDuplicates": s.detectDuplicates,
        "notifications": s.notifications,
        "scheduleEnabled": s.scheduleEnabled,
        "scheduleAt": s.scheduleAt,
        "batchWorkers": s.batchWorkers,
        "maxFiles": s.maxFiles,
        "publicViewer": s.publicViewer,
        "finishAction": s.finishAction,
        "disabledSources": s.disabledSources,
        "noMove": s.noMove,
        "skipJunk": s.skipJunk,
        "webJpeg": s.webJpeg,
        "remote": s.remote,
        "batchMode": s.batchMode,
        "batchCount": s.batchCount,
        "pinnedDestinations": s.pinnedDestinations,
        "recentDestinations": s.recentDestinations
    ], to: guiStateURL)
}

func allBatchesVerified() -> Bool {
    guard let obj = readJSON(stateURL),
          let batches = obj["batches"] as? [String: [String: Any]],
          !batches.isEmpty
    else { return false }
    return batches.values.allSatisfy { ($0["status"] as? String) == "verified" }
}

struct RunRecord: Identifiable {
    let id = UUID()
    let when: String
    let source: String
    let remote: String
    let remotePath: String
    let files: Int
    let bytes: Double
    let verified: Bool
    let destURL: String
}

struct LedgerInfo {
    let source: String
    let verified: Int
    let total: Int
}

enum HistoryDeleteTarget: Identifiable {
    case run(RunRecord)
    case unfinished(String)

    var id: String {
        switch self {
        case .run(let r): return "run-\(r.when)-\(r.source)"
        case .unfinished(let s): return "unfinished-\(s)"
        }
    }
}

func loadHistory() -> [RunRecord] {
    guard let w = readJSON(wizardStateURL),
          let arr = w["history"] as? [[String: Any]]
    else { return [] }
    return arr.reversed().compactMap { d in
        guard let when = d["when"] as? String else { return nil }
        return RunRecord(when: when,
                         source: d["source"] as? String ?? "",
                         remote: d["remote"] as? String ?? "gdrive",
                         remotePath: d["remote_path"] as? String ?? "",
                         files: (d["clips"] as? NSNumber)?.intValue ?? 0,
                         bytes: (d["bytes"] as? NSNumber)?.doubleValue ?? 0,
                         verified: d["verified"] as? Bool ?? false,
                         destURL: d["dest_url"] as? String ?? "")
    }
}

func loadLedger() -> LedgerInfo? {
    guard let s = readJSON(stateURL),
          let src = s["source_root"] as? String,
          let batches = s["batches"] as? [String: [String: Any]],
          !batches.isEmpty
    else { return nil }
    let verified = batches.values.filter { ($0["status"] as? String) == "verified" }.count
    return LedgerInfo(source: src, verified: verified, total: batches.count)
}

// ---------------------------------------------------------------------------
// Drive folder browser
// ---------------------------------------------------------------------------

struct DriveSearchResult: Identifiable {
    let id: String
    let name: String
    let path: String
    let shared: Bool
}

final class DriveBrowser: ObservableObject {
    @Published var path: String = ""
    @Published var entries: [String] = []
    @Published var loading: Bool = false
    @Published var error: String = ""
    @Published var remote: String
    @Published var searchResults: [DriveSearchResult] = []
    @Published var searching: Bool = false

    private var cache: [String: [String]] = [:]

    init(remote: String) {
        self.remote = remote
    }

    func switchRemote(_ newRemote: String) {
        guard newRemote != remote else { return }
        remote = newRemote
        searchResults = []
        load("")
    }

    func openAtDestination(_ dest: String) {
        let trimmed = dest.trimmingCharacters(in: .newlines)
        var target = trimmed
        if trimmed.contains(":") {
            let parts = trimmed.split(separator: ":", maxSplits: 1)
            let r = String(parts[0])
            if !r.isEmpty && !r.hasPrefix("http") { remote = r }
            target = parts.count > 1 ? String(parts[1]) : ""
        }
        if target.hasPrefix("id:") || target.hasPrefix("//") { target = "" }
        load(target)
    }

    func load(_ newPath: String, force: Bool = false) {
        let cleaned = newPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        path = cleaned
        error = ""
        let key = "\(remote):\(cleaned)"
        if !force, let cached = cache[key] {
            entries = cached
            loading = false
            return
        }
        loading = true
        entries = []
        let spec = "\(remote):\(cleaned)"
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: rclonePath)
            p.arguments = ["lsjson", spec, "--config", rcloneConfigPath,
                           "--dirs-only", "--no-mimetype", "--no-modtime"]
            let out = Pipe(); let err = Pipe()
            p.standardOutput = out; p.standardError = err
            do { try p.run() } catch {
                DispatchQueue.main.async { self.loading = false; self.error = error.localizedDescription }
                return
            }
            var errData = Data()
            let errGroup = DispatchGroup()
            errGroup.enter()
            DispatchQueue.global().async {
                errData = err.fileHandleForReading.readDataToEndOfFile()
                errGroup.leave()
            }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            errGroup.wait()
            p.waitUntilExit()
            let errText = String(data: errData, encoding: .utf8) ?? ""
            if p.terminationStatus != 0 {
                DispatchQueue.main.async {
                    self.loading = false
                    self.error = errText.isEmpty ? "Could not list Drive folders" : String(errText.prefix(220))
                }
                return
            }
            var names: [String] = []
            if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                names = arr.compactMap { ($0["IsDir"] as? Bool) == true ? ($0["Name"] as? String) : nil }.sorted()
            }
            DispatchQueue.main.async {
                self.cache[key] = names
                self.entries = names
                self.loading = false
            }
        }
    }

    func searchAll(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { searchResults = []; return }
        searching = true
        error = ""
        searchResults = []
        let curRemote = remote
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: pythonPath)
            p.arguments = [base.appendingPathComponent("uploader.py").path,
                           "--remote", curRemote, "--search-folders", q]
            p.currentDirectoryURL = base
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do { try p.run() } catch {
                DispatchQueue.main.async { self.searching = false; self.error = error.localizedDescription }
                return
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            DispatchQueue.main.async {
                self.searching = false
                if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                    self.searchResults = arr.compactMap { d in
                        guard let id = d["id"] as? String, let name = d["name"] as? String else { return nil }
                        return DriveSearchResult(id: id, name: name,
                                                 path: d["path"] as? String ?? "",
                                                 shared: d["shared"] as? Bool ?? false)
                    }
                } else if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let err = obj["error"] as? String {
                    self.error = err
                }
            }
        }
    }

    func open(_ name: String) {
        load(path.isEmpty ? name : path + "/" + name)
    }

    func up() {
        var parts = path.split(separator: "/").map(String.init)
        if !parts.isEmpty { parts.removeLast() }
        load(parts.joined(separator: "/"))
    }

    func createFolder(_ name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !clean.isEmpty else { return }
        let target = path.isEmpty ? clean : path + "/" + clean
        let parentKey = "\(remote):\(path)"
        loading = true
        error = ""
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: rclonePath)
            p.arguments = ["mkdir", "\(self.remote):\(target)", "--config", rcloneConfigPath]
            let err = Pipe()
            p.standardError = err
            do { try p.run() } catch {
                DispatchQueue.main.async {
                    self.loading = false
                    self.error = error.localizedDescription
                }
                return
            }
            let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(),
                                 encoding: .utf8) ?? ""
            p.waitUntilExit()
            DispatchQueue.main.async {
                self.loading = false
                if p.terminationStatus != 0 {
                    self.error = errText.isEmpty
                        ? "Could not create folder"
                        : String(errText.prefix(220))
                } else {
                    self.cache.removeValue(forKey: parentKey)
                    self.load(target, force: true)
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Queue runner: prepare + upload each source folder, one after another
// ---------------------------------------------------------------------------

enum RunMode { case prepare, upload, restore }

struct BatchRow: Identifiable {
    let id: Int
    let idx: Int
    let name: String
    let dir: String
    let count: Int
    let bytes: Int64
    let status: String
    let done: Int64
    let present: Int
    let msg: String
    let files: [UploadFileRow]

    var progress: Double {
        if status == "verified" || status == "verifying" { return 1 }
        guard bytes > 0 else { return 0 }
        return min(1, max(0, Double(done) / Double(bytes)))
    }
}

struct UploadFileRow: Identifiable {
    let id: String
    let name: String
    let bytes: Int64
    let status: String
    let pct: Int
    let done: Int64
}

func shortBytes(_ n: Int64) -> String {
    let d = Double(n)
    if d < 1000 { return "\(n) B" }
    var v = d
    for unit in ["KB", "MB", "GB", "TB"] {
        v /= 1000
        if v < 1000 || unit == "TB" {
            return String(format: "%.2f %@", v, unit)
        }
    }
    return String(format: "%.2f TB", v)
}

struct SpeedSparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { geo in
            let top = max(values.max() ?? 1, 1)
            Path { path in
                guard values.count > 1 else { return }
                for (i, value) in values.enumerated() {
                    let x = geo.size.width * CGFloat(i) / CGFloat(values.count - 1)
                    let y = geo.size.height * (1 - CGFloat(value / top))
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
    }
}

struct SourceProgress: Identifiable {
    let id: String
    var name: String
    var state: String
    var fraction: Double
}

func safeFolderName(_ path: String) -> String {
    let name = URL(fileURLWithPath: path).lastPathComponent
    return name.replacingOccurrences(of: "/", with: "-")
}

func nextScheduleDate(_ hhmm: String) -> Date? {
    let parts = hhmm.split(separator: ":")
    guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
          (0...23).contains(hour), (0...59).contains(minute) else { return nil }
    let cal = Calendar.current
    var comps = cal.dateComponents([.year, .month, .day], from: Date())
    comps.hour = hour
    comps.minute = minute
    comps.second = 0
    guard let today = cal.date(from: comps) else { return nil }
    if today.timeIntervalSinceNow > -60 { return today }
    return cal.date(byAdding: .day, value: 1, to: today)
}

func findDuplicateNames(sources: [String], keepStructure: Bool) -> String? {
    var seen: [String: String] = [:]
    let skip = Set([".DS_Store", "_manifest.csv", "_README_upload.md", "_undo_batches.sh"])
    for src in sources {
        let root = URL(fileURLWithPath: src)
        guard let e = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]) else { continue }
        for case let url as URL in e {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { continue }
            let name = url.lastPathComponent
            if name.hasPrefix("._") || skip.contains(name) { continue }
            let key: String
            if keepStructure {
                key = url.path.replacingOccurrences(of: src.hasSuffix("/") ? src : src + "/", with: "")
            } else {
                key = name
            }
            if let other = seen[key], other != src {
                return "\(key) is in both \(shortPath(other)) and \(shortPath(src))"
            }
            seen[key] = src
        }
    }
    return nil
}

final class Runner: ObservableObject {
    @Published var log: String = ""
    @Published var status: String = "Ready"
    @Published var running: Bool = false
    @Published var progress: Double = 0
    @Published var sourceProgress: [SourceProgress] = []
    @Published var batchRows: [BatchRow] = []
    @Published var scheduledFor: Date?
    @Published var paused = false
    @Published var speedHistory: [Double] = []
    @Published var planText: String = ""
    @Published var planning = false
    @Published var destURL: String = ""
    @Published var doneFiles: Int = 0
    @Published var totalFiles: Int = 0
    @Published var filesPerSec: Double = 0
    @Published var totalBytes: Int64 = 0
    @Published var watching = false
    @Published var dedupeOutput: String = ""
    @Published var deduping = false
    @Published var lastSourceName: String = ""
    @Published var phase: String = ""
    @Published var activeSource: String = ""

    private var statusTimer: Timer?
    private let statusURL = base.appendingPathComponent("gui_status.json")

    private var process: Process?
    private var pipe: Pipe?
    private var mode: RunMode = .prepare
    private var activity: NSObjectProtocol?
    private var lineBuffer: String = ""
    private var queue: [String] = []
    private var queueIndex = 0
    private var destination = ""
    private var destinations: [String: String] = [:]
    private var batchGB = 9.0
    private var keepStructure = false
    private var restoreAfterUpload = true
    private var manualRestoring = false
    private var restoreWarnings = 0
    private var transfers = 2
    private var bwlimit = ""
    private var verifyChecksums = false
    private var reportEnabled = true
    private var autoSubfolder = false
    private var detectDuplicates = true
    private var notifications = true
    private var scheduleEnabled = false
    private var scheduleAt = "01:00"
    private var batchWorkers = 1
    private var maxFiles = 0
    private var publicViewer = true
    private var finishAction = "none"
    private var noMove = true
    private var skipJunk = true
    private var webJpeg = false
    private var remote = "gdrive"
    private var batchMode = "size"
    private var batchCount = 4
    private var cancelled = false

    deinit {
        endActivity()
        statusTimer?.invalidate()
    }

    func start(sources: [String], destination: String, destinations: [String: String] = [:],
               batchGB: Double, keepStructure: Bool, transfers: Int = 2,
               bwlimit: String = "", verifyChecksums: Bool = false,
               reportEnabled: Bool = true, autoSubfolder: Bool = false,
               detectDuplicates: Bool = true, notifications: Bool = true,
               scheduleEnabled: Bool = false, scheduleAt: String = "01:00",
               restoreAfterUpload: Bool = true, batchWorkers: Int = 1,
               maxFiles: Int = 0, publicViewer: Bool = true,
               finishAction: String = "none", noMove: Bool = true,
               skipJunk: Bool = true, webJpeg: Bool = false, remote: String = "gdrive",
               batchMode: String = "size", batchCount: Int = 4) {
        guard !running else { return }
        let clean = sources.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !clean.isEmpty else { status = "Add at least one source folder"; return }
        queue = clean
        queueIndex = 0
        self.destination = destination
        self.destinations = destinations
        self.batchGB = batchGB
        self.keepStructure = keepStructure
        self.restoreAfterUpload = restoreAfterUpload
        self.manualRestoring = false
        self.restoreWarnings = 0
        self.transfers = transfers
        self.bwlimit = bwlimit
        self.verifyChecksums = verifyChecksums
        self.reportEnabled = reportEnabled
        self.autoSubfolder = autoSubfolder
        self.detectDuplicates = detectDuplicates
        self.notifications = notifications
        self.scheduleEnabled = scheduleEnabled
        self.scheduleAt = scheduleAt
        self.batchWorkers = max(1, min(4, batchWorkers))
        self.maxFiles = max(0, maxFiles)
        self.publicViewer = publicViewer
        self.finishAction = finishAction
        self.noMove = noMove
        self.skipJunk = skipJunk
        self.webJpeg = webJpeg
        self.remote = remote
        self.batchMode = batchMode
        self.batchCount = max(2, min(20, batchCount))
        self.lastSourceName = shortPath(clean.first ?? "")
        self.activeSource = clean.first ?? ""
        self.phase = "starting"
        self.watching = false
        self.destURL = ""
        self.doneFiles = 0
        self.totalFiles = 0
        self.filesPerSec = 0
        self.totalBytes = 0
        running = true
        cancelled = false
        paused = false
        speedHistory = []
        log = ""
        progress = 0
        scheduledFor = nil
        sourceProgress = clean.enumerated().map {
            SourceProgress(id: $0.element, name: shortPath($0.element), state: "Queued", fraction: 0)
        }
        batchRows = []
        try? FileManager.default.removeItem(at: statusURL)
        startStatusPolling()
        beginQueue()
    }

    private func beginQueue() {
        guard !cancelled else { return }
        if detectDuplicates {
            status = "Checking for duplicate filenames…"
            let sources = queue
            let structure = keepStructure
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                let conflict = findDuplicateNames(sources: sources, keepStructure: structure)
                DispatchQueue.main.async {
                    if let conflict {
                        self.finishAll(ok: false, message: "Duplicate filenames: \(conflict)")
                    } else {
                        self.startAfterSchedule()
                    }
                }
            }
        } else {
            startAfterSchedule()
        }
    }

    private func startAfterSchedule() {
        guard !cancelled else { return }
        guard scheduleEnabled, let target = nextScheduleDate(scheduleAt) else {
            prepareCurrent()
            return
        }
        scheduledFor = target
        let fmt = DateFormatter()
        fmt.dateFormat = "EEE HH:mm"
        status = "Scheduled for \(fmt.string(from: target))"
        let delay = max(0, target.timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.cancelled else { return }
            self.scheduledFor = nil
            self.prepareCurrent()
        }
    }

    func stop() {
        guard running else { return }
        cancelled = true
        paused = false
        scheduledFor = nil
        if let p = process, p.isRunning {
            status = "Stopping…"
            p.terminate()
        } else {
            finishAll(ok: false, message: "Stopped")
        }
    }

    func pause() {
        guard running, let p = process, p.isRunning else {
            status = "Nothing is uploading"; return
        }
        paused = true
        status = "Pausing after the current batch…"
        kill(p.processIdentifier, SIGUSR1)
    }

    func resume() {
        guard running, let p = process, p.isRunning else { return }
        paused = false
        status = "Resuming…"
        kill(p.processIdentifier, SIGUSR2)
    }

    func verifyDrive() {
        guard !running else { status = "Stop the queue before re-checking Drive"; return }
        status = "Re-checking Drive…"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: pythonPath)
        p.arguments = [base.appendingPathComponent("uploader.py").path, "--verify"]
        p.currentDirectoryURL = base
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { self?.append(text) }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                self?.status = proc.terminationStatus == 0
                    ? "Drive re-check complete" : "Drive re-check needs attention"
                self?.notify(proc.terminationStatus == 0 ? "Drive check complete" : "Drive check needs attention",
                             "See the log for details")
            }
        }
        do { try p.run() } catch { status = error.localizedDescription }
    }

    func requestPlan(sources: [String], destination: String, batchGB: Double,
                     maxFiles: Int, keepStructure: Bool,
                     batchMode: String = "size", batchCount: Int = 4) {
        guard !running else { status = "Stop the queue before planning"; return }
        let clean = sources.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !clean.isEmpty else { status = "Add at least one source folder"; return }
        guard !destination.trimmingCharacters(in: .whitespaces).isEmpty else {
            status = "Set a Drive destination first"; return
        }
        planning = true
        planText = ""
        status = "Planning…"
        DispatchQueue.global(qos: .userInitiated).async {
            var lines: [String] = []
            var totalFiles = 0
            var totalBytes: Int64 = 0
            var totalBatches = 0
            var failed = false
            for src in clean {
                let outURL = base.appendingPathComponent("plan-preview.json")
                try? FileManager.default.removeItem(at: outURL)
                var args = [base.appendingPathComponent("wizard.py").path,
                            "--source", src,
                            "--remote-path", destination,
                            "--batch-gb", String(format: "%.2f", batchGB),
                            "--dry-run", "--yes",
                            "--plan-json", outURL.path]
                if batchMode == "single" { args += ["--batch-count", "1"] }
                else if batchMode == "count" { args += ["--batch-count", String(max(2, batchCount))] }
                if maxFiles > 0 { args += ["--max-files", String(maxFiles)] }
                if keepStructure { args.append("--keep-structure") }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: pythonPath)
                p.arguments = args
                p.currentDirectoryURL = base
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                do { try p.run() } catch {
                    lines.append("\(shortPath(src)): could not start wizard")
                    failed = true
                    continue
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let text = String(data: data, encoding: .utf8) ?? ""
                if p.terminationStatus != 0 {
                    lines.append("\(shortPath(src)): \(text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(240))")
                    failed = true
                    continue
                }
                guard let obj = readJSON(outURL),
                      let count = obj["batch_count"] as? NSNumber,
                      let files = obj["total_files"] as? NSNumber,
                      let bytes = obj["total_bytes"] as? NSNumber,
                      let free = obj["free_bytes"] as? NSNumber
                else {
                    lines.append("\(shortPath(src)): no plan produced")
                    failed = true
                    continue
                }
                totalFiles += files.intValue
                totalBytes += bytes.int64Value
                totalBatches += count.intValue
                lines.append("\(shortPath(src)): \(count.intValue) batches · \(files.intValue) files · \(shortBytes(bytes.int64Value)) · free \(shortBytes(free.int64Value))")
            }
            let head = "\(clean.count) source(s) · \(totalBatches) batches · \(totalFiles) files · \(shortBytes(totalBytes))"
            DispatchQueue.main.async {
                self.planText = head + "\n\n" + lines.joined(separator: "\n")
                self.planning = false
                self.status = failed ? "Plan finished with warnings" : "Plan ready"
            }
        }
    }

    private func prepareCurrent() {
        guard queueIndex < queue.count, !cancelled else { return }
        let src = queue[queueIndex]
        activeSource = src
        if queueIndex < sourceProgress.count {
            sourceProgress[queueIndex].state = "Preparing"
            sourceProgress[queueIndex].fraction = 0
        }
        status = "Preparing \(queueIndex + 1)/\(queue.count): \(shortPath(src))"
        append("\n── Source \(queueIndex + 1)/\(queue.count): \(src) ──\n")
        let wizard = base.appendingPathComponent("wizard.py").path
        var args = [wizard, "--source", src,
                    "--batch-gb", String(format: "%.2f", batchGB),
                    "--remote", remote, "--preflight",
                    "--no-launch", "--yes"]
        if batchMode == "single" { args += ["--batch-count", "1"] }
        else if batchMode == "count" { args += ["--batch-count", String(max(2, batchCount))] }
        if noMove { args.append("--no-move") }
        if skipJunk { args.append("--skip-junk") }
        if maxFiles > 0 { args += ["--max-files", String(maxFiles)] }
        let own = (destinations[src] ?? "").trimmingCharacters(in: .newlines)
        var dest = own.isEmpty ? destination : own
        if autoSubfolder, !dest.isEmpty {
            dest = dest.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + safeFolderName(src)
        }
        if !dest.isEmpty { args += ["--remote-path", dest] }
        if keepStructure { args.append("--keep-structure") }
        startProcess(args: args, mode: .prepare)
    }

    private func uploadCurrent() {
        guard queueIndex < queue.count, !cancelled else { return }
        let src = queue[queueIndex]
        if queueIndex < sourceProgress.count {
            sourceProgress[queueIndex].state = "Uploading"
        }
        status = "Uploading \(queueIndex + 1)/\(queue.count): \(shortPath(src))"
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .userInitiated],
                reason: "Uploading files to Google Drive")
        }
        var args = [base.appendingPathComponent("uploader.py").path,
                    "--headless", "--start", "--transfers", String(transfers),
                    "--batch-workers", String(max(1, min(4, batchWorkers))),
                    "--remote", remote,
                    "--status", statusURL.path]
        args.append(publicViewer ? "--public-viewer" : "--no-public-viewer")
        if skipJunk { args.append("--skip-junk") }
        if webJpeg { args += ["--web-jpeg", "2048"] }
        let cap = bwlimit.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cap.isEmpty { args += ["--bwlimit", cap] }
        if verifyChecksums { args.append("--checksums") }
        if reportEnabled { args += ["--report", base.appendingPathComponent("reports").path] }
        startProcess(args: args, mode: .upload)
    }

    private func startProcess(args: [String], mode: RunMode) {
        self.mode = mode
        lineBuffer = ""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: pythonPath)
        p.arguments = args
        p.currentDirectoryURL = base
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { self?.append(text) }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.finished(proc.terminationStatus) }
        }
        do {
            try p.run()
            process = p
            self.pipe = pipe
        } catch {
            finishAll(ok: false, message: "Could not start Python: \(error.localizedDescription)")
        }
    }

    private func append(_ text: String) {
        log += text
        if log.count > 240_000 { log = String(log.suffix(180_000)) }
        lineBuffer += text
        while let idx = lineBuffer.firstIndex(of: "\n") {
            let line = String(lineBuffer[..<idx])
            lineBuffer = String(lineBuffer[lineBuffer.index(after: idx)...])
            handle(line: line)
        }
    }

    private func handle(line: String) {
        parseProgress(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.contains("ERROR") || trimmed.contains("✗") {
            let clean = trimmed.replacingOccurrences(of: "\u{1B}", with: "")
            status = String(clean.prefix(140))
        }
    }

    private func parseProgress(_ line: String) {
        guard let re = try? NSRegularExpression(pattern: "([0-9]+\\.[0-9]+)\\s*/\\s*([0-9]+\\.[0-9]+) GB")
        else { return }
        let ns = line as NSString
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges == 3,
              let done = Double(ns.substring(with: m.range(at: 1))),
              let total = Double(ns.substring(with: m.range(at: 2))),
              total > 0
        else { return }
        let fraction = min(1, max(0, done / total))
        progress = (Double(queueIndex) + fraction) / Double(max(1, queue.count))
        if queueIndex < sourceProgress.count {
            sourceProgress[queueIndex].fraction = fraction
        }
    }

    private func finished(_ code: Int32) {
        process = nil
        pipe?.fileHandleForReading.readabilityHandler = nil
        pipe = nil
        if cancelled {
            finishAll(ok: false, message: "Stopped")
            return
        }
        switch mode {
        case .prepare:
            if code == 0 {
                uploadCurrent()
            } else {
                finishAll(ok: false, message: "Prepare failed (exit \(code)) — see the log")
            }
        case .upload:
            if code == 0 {
                if restoreAfterUpload && !noMove && !watching {
                    restoreCurrent()
                } else {
                    completeUpload()
                }
            } else {
                if queueIndex < sourceProgress.count {
                    sourceProgress[queueIndex].state = "Failed"
                }
                finishAll(ok: false, message: "Uploader stopped (exit \(code)) — see the log")
            }
        case .restore:
            if code != 0 {
                restoreWarnings += 1
                append("\n⚠️ Restore warning (exit \(code)) — files may need a manual restore.\n")
            }
            if manualRestoring {
                if queueIndex < sourceProgress.count {
                    sourceProgress[queueIndex].state = code == 0 ? "Restored" : "Restore warning"
                    sourceProgress[queueIndex].fraction = 1
                }
                queueIndex += 1
                if queueIndex < queue.count {
                    restoreCurrent()
                } else {
                    let message = restoreWarnings == 0
                        ? "Folders restored — original layout is back"
                        : "Folders restored with \(restoreWarnings) warning(s) — see the log"
                    finishAll(ok: restoreWarnings == 0, message: message)
                }
            } else {
                completeUpload()
            }
        }
    }

    private func restoreCurrent() {
        guard queueIndex < queue.count else { completeUpload(); return }
        let src = queue[queueIndex]
        if queueIndex < sourceProgress.count {
            sourceProgress[queueIndex].state = "Restoring"
            sourceProgress[queueIndex].fraction = 0.98
        }
        status = "Restoring original folders \(queueIndex + 1)/\(queue.count): \(shortPath(src))"
        append("\n↩ Restoring original folder layout for \(src)\n")
        let script = base.appendingPathComponent("restore.py").path
        startProcess(args: [script, "--source", src,
                            "--state", base.appendingPathComponent("state.json").path],
                     mode: .restore)
    }

    private func completeUpload() {
        if queueIndex < sourceProgress.count {
            sourceProgress[queueIndex].state = "Done"
            sourceProgress[queueIndex].fraction = 1
        }
        queueIndex += 1
        progress = Double(queueIndex) / Double(max(1, queue.count))
        endActivity()
        if queueIndex < queue.count {
            prepareCurrent()
        } else {
            finishAll(ok: true, message: "All done — every file verified on Drive")
        }
    }

    func restoreNow(sources: [String]) {
        guard !running else { status = "Stop the queue before restoring folders"; return }
        let clean = sources.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !clean.isEmpty else { status = "Add at least one source folder"; return }
        queue = clean
        queueIndex = 0
        manualRestoring = true
        restoreWarnings = 0
        running = true
        cancelled = false
        log = ""
        progress = 0
        batchRows = []
        sourceProgress = clean.enumerated().map {
            SourceProgress(id: $0.element, name: shortPath($0.element), state: "Queued", fraction: 0)
        }
        beginManualRestore()
    }

    private func beginManualRestore() {
        guard !cancelled else { return }
        restoreCurrent()
    }

    private func finishAll(ok: Bool, message: String) {
        running = false
        process = nil
        pipe?.fileHandleForReading.readabilityHandler = nil
        pipe = nil
        endActivity()
        stopStatusPolling()
        status = message
        phase = ok ? "done" : (cancelled ? "stopped" : "error")
        activeSource = ""
        scheduledFor = nil
        if ok { progress = 1 }
        if !ok, queueIndex < sourceProgress.count {
            sourceProgress[queueIndex].state = "Failed"
        }
        paused = false
        notify(ok ? "Footage upload finished" : "Footage upload needs attention", message)
        if ok { performFinishAction() }
    }

    private func performFinishAction() {
        switch finishAction {
        case "sleep":
            append("\n💤 Finishing action: sleeping the Mac in 3s…\n")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                p.arguments = ["sleepnow"]
                try? p.run()
            }
        case "eject":
            guard let first = queue.first else { return }
            let parts = URL(fileURLWithPath: first).pathComponents
            guard parts.count > 2, parts[1] == "Volumes" else {
                append("\n⚠️ Eject skipped: source is not on an external volume.\n")
                return
            }
            let volume = "/Volumes/" + parts[2]
            append("\n⏏️ Finishing action: ejecting \(volume)…\n")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
            p.arguments = ["eject", volume]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.terminationHandler = { [weak self] proc in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let text = String(data: data, encoding: .utf8) ?? ""
                DispatchQueue.main.async {
                    self?.append(text)
                    if proc.terminationStatus != 0 {
                        self?.append("\n⚠️ Could not eject \(volume) — close any app using it.\n")
                    }
                }
            }
            try? p.run()
        case "quit":
            append("\n👋 Finishing action: quitting the app in 2s…\n")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                NSApp.terminate(nil)
            }
        default:
            break
        }
    }

    func startWatch(source: String, destination: String, remote: String,
                    keepStructure: Bool, skipJunk: Bool, transfers: Int,
                    publicViewer: Bool, webJpeg: Bool) {
        guard !running else { return }
        let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty else { status = "Add at least one source folder"; return }
        queue = [src]
        queueIndex = 0
        self.destination = destination
        self.remote = remote
        self.keepStructure = keepStructure
        self.skipJunk = skipJunk
        self.transfers = transfers
        self.publicViewer = publicViewer
        self.webJpeg = webJpeg
        self.noMove = true
        self.watching = true
        self.lastSourceName = shortPath(src)
        running = true
        cancelled = false
        paused = false
        log = ""
        progress = 0
        batchRows = []
        sourceProgress = [SourceProgress(id: src, name: shortPath(src), state: "Watching", fraction: 0)]
        try? FileManager.default.removeItem(at: statusURL)
        startStatusPolling()
        // Update config.json first via wizard --dry-run? No, run uploader directly after writing config
        let rp = destination.contains(":") ? String(destination.split(separator: ":", maxSplits: 1)[1]) : destination
        var cfg = readJSON(configURL) ?? [:]
        cfg["source_root"] = src
        cfg["remote"] = remote
        cfg["remote_path"] = rp.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        cfg["keep_structure"] = keepStructure
        cfg["batch_plan"] = ""
        writeJSON(cfg, to: configURL)
        var args = [base.appendingPathComponent("uploader.py").path,
                    "--headless", "--watch", "30",
                    "--transfers", String(transfers),
                    "--remote", remote,
                    "--status", statusURL.path]
        args.append(publicViewer ? "--public-viewer" : "--no-public-viewer")
        if skipJunk { args.append("--skip-junk") }
        if webJpeg { args += ["--web-jpeg", "2048"] }
        status = "Watching \(shortPath(src)) every 30s…"
        startProcess(args: args, mode: .upload)
    }

    func runDedupe(apply: Bool) {
        guard !running && !deduping else { return }
        deduping = true
        dedupeOutput = ""
        status = apply ? "Deduplicating Drive folder…" : "Checking Drive for duplicates…"
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: pythonPath)
            p.arguments = [base.appendingPathComponent("uploader.py").path,
                           apply ? "--dedupe-apply" : "--dedupe"]
            p.currentDirectoryURL = base
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do { try p.run() } catch {
                DispatchQueue.main.async {
                    self.deduping = false
                    self.status = error.localizedDescription
                }
                return
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(data: data, encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                self.deduping = false
                self.dedupeOutput = text.isEmpty ? "No duplicate files found." : text
                self.status = apply ? "Drive dedupe complete" : "Drive dedupe preview ready"
            }
        }
    }

    func refreshStatus() {
        loadStatus()
    }

    private func startStatusPolling() {
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.loadStatus()
        }
        statusTimer?.tolerance = 0.25
        loadStatus()
    }

    private func stopStatusPolling() {
        statusTimer?.invalidate()
        statusTimer = nil
    }

    private func loadStatus() {
        guard let data = try? Data(contentsOf: statusURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["batches"] as? [[String: Any]] else { return }
        if let p = obj["phase"] as? String {
            phase = p
            paused = (p == "paused")
            if let smsg = obj["status_msg"] as? String, !smsg.isEmpty,
               p == "retrying" || p == "error" || p == "waiting" || p == "watching" || p == "verifying" || p == "done" {
                status = smsg
            }
            if p == "verifying", queueIndex < sourceProgress.count {
                sourceProgress[queueIndex].state = "Verifying"
            }
        }
        if let url = obj["dest_url"] as? String, !url.isEmpty {
            destURL = url
        }
        if let overall = obj["overall"] as? [String: Any] {
            if let speed = (overall["speed"] as? NSNumber)?.doubleValue {
                speedHistory.append(speed)
                if speedHistory.count > 120 { speedHistory.removeFirst(speedHistory.count - 120) }
            }
            doneFiles = (overall["done_files"] as? NSNumber)?.intValue ?? doneFiles
            totalFiles = (overall["files"] as? NSNumber)?.intValue ?? totalFiles
            filesPerSec = (overall["files_per_sec"] as? NSNumber)?.doubleValue ?? filesPerSec
            let oBytes = (overall["bytes"] as? NSNumber)?.int64Value ?? totalBytes
            let oDone = (overall["done"] as? NSNumber)?.int64Value ?? 0
            totalBytes = oBytes
            if running && oBytes > 0 {
                let frac = min(1.0, max(0.0, Double(oDone) / Double(oBytes)))
                progress = (Double(queueIndex) + frac) / Double(max(1, queue.count))
                if queueIndex < sourceProgress.count {
                    sourceProgress[queueIndex].fraction = frac
                }
            }
        }
        batchRows = arr.compactMap { d in
            guard let name = d["name"] as? String else { return nil }
            let idx = (d["idx"] as? NSNumber)?.intValue ?? 0
            return BatchRow(
                id: idx,
                idx: idx,
                name: name,
                dir: d["dir"] as? String ?? "",
                count: (d["count"] as? NSNumber)?.intValue ?? 0,
                bytes: (d["bytes"] as? NSNumber)?.int64Value ?? 0,
                status: d["status"] as? String ?? "pending",
                done: (d["done"] as? NSNumber)?.int64Value ?? 0,
                present: (d["present"] as? NSNumber)?.intValue ?? 0,
                msg: d["msg"] as? String ?? "",
                files: (d["files"] as? [[String: Any]] ?? []).map { fd in
                    let n = fd["name"] as? String ?? ""
                    return UploadFileRow(
                        id: n,
                        name: n,
                        bytes: (fd["bytes"] as? NSNumber)?.int64Value ?? 0,
                        status: fd["status"] as? String ?? "pending",
                        pct: (fd["pct"] as? NSNumber)?.intValue ?? 0,
                        done: (fd["done"] as? NSNumber)?.int64Value ?? 0
                    )
                }
            )
        }
    }

    private func notify(_ title: String, _ body: String) {
        guard notifications else { return }
        func esc(_ t: String) -> String {
            t.replacingOccurrences(of: "\\", with: "\\\\")
             .replacingOccurrences(of: "\"", with: "\\\"")
        }
        let script = "display notification \"\(esc(body))\" with title \"\(esc(title))\""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        try? p.run()
    }

    private func endActivity() {
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }
}

// ---------------------------------------------------------------------------
// Drive browser sheet
// ---------------------------------------------------------------------------

struct DriveBrowserView: View {
    @ObservedObject var browser: DriveBrowser
    @Binding var destination: String
    @Environment(\.dismiss) private var dismiss
    @State private var showNewFolder = false
    @State private var newFolder = ""
    @State private var filterText = ""
    @State private var searchMode = false

    private var filteredEntries: [String] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return browser.entries }
        return browser.entries.filter { $0.lowercased().contains(q) }
    }

    private var breadcrumbParts: [(label: String, path: String)] {
        var out: [(String, String)] = [(browser.remote + ":", "")]
        let segs = browser.path.split(separator: "/").map(String.init)
        var acc = ""
        for s in segs {
            acc = acc.isEmpty ? s : acc + "/" + s
            out.append((s, acc))
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Clickable breadcrumb bar
            HStack(spacing: 6) {
                Button { browser.up() } label: { Image(systemName: "chevron.left") }
                    .disabled(browser.path.isEmpty)
                    .help("Go up one folder")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(Array(breadcrumbParts.enumerated()), id: \.offset) { idx, part in
                            if idx > 0 {
                                Text("/").foregroundStyle(.secondary).font(.caption)
                            }
                            Button(part.label) {
                                searchMode = false
                                filterText = ""
                                browser.load(part.path)
                            }
                            .buttonStyle(.plain)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(idx == breadcrumbParts.count - 1 ? .primary : Color.accentColor)
                        }
                    }
                }
                Spacer()
                Button { browser.load(browser.path, force: true) } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh from Drive")
            }

            // Filter / Search all Drive bar
            HStack(spacing: 8) {
                TextField(searchMode ? "Search all Google Drive folders (press Enter)…" : "Filter this folder (Enter opens top match)…",
                          text: $filterText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        if searchMode {
                            browser.searchAll(filterText)
                        } else if let first = filteredEntries.first {
                            filterText = ""
                            browser.open(first)
                        }
                    }
                Button(searchMode ? "Search" : "Search all Drive") {
                    searchMode = true
                    browser.searchAll(filterText)
                }
                .disabled(filterText.trimmingCharacters(in: .whitespaces).isEmpty || browser.searching)
                if searchMode {
                    Button("Browse") {
                        searchMode = false
                        browser.searchResults = []
                    }
                }
            }

            if showNewFolder {
                HStack(spacing: 8) {
                    TextField("New folder or nested path (e.g. Campjur/Day 3)", text: $newFolder)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            let name = newFolder
                            newFolder = ""
                            showNewFolder = false
                            browser.createFolder(name)
                        }
                    Button("Create") {
                        let name = newFolder
                        newFolder = ""
                        showNewFolder = false
                        browser.createFolder(name)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newFolder.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel") {
                        newFolder = ""
                        showNewFolder = false
                    }
                }
            } else {
                Button { showNewFolder = true } label: {
                    Label("New folder (or nested path)…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.plain)
            }

            if searchMode {
                if browser.searching {
                    HStack { ProgressView(); Text("Searching all Drive folders…").foregroundStyle(.secondary) }
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else if !browser.error.isEmpty {
                    Text(browser.error).font(.caption).foregroundStyle(.red)
                        .frame(maxWidth: .infinity, minHeight: 220, alignment: .topLeading)
                } else if browser.searchResults.isEmpty {
                    Text("No matching folders found.").font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    List(browser.searchResults) { res in
                        Button {
                            if res.shared || res.path.isEmpty {
                                destination = "\(browser.remote):id:\(res.id)"
                            } else {
                                destination = "\(browser.remote):\(res.path)"
                            }
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Image(systemName: res.shared ? "person.2.fill" : "folder.fill")
                                        .foregroundStyle(res.shared ? .blue : .orange)
                                    Text(res.name).font(.callout.weight(.medium))
                                }
                                Text(res.shared || res.path.isEmpty ? "Shared folder (ID: \(res.id))" : res.path)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(minHeight: 240)
                }
            } else if browser.loading {
                HStack { ProgressView(); Text("Listing Drive…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else if !browser.error.isEmpty {
                Text(browser.error).font(.caption).foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 240, alignment: .topLeading)
            } else {
                List(filteredEntries, id: \.self) { name in
                    Button {
                        filterText = ""
                        browser.open(name)
                    } label: {
                        Label(name, systemImage: "folder")
                    }
                    .buttonStyle(.plain)
                }
                .frame(minHeight: 240)
            }

            HStack {
                Text("Tip: you can also paste any drive.google.com folder link directly in Step 2.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Use this folder") {
                    destination = "\(browser.remote):\(browser.path)"
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 620, height: 480)
    }
}

// ---------------------------------------------------------------------------
// Main window
// ---------------------------------------------------------------------------

struct ContentView: View {
    @ObservedObject var runner: Runner
    @ObservedObject var dropped: DroppedFolders
    @StateObject private var browser = DriveBrowser(remote: "gdrive")
    @State private var sources: [String]
    @State private var destination: String
    @State private var batchGB: Double
    @State private var keepStructure: Bool
    @State private var restoreAfterUpload: Bool
    @State private var noMove: Bool
    @State private var skipJunk: Bool
    @State private var webJpeg: Bool
    @State private var remote: String
    @State private var remotes: [String]
    @State private var batchMode: String
    @State private var batchCount: Int
    @State private var fileFilter: String = "all"
    @State private var showAdvanced: Bool = false
    @State private var showDedupe = false
    @State private var pinnedDestinations: [String]
    @State private var recentDestinations: [String]
    @State private var resolvingLink = false
    @State private var transfers: Int
    @State private var selectedBatchID: Int?
    @State private var bwlimit: String
    @State private var verifyChecksums: Bool
    @State private var reportEnabled: Bool
    @State private var autoSubfolder: Bool
    @State private var detectDuplicates: Bool
    @State private var notifications: Bool
    @State private var scheduleEnabled: Bool
    @State private var scheduleAt: String
    @State private var batchWorkers: Int
    @State private var maxFiles: Int
    @State private var publicViewer: Bool
    @State private var finishAction: String
    @State private var disabledSources: Set<String>
    @State private var showPlan = false
    @State private var extendedMode: Bool
    @State private var sourceDestinations: [String: String]
    @State private var showHelp = false
    @State private var showClearLogs = false
    @State private var showResetProgress = false
    @State private var showRestoreConfirm = false
    @State private var deleteTarget: HistoryDeleteTarget?
    @State private var showDriveBrowser = false
    @State private var browsingSource: String?
    @State private var isDropTarget = false
    @State private var history: [RunRecord] = []
    @State private var ledger: LedgerInfo?

    init(runner: Runner, dropped: DroppedFolders) {
        self.runner = runner
        self.dropped = dropped
        let s = loadGUISettings()
        let avail = loadRemotes()
        _sources = State(initialValue: s.sources)
        _destination = State(initialValue: s.destination)
        _batchGB = State(initialValue: s.batchGB)
        _keepStructure = State(initialValue: s.keepStructure)
        _restoreAfterUpload = State(initialValue: s.restoreAfterUpload)
        _noMove = State(initialValue: s.noMove)
        _skipJunk = State(initialValue: s.skipJunk)
        _webJpeg = State(initialValue: s.webJpeg)
        _remote = State(initialValue: avail.contains(s.remote) ? s.remote : (avail.first ?? "gdrive"))
        _remotes = State(initialValue: avail)
        _batchMode = State(initialValue: s.batchMode)
        _batchCount = State(initialValue: s.batchCount)
        _pinnedDestinations = State(initialValue: s.pinnedDestinations)
        _recentDestinations = State(initialValue: s.recentDestinations)
        _transfers = State(initialValue: s.transfers)
        _selectedBatchID = State(initialValue: nil)
        _bwlimit = State(initialValue: s.bwlimit)
        _verifyChecksums = State(initialValue: s.verifyChecksums)
        _reportEnabled = State(initialValue: s.reportEnabled)
        _autoSubfolder = State(initialValue: s.autoSubfolder)
        _detectDuplicates = State(initialValue: s.detectDuplicates)
        _notifications = State(initialValue: s.notifications)
        _scheduleEnabled = State(initialValue: s.scheduleEnabled)
        _scheduleAt = State(initialValue: s.scheduleAt)
        _batchWorkers = State(initialValue: s.batchWorkers)
        _maxFiles = State(initialValue: s.maxFiles)
        _publicViewer = State(initialValue: s.publicViewer)
        _finishAction = State(initialValue: s.finishAction)
        _disabledSources = State(initialValue: Set(s.disabledSources))
        _extendedMode = State(initialValue: s.extendedMode)
        _sourceDestinations = State(initialValue: s.sourceDestinations)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
            sourceBox
            destinationBox
            batchBox
            controls
            progressBox
            batchTableView
            fileGalleryView
            historyBox
                logBox
            }
            .padding(20)
        }
        .frame(minWidth: 880, minHeight: 760)
        .onChange(of: sources) { _ in persist() }
        .onChange(of: destination) { val in
            if val.contains("drive.google.com/") && !resolvingLink {
                resolvePastedDriveURL(val)
            }
            persist()
        }
        .onChange(of: pinnedDestinations) { _ in persist() }
        .onChange(of: recentDestinations) { _ in persist() }
        .onChange(of: batchGB) { _ in persist() }
        .onChange(of: keepStructure) { _ in persist() }
        .onChange(of: restoreAfterUpload) { _ in persist() }
        .onChange(of: extendedMode) { _ in persist() }
        .onChange(of: sourceDestinations) { _ in persist() }
        .onChange(of: transfers) { _ in persist() }
        .onChange(of: bwlimit) { _ in persist() }
        .onChange(of: verifyChecksums) { _ in persist() }
        .onChange(of: reportEnabled) { _ in persist() }
        .onChange(of: autoSubfolder) { _ in persist() }
        .onChange(of: detectDuplicates) { _ in persist() }
        .onChange(of: notifications) { _ in persist() }
        .onChange(of: scheduleEnabled) { _ in persist() }
        .onChange(of: scheduleAt) { _ in persist() }
        .onChange(of: batchWorkers) { _ in persist() }
        .onChange(of: maxFiles) { _ in persist() }
        .onChange(of: publicViewer) { _ in persist() }
        .onChange(of: finishAction) { _ in persist() }
        .onChange(of: disabledSources) { _ in persist() }
        .onChange(of: noMove) { _ in persist() }
        .onChange(of: skipJunk) { _ in persist() }
        .onChange(of: webJpeg) { _ in persist() }
        .onChange(of: batchMode) { _ in persist() }
        .onChange(of: batchCount) { _ in persist() }
        .onChange(of: remote) { newRemote in
            browser.switchRemote(newRemote)
            if destination.contains(":") {
                let rest = destination.split(separator: ":", maxSplits: 1).dropFirst().joined()
                destination = "\(newRemote):\(rest)"
            }
            persist()
        }
        .onChange(of: dropped.pending) { incoming in
            guard !incoming.isEmpty else { return }
            for path in incoming where !sources.contains(path) {
                sources.append(path)
            }
            dropped.pending.removeAll()
        }
        .onChange(of: runner.dedupeOutput) { text in
            if !text.isEmpty && !runner.deduping { showDedupe = true }
        }
        .onChange(of: runner.planText) { text in
            if !text.isEmpty && !runner.planning { showPlan = true }
        }
        .onChange(of: runner.running) { running in
            if !running { refreshHistory() }
        }
        .onAppear {
            remotes = loadRemotes()
            browser.switchRemote(remote)
            if !dropped.pending.isEmpty {
                for path in dropped.pending where !sources.contains(path) {
                    sources.append(path)
                }
                dropped.pending.removeAll()
            }
            refreshHistory()
            runner.refreshStatus()
        }
        .sheet(isPresented: $showDedupe) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Google Drive duplicate check").font(.headline)
                ScrollView {
                    Text(runner.dedupeOutput)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 220)
                HStack {
                    Button("Close") { showDedupe = false }
                    Spacer()
                    Button("Dedupe now (keep newest)") {
                        showDedupe = false
                        runner.runDedupe(apply: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .frame(width: 560, height: 360)
        }
        .sheet(isPresented: $showDriveBrowser) {
            DriveBrowserView(browser: browser, destination: browserDestination)
        }
        .confirmationDialog("Restore the original folder layout?", isPresented: $showRestoreConfirm,
                            titleVisibility: .visible) {
            Button("Restore folders") { runner.restoreNow(sources: sources) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Files are moved out of Batch folders back to their original folders. Missing files are skipped. Stop the queue first.")
        }
        .alert("Preflight plan", isPresented: $showPlan) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(runner.planText.isEmpty ? "Planning…" : runner.planText)
        }
        .confirmationDialog("Remove this record?", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        ), titleVisibility: .visible, presenting: deleteTarget) { target in
            Button("Delete", role: .destructive) { performDelete(target) }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            switch target {
            case .run:
                Text("Removes this row from History. Batch folders, state.json and Drive files stay.")
            case .unfinished:
                Text("Deletes state.json (the resume ledger) for this unfinished run. " +
                     "Batch folders and Drive files stay.")
            }
        }
        .alert("How this works", isPresented: $showHelp) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("1. Drag one or more source folders into the window (or use Add folders…).\n" +
                 "2. Set the Drive destination, batch size and whether to keep the folder tree.\n" +
                 "3. Press Prepare & upload all — each source is batched then uploaded, one after another.\n\n" +
                 "Files are moved into Batch folders, verified by name+size (or relative path when " +
                 "structure is preserved), and progress is saved so you can resume later. " +
                 "Optional: bandwidth cap, MD5 checksums, per-file CSV report, auto subfolder, " +
                 "duplicate-filename warning, desktop notification, scheduled start and a menu-bar progress readout. " +
                 "Nothing is compressed, renamed or deleted.")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Files → Google Drive")
                    .font(.system(size: 23, weight: .bold))
                Text("Batch, upload and verify any file type — one or many source folders.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button { showHelp = true } label: { Image(systemName: "questionmark.circle").font(.system(size: 20)) }
                .buttonStyle(.plain)
                .help("How this works")
        }
    }

    private var sourceBox: some View {
        GroupBox(label: Text("1 · Source folders").bold()) {
            VStack(alignment: .leading, spacing: 8) {
                if sources.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.down.doc").font(.system(size: 26)).foregroundStyle(.secondary)
                        Text("Drag folders here — one or many").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 92)
                } else {
                    ForEach(sources, id: \.self) { path in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.fill").foregroundStyle(.orange)
                                Text(path).lineLimit(1).truncationMode(.middle)
                                    .strikethrough(disabledSources.contains(path))
                                    .foregroundStyle(disabledSources.contains(path) ? .secondary : .primary)
                                Spacer()
                                Button { moveSource(path, by: -1) } label: { Image(systemName: "chevron.up") }
                                    .buttonStyle(.borderless).disabled(sources.first == path)
                                Button { moveSource(path, by: 1) } label: { Image(systemName: "chevron.down") }
                                    .buttonStyle(.borderless).disabled(sources.last == path)
                                Button { toggleSource(path) } label: {
                                    Image(systemName: disabledSources.contains(path) ? "eye.slash" : "eye")
                                }
                                .buttonStyle(.borderless)
                                .help(disabledSources.contains(path) ? "Enable this source" : "Skip this source")
                                Button { removeSource(path) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                            }
                            if extendedMode {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.turn.down.right")
                                        .font(.caption).foregroundStyle(.secondary)
                                    TextField("Own destination (blank = shared one below)", text: destinationBinding(path))
                                        .textFieldStyle(.roundedBorder)
                                        .font(.caption)
                                    Button {
                                        browsingSource = path
                                        browser.load(browser.path)
                                        showDriveBrowser = true
                                    } label: {
                                        Label("Browse…", systemImage: "folder")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Browse Drive for this source")
                                }
                            }
                        }
                    }
                }
                HStack {
                    Button("Add folders…") { chooseFolders() }
                    Button("Clear") { sources = []; sourceDestinations = [:] }.disabled(sources.isEmpty)
                    Spacer()
                    Toggle("Extended mode", isOn: $extendedMode)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                    Text("\(sources.count) folder(s)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isDropTarget ? Color.accentColor.opacity(0.12) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(style: StrokeStyle(lineWidth: isDropTarget ? 2 : 1, dash: [6]))
                    .foregroundStyle(isDropTarget ? Color.accentColor : Color.secondary.opacity(0.35))
            )
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTarget) { providers in
                handleDrop(providers)
            }
        }
    }

    private var destinationBox: some View {
        GroupBox(label: Text("2 · Drive destination").bold()) {
            HStack(spacing: 8) {
                Picker("Account", selection: $remote) {
                    ForEach(remotes, id: \.self) { r in
                        Text("\(r):").tag(r)
                    }
                }
                .labelsHidden()
                .frame(width: 98)
                TextField("Paste a Drive URL or path (e.g. gdrive:UC/2026/Event)", text: $destination)
                    .textFieldStyle(.roundedBorder)
                if resolvingLink {
                    ProgressView().controlSize(.small)
                }
                Menu {
                    let cur = destination.trimmingCharacters(in: .newlines)
                    if !cur.isEmpty {
                        if pinnedDestinations.contains(cur) {
                            Button("Unpin current folder") {
                                pinnedDestinations.removeAll { $0 == cur }
                            }
                        } else {
                            Button("Pin current folder") {
                                pinnedDestinations.insert(cur, at: 0)
                            }
                        }
                        Divider()
                    }
                    if !pinnedDestinations.isEmpty {
                        Section("Pinned") {
                            ForEach(pinnedDestinations, id: \.self) { item in
                                Button("★ \(item)") { destination = item }
                            }
                        }
                    }
                    if !recentDestinations.isEmpty {
                        Section("Recent") {
                            ForEach(recentDestinations, id: \.self) { item in
                                Button(item) { destination = item }
                            }
                        }
                    }
                    if pinnedDestinations.isEmpty && recentDestinations.isEmpty {
                        Text("No pinned or recent folders yet")
                    }
                } label: {
                    Image(systemName: pinnedDestinations.contains(destination.trimmingCharacters(in: .newlines)) ? "star.fill" : "star")
                }
                .menuStyle(.borderlessButton).fixedSize()
                .help("Pinned & recent Drive folders")
                Button {
                    browsingSource = nil
                    browser.openAtDestination(destination)
                    showDriveBrowser = true
                } label: {
                    Label("Browse…", systemImage: "folder")
                }
                Button("Open Drive") {
                    let target = runner.destURL.isEmpty ? "https://drive.google.com/drive/my-drive" : runner.destURL
                    if let url = URL(string: target) {
                        NSWorkspace.shared.open(url)
                    }
                }
                Menu("Account") {
                    Button("Re-auth \(remote): in Terminal") {
                        openRcloneInTerminal("config reconnect \(remote):")
                    }
                    Button("Add Drive account…") {
                        openRcloneInTerminal("config")
                    }
                    Button("Reload accounts") {
                        remotes = loadRemotes()
                    }
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            .padding(.top, 4)
            Text(extendedMode
                 ? "Shared default. Paste any drive.google.com folder link or use ★ for pinned/recent folders."
                 : "Paste any Google Drive folder link, pick from ★ pinned/recent, or click Browse… (supports Search all Drive).")
                .font(.caption).foregroundStyle(.secondary).padding(.top, 2)
        }
    }

    private func resolvePastedDriveURL(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("drive.google.com/") else { return }
        resolvingLink = true
        let curRemote = remote
        runner.status = "Resolving Google Drive link…"
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: pythonPath)
            p.arguments = [base.appendingPathComponent("uploader.py").path,
                           "--remote", curRemote, "--resolve-url", trimmed]
            p.currentDirectoryURL = base
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do { try p.run() } catch {
                DispatchQueue.main.async {
                    resolvingLink = false
                    runner.status = "Could not resolve Drive link"
                }
                return
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            DispatchQueue.main.async {
                resolvingLink = false
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    runner.status = "Could not parse Drive link"
                    return
                }
                if let err = obj["error"] as? String {
                    runner.status = "Drive link error: \(err)"
                    return
                }
                let path = obj["path"] as? String ?? ""
                let fid = obj["id"] as? String ?? ""
                let name = obj["name"] as? String ?? ""
                let shared = obj["shared"] as? Bool ?? false
                if !shared && !path.isEmpty {
                    destination = "\(curRemote):\(path)"
                    rememberRecentDestination(destination)
                    runner.status = "Resolved Drive link → \(path)"
                } else if !fid.isEmpty {
                    destination = "\(curRemote):id:\(fid)"
                    rememberRecentDestination(destination)
                    runner.status = "Resolved shared Drive folder: \(name)"
                }
            }
        }
    }

    private func rememberRecentDestination(_ dest: String) {
        let clean = dest.trimmingCharacters(in: .newlines)
        guard !clean.isEmpty && !clean.contains("drive.google.com/") else { return }
        recentDestinations.removeAll { $0 == clean }
        recentDestinations.insert(clean, at: 0)
        if recentDestinations.count > 8 {
            recentDestinations = Array(recentDestinations.prefix(8))
        }
    }

    private var batchBox: some View {
        GroupBox(label: Text("3 · Batching, speed & options").bold()) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Text("Batching").font(.callout)
                    Picker("Batching", selection: $batchMode) {
                        Text("Single batch").tag("single")
                        Text("Split into N").tag("count")
                        Text("By size (GB)").tag("size")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }
                .padding(.top, 4)

                if batchMode == "count" {
                    HStack(spacing: 12) {
                        Text("Number of batches").font(.callout)
                        Stepper(value: $batchCount, in: 2...20) {
                            Text("\(batchCount) batches").monospacedDigit().frame(width: 72, alignment: .trailing)
                        }
                        Text("Automatically divides total size evenly into \(batchCount) batches.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if batchMode == "size" {
                    HStack(spacing: 10) {
                        Slider(value: $batchGB, in: 0.15...10, step: 0.05)
                        Text(batchGB < 1
                             ? String(format: "%.2f GB", batchGB)
                             : String(format: "%.1f GB", batchGB))
                            .monospacedDigit().frame(width: 64, alignment: .trailing)
                        Stepper("", value: $batchGB, in: 0.15...10, step: 0.05).labelsHidden()
                        Menu("Presets") {
                            Button("150 MB") { batchGB = 0.15 }
                            Button("250 MB") { batchGB = 0.25 }
                            Button("500 MB") { batchGB = 0.5 }
                            Button("1 GB") { batchGB = 1 }
                            Button("2 GB") { batchGB = 2 }
                            Button("5 GB") { batchGB = 5 }
                            Button("9 GB") { batchGB = 9 }
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                    }
                } else {
                    Text("Uploads all files in 1 batch — fastest for 1,000+ small files (no split overhead).")
                        .font(.caption).foregroundStyle(.secondary)
                }

                HStack(spacing: 18) {
                    Toggle("Zero-move (leave SSD folders untouched)", isOn: $noMove)
                    Toggle("Keep folder structure on Drive", isOn: $keepStructure)
                    Toggle("Skip camera/OS junk", isOn: $skipJunk)
                }
                .padding(.top, 2)

                if !noMove {
                    Toggle("Restore original folders after upload", isOn: $restoreAfterUpload)
                }

                HStack(spacing: 16) {
                    HStack(spacing: 8) {
                        Text("Simultaneous uploads").font(.callout)
                        Stepper(value: $transfers, in: 1...16) {
                            Text("\(transfers)").monospacedDigit().frame(width: 24, alignment: .trailing)
                        }
                    }
                    Toggle("Public Drive link (previews)", isOn: $publicViewer)
                }

                DisclosureGroup(isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            Text("Parallel batches").font(.callout)
                            Stepper(value: $batchWorkers, in: 1...4) {
                                Text("\(batchWorkers)").monospacedDigit().frame(width: 22, alignment: .trailing)
                            }
                            Text("1 = one batch at a time").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 12) {
                            Text("Max files per batch").font(.callout)
                            Stepper(value: $maxFiles, in: 0...5000, step: 50) {
                                Text(maxFiles == 0 ? "no limit" : "\(maxFiles)")
                                    .monospacedDigit().frame(width: 64, alignment: .trailing)
                            }
                            Text("0 = only the GB cap").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 10) {
                            Text("Bandwidth limit").font(.callout)
                            TextField("unlimited — e.g. 20M", text: $bwlimit)
                                .textFieldStyle(.roundedBorder).frame(width: 150)
                            Text("empty = full speed").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 10) {
                            Picker("When the queue finishes", selection: $finishAction) {
                                Text("Do nothing").tag("none")
                                Text("Sleep the Mac").tag("sleep")
                                Text("Eject the source SSD").tag("eject")
                                Text("Quit the app").tag("quit")
                            }
                            .pickerStyle(.menu)
                        }
                        Toggle("Upload web-sized JPEG copies (2048px via macOS sips; originals untouched)", isOn: $webJpeg)
                        Toggle("Verify MD5 checksums after each batch (slower, catches corruption)", isOn: $verifyChecksums)
                        Toggle("Write a per-file upload report (CSV in reports/)", isOn: $reportEnabled)
                        Toggle("Auto-create a Drive subfolder for each source", isOn: $autoSubfolder)
                        Toggle("Warn about duplicate filenames across sources", isOn: $detectDuplicates)
                        Toggle("Notify me when the queue finishes or fails", isOn: $notifications)
                        HStack(spacing: 10) {
                            Toggle("Schedule the start", isOn: $scheduleEnabled)
                            TextField("01:00", text: $scheduleAt)
                                .textFieldStyle(.roundedBorder).frame(width: 64)
                                .disabled(!scheduleEnabled)
                            Text("today or tomorrow, local time").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("Advanced options")
                        .font(.callout.weight(.medium))
                }
                .padding(.top, 2)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                persist()
                rememberRecentDestination(destination)
                guard !enabledSources.isEmpty else {
                    runner.status = "Enable at least one source folder"
                    return
                }
                runner.start(sources: enabledSources, destination: destination,
                             destinations: extendedMode ? sourceDestinations : [:],
                             batchGB: batchGB, keepStructure: keepStructure,
                             transfers: transfers, bwlimit: bwlimit,
                             verifyChecksums: verifyChecksums,
                             reportEnabled: reportEnabled,
                             autoSubfolder: autoSubfolder,
                             detectDuplicates: detectDuplicates,
                             notifications: notifications,
                             scheduleEnabled: scheduleEnabled,
                             scheduleAt: scheduleAt,
                             restoreAfterUpload: restoreAfterUpload,
                             batchWorkers: batchWorkers,
                             maxFiles: maxFiles,
                             publicViewer: publicViewer,
                             finishAction: finishAction,
                             noMove: noMove,
                             skipJunk: skipJunk,
                             webJpeg: webJpeg,
                             remote: remote,
                             batchMode: batchMode,
                             batchCount: batchCount)
            } label: {
                Label(noMove ? "Upload all" : "Prepare & upload all", systemImage: "arrow.up.circle")
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(runner.running || enabledSources.isEmpty)

            Button {
                persist()
                guard let first = enabledSources.first else {
                    runner.status = "Enable a source folder to watch"
                    return
                }
                runner.startWatch(source: first, destination: destination, remote: remote,
                                  keepStructure: keepStructure, skipJunk: skipJunk,
                                  transfers: transfers, publicViewer: publicViewer,
                                  webJpeg: webJpeg)
            } label: {
                Label("Watch", systemImage: "eye.circle")
            }
            .disabled(runner.running || enabledSources.isEmpty)

            Button {
                if runner.paused { runner.resume() } else { runner.pause() }
            } label: {
                Label(runner.paused ? "Resume" : "Pause", systemImage: runner.paused ? "play.circle" : "pause.circle")
            }
            .disabled(!runner.running)

            Button { runner.stop() } label: { Label("Stop", systemImage: "stop.circle") }
                .disabled(!runner.running)

            if !noMove || hasLegacyBatchFolders(sources) {
                Button {
                    showRestoreConfirm = true
                } label: {
                    Label("Restore folders", systemImage: "arrow.uturn.backward.circle")
                }
                .disabled(runner.running || sources.isEmpty)
            }

            Button {
                runner.requestPlan(sources: enabledSources, destination: destination,
                                   batchGB: batchGB, maxFiles: maxFiles,
                                   keepStructure: keepStructure,
                                   batchMode: batchMode, batchCount: batchCount)
            } label: {
                Label("Plan only", systemImage: "list.bullet.rectangle")
            }
            .disabled(runner.running || runner.planning || enabledSources.isEmpty)

            Menu("Tools") {
                Button("Re-check Drive") { runner.verifyDrive() }
                Button("Dedupe Drive folder…") { runner.runDedupe(apply: false) }
            }
            .disabled(runner.running || runner.deduping)

            Spacer()

            Text(runner.status)
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(2).multilineTextAlignment(.trailing)
                .frame(maxWidth: 380, alignment: .trailing)
        }
    }

    private var progressBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            if runner.running && runner.phase == "verifying" {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Upload finished — verifying files on Google Drive…")
                            .font(.callout.weight(.semibold))
                        Text("Please keep the app open until verification completes.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(10)
                .background(Color.orange.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else if !runner.running && runner.phase == "done" {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).font(.title3)
                    Text("All \(runner.totalFiles) files (\(shortBytes(runner.totalBytes))) verified on Google Drive — safe to close.")
                        .font(.callout.weight(.semibold))
                    Spacer()
                }
                .padding(10)
                .background(Color.green.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 12) {
                ProgressView(value: runner.progress)
                Text(String(format: "%.0f%%", runner.progress * 100))
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
                if runner.totalFiles > 0 {
                    Text("\(runner.doneFiles)/\(runner.totalFiles) files" +
                         (runner.filesPerSec > 0 ? String(format: " · %.1f/s", runner.filesPerSec) : ""))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if !runner.destURL.isEmpty {
                HStack(spacing: 8) {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(runner.destURL, forType: .string)
                        runner.status = "Drive link copied to clipboard"
                    } label: {
                        Label("Copy Drive Link", systemImage: "link")
                    }
                    .controlSize(.small)
                    Button {
                        let name = runner.lastSourceName.isEmpty ? "Upload" : runner.lastSourceName
                        let summary = "\(name) — \(runner.totalFiles) files (\(shortBytes(runner.totalBytes))) uploaded ✓ \(runner.destURL)"
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(summary, forType: .string)
                        runner.status = "Chat summary copied to clipboard"
                    } label: {
                        Label("Copy Chat Summary", systemImage: "doc.on.doc")
                    }
                    .controlSize(.small)
                    Spacer()
                }
            }
            if !runner.sourceProgress.isEmpty {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(runner.sourceProgress) { p in
                            HStack(spacing: 8) {
                                Image(systemName: progressIcon(p.state))
                                    .foregroundStyle(progressColor(p.state))
                                Text(p.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(p.state).font(.caption).foregroundStyle(.secondary)
                                ProgressView(value: p.fraction).frame(width: 130)
                            }
                            .font(.callout)
                        }
                    }
                }
                .frame(maxHeight: 120)
            }
            if runner.speedHistory.count > 1 {
                HStack(spacing: 10) {
                    SpeedSparkline(values: runner.speedHistory)
                        .frame(height: 34)
                        .background(Color.secondary.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    Text("\(shortBytes(Int64(runner.speedHistory.last ?? 0)))/s")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 82, alignment: .trailing)
                }
            }
        }
    }

    private var batchTableView: some View {
        GroupBox(label: HStack {
            Text("Batches").bold()
            Spacer()
            Text("live from the uploader").font(.caption).foregroundStyle(.secondary)
        }) {
            if runner.batchRows.isEmpty {
                Text("No batch data yet — start a run.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 36)
            } else {
                VStack(spacing: 3) {
                    batchHeader
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(runner.batchRows) { row in
                                batchRowView(row)
                            }
                        }
                    }
                    .frame(maxHeight: 180)
                }
                .padding(.top, 4)
            }
        }
    }

    private var batchHeader: some View {
        HStack(spacing: 8) {
            Text("#").frame(width: 24, alignment: .leading)
            Text("Batch").frame(maxWidth: .infinity, alignment: .leading)
            Text("Clips").frame(width: 44, alignment: .trailing)
            Text("Size").frame(width: 72, alignment: .trailing)
            Text("Status").frame(width: 78, alignment: .leading)
            Text("Progress").frame(width: 160, alignment: .leading)
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.secondary)
    }

    private func batchRowView(_ row: BatchRow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(String(format: "%02d", row.idx))
                    .frame(width: 24, alignment: .leading)
                Text(row.name)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(row.count)")
                    .frame(width: 44, alignment: .trailing)
                Text(shortBytes(row.bytes))
                    .frame(width: 72, alignment: .trailing)
                Text(batchStatusText(row.status))
                    .frame(width: 78, alignment: .leading)
                    .foregroundStyle(batchStatusColor(row.status))
                HStack(spacing: 4) {
                    if row.status == "verifying" {
                        ProgressView().controlSize(.mini)
                        Text("Verifying on Drive…")
                            .font(.system(size: 10)).foregroundStyle(.orange)
                    } else {
                        ProgressView(value: row.progress).frame(width: 120)
                        Text(String(format: "%3.0f%%", row.progress * 100))
                            .font(.system(size: 10)).monospacedDigit()
                            .frame(width: 34, alignment: .trailing)
                    }
                }
                .frame(width: 160, alignment: .leading)
            }
            if !row.msg.isEmpty {
                Text(row.msg)
                    .font(.system(size: 10))
                    .foregroundStyle((row.status == "error" || row.status == "local_error") ? .red : .secondary)
                    .lineLimit(2)
                    .padding(.leading, 32)
            }
        }
        .font(.system(size: 11))
        .padding(.vertical, 2)
        .background(selectedBatchID == row.id ? Color.accentColor.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { selectedBatchID = row.id }
    }

    private var selectedBatch: BatchRow? {
        runner.batchRows.first(where: { $0.id == selectedBatchID }) ?? runner.batchRows.first
    }

    private struct GalleryFile: Identifiable {
        let id = UUID()
        let url: URL
        let name: String
        let size: Int64
    }

    private func galleryFiles(in dir: String) -> [GalleryFile] {
        let root = URL(fileURLWithPath: dir)
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [GalleryFile] = []
        for case let url as URL in en {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            out.append(GalleryFile(url: url, name: url.lastPathComponent, size: size))
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func filteredFiles(_ files: [UploadFileRow]) -> [UploadFileRow] {
        let baseList: [UploadFileRow]
        switch fileFilter {
        case "active": baseList = files.filter { $0.status == "uploading" }
        case "waiting": baseList = files.filter { $0.status == "pending" }
        case "done": baseList = files.filter { $0.status == "done" }
        default:
            // Pin actively uploading files to the top so they are always visible immediately
            let active = files.filter { $0.status == "uploading" }
            let rest = files.filter { $0.status != "uploading" }
            baseList = active + rest
        }
        return baseList
    }

    private var fileGalleryView: some View {
        GroupBox(label: HStack(spacing: 10) {
            Text("Upload queue").bold()
            Picker("Filter", selection: $fileFilter) {
                Text("All").tag("all")
                Text("Active").tag("active")
                Text("Waiting").tag("waiting")
                Text("Done").tag("done")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 240)
            Spacer()
            if let b = selectedBatch {
                Text("\(b.count) files · \(shortBytes(b.bytes))").font(.caption).foregroundStyle(.secondary)
                Button("Open folder") {
                    if !b.dir.isEmpty { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: b.dir)]) }
                }.buttonStyle(.plain).font(.caption)
            }
        }) {
            if let b = selectedBatch, !b.files.isEmpty {
                let rows = filteredFiles(b.files)
                VStack(spacing: 2) {
                    HStack(spacing: 8) {
                        Text("").frame(width: 16)
                        Text("File").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Size").frame(width: 70, alignment: .trailing)
                        Text("Progress").frame(width: 150, alignment: .leading)
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)

                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(rows) { f in
                                HStack(spacing: 8) {
                                    Image(systemName: fileStatusIcon(f.status))
                                        .font(.caption)
                                        .foregroundStyle(fileStatusColor(f.status))
                                        .frame(width: 16)
                                    Text(f.name)
                                        .font(.system(size: 11))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(shortBytes(f.bytes))
                                        .font(.system(size: 10)).monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .frame(width: 70, alignment: .trailing)
                                    HStack(spacing: 6) {
                                        if f.status == "uploading" {
                                            ProgressView(value: Double(f.pct), total: 100)
                                                .frame(width: 96)
                                            Text("\(f.pct)%")
                                                .font(.system(size: 10)).monospacedDigit()
                                                .foregroundStyle(Color.accentColor)
                                                .frame(width: 38, alignment: .trailing)
                                        } else {
                                            Text(fileStatusText(f.status))
                                                .font(.system(size: 10))
                                                .foregroundStyle(fileStatusColor(f.status))
                                        }
                                    }
                                    .frame(width: 150, alignment: .leading)
                                }
                                .padding(.vertical, 2)
                                .background(f.status == "uploading" ? Color.accentColor.opacity(0.10) : Color.clear)
                            }
                        }
                    }
                    .frame(maxHeight: 330)
                }
            } else {
                Text("Start an upload to see each file's progress here.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func fileStatusIcon(_ status: String) -> String {
        switch status {
        case "done": return "checkmark.circle.fill"
        case "uploading": return "arrow.up.circle.fill"
        default: return "circle"
        }
    }

    private func fileStatusColor(_ status: String) -> Color {
        switch status {
        case "done": return .green
        case "uploading": return .accentColor
        default: return .secondary
        }
    }

    private func fileStatusText(_ status: String) -> String {
        switch status {
        case "done": return "Uploaded"
        case "uploading": return "Uploading…"
        default: return "Waiting"
        }
    }

    private func batchIcon(_ status: String) -> String {
        switch status {
        case "verified": return "checkmark.circle.fill"
        case "uploading", "verifying": return "arrow.up.circle.fill"
        case "error": return "exclamationmark.triangle.fill"
        default: return "clock"
        }
    }

    private func batchStatusText(_ status: String) -> String {
        status.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private func batchStatusColor(_ status: String) -> Color {
        switch status {
        case "verified": return .green
        case "uploading", "verifying", "scanning": return .orange
        case "error", "local_error": return .red
        default: return .secondary
        }
    }

    private func progressIcon(_ state: String) -> String {
        switch state {
        case "Done": return "checkmark.circle.fill"
        case "Uploading", "Preparing": return "arrow.up.circle.fill"
        case "Failed": return "xmark.circle.fill"
        default: return "circle"
        }
    }

    private func progressColor(_ state: String) -> Color {
        switch state {
        case "Done": return .green
        case "Failed": return .red
        case "Uploading", "Preparing": return .orange
        default: return .secondary
        }
    }

    private var historyBox: some View {
        GroupBox(label: HStack {
            Text("History & resume").bold()
            Spacer()
            Menu {
                Button("Open reports folder") { openReports() }
                Button("Open upload.log") {
                    NSWorkspace.shared.open(base.appendingPathComponent("upload.log"))
                }
                Divider()
                Button("Reset upload progress…", role: .destructive) {
                    guard !runner.running else {
                        runner.status = "Stop the queue before resetting progress"
                        return
                    }
                    showResetProgress = true
                }
                Button("Delete old upload logs…", role: .destructive) {
                    guard !runner.running else {
                        runner.status = "Stop the queue before clearing logs"
                        return
                    }
                    showClearLogs = true
                }
            } label: {
                Image(systemName: "trash")
            }
            .menuStyle(.borderlessButton)
            .help("Open or delete old logs and reports")
            Button { refreshHistory() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.plain).help("Refresh history")
        }) {
            VStack(alignment: .leading, spacing: 6) {
                if let l = ledger, l.verified < l.total, !(runner.running && runner.activeSource == l.source) {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(.orange)
                        Text("Unfinished: \(l.verified)/\(l.total) batches verified · \(shortPath(l.source))").lineLimit(1)
                        Spacer()
                        Button("Resume") { resume(source: l.source, destination: destination) }
                            .buttonStyle(.borderedProminent)
                            .disabled(runner.running)
                        Button("Reset…") { showResetProgress = true }
                            .help("Forget verified/error progress and re-upload every batch")
                            .disabled(runner.running)
                        Button {
                            deleteTarget = .unfinished(l.source)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Delete this unfinished record")
                        .disabled(runner.running)
                    }
                }
                ForEach(history.prefix(4)) { run in
                    HStack(spacing: 8) {
                        Image(systemName: run.verified ? "checkmark.circle.fill" : "clock")
                            .foregroundStyle(run.verified ? .green : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(shortPath(run.source)).lineLimit(1)
                                if run.verified {
                                    Text("Verified")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                }
                            }
                            Text("\(run.when) · \(run.files) files · \(run.remote):\(run.remotePath)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if !run.destURL.isEmpty {
                            Button("Open Drive") {
                                if let u = URL(string: run.destURL) { NSWorkspace.shared.open(u) }
                            }
                        }
                        Button(run.verified ? "Re-upload" : "Resume") {
                            resume(source: run.source, destination: "\(run.remote):\(run.remotePath)")
                        }
                        .disabled(runner.running)
                        Button {
                            deleteTarget = .run(run)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Delete this history entry")
                        .disabled(runner.running)
                    }
                }
                if history.isEmpty && (ledger?.verified ?? 0) >= (ledger?.total ?? 0) {
                    Text("No previous runs yet.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)
        }
        .confirmationDialog("Delete old upload logs?", isPresented: $showClearLogs,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { clearOldLogs() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes upload.log and every CSV in reports/. " +
                 "The resume ledger, batch folders and Drive uploads are untouched.")
        }
        .confirmationDialog("Reset upload progress?", isPresented: $showResetProgress,
                            titleVisibility: .visible) {
            Button("Reset progress", role: .destructive) { resetProgress() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes state.json so every batch is uploaded again. " +
                 "Local files, Drive files, logs and history are untouched.")
        }
    }

    private var logBox: some View {
        GroupBox(label: Text("Log").bold()) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(runner.log.isEmpty ? "Ready. Drag folders in, then press Prepare & upload all." : runner.log)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .id("bottom")
                }
                .frame(minHeight: 140)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .onChange(of: runner.log) { _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .padding(.top, 4)
        }
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add folders"
        panel.message = "Choose one or more folders to upload"
        if panel.runModal() == .OK { for url in panel.urls { addSource(url.path) } }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let u = item as? URL {
                    url = u
                }
                guard let u = url else { return }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else { return }
                DispatchQueue.main.async { addSource(u.path) }
            }
        }
        return true
    }

    private func addSource(_ path: String) {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return }
        if !sources.contains(p) { sources.append(p) }
    }

    private func removeSource(_ path: String) {
        sources.removeAll { $0 == path }
        sourceDestinations.removeValue(forKey: path)
        disabledSources.remove(path)
    }

    private var enabledSources: [String] {
        sources.filter { !disabledSources.contains($0) }
    }

    private func toggleSource(_ path: String) {
        if disabledSources.contains(path) { disabledSources.remove(path) }
        else { disabledSources.insert(path) }
    }

    private func moveSource(_ path: String, by delta: Int) {
        guard let i = sources.firstIndex(of: path) else { return }
        let j = i + delta
        guard sources.indices.contains(j) else { return }
        sources.swapAt(i, j)
    }

    private func destinationBinding(_ path: String) -> Binding<String> {
        Binding(
            get: { sourceDestinations[path] ?? "" },
            set: { sourceDestinations[path] = $0 }
        )
    }

    private var browserDestination: Binding<String> {
        Binding(
            get: {
                if let path = browsingSource { return sourceDestinations[path] ?? "" }
                return destination
            },
            set: { value in
                if let path = browsingSource { sourceDestinations[path] = value }
                else { destination = value }
            }
        )
    }

    private func resume(source: String, destination: String) {
        sources = [source]
        self.destination = destination
        persist()
        runner.start(sources: [source], destination: destination,
                     destinations: [:], batchGB: batchGB, keepStructure: keepStructure,
                     transfers: transfers, bwlimit: bwlimit,
                     verifyChecksums: verifyChecksums,
                     reportEnabled: reportEnabled,
                     autoSubfolder: autoSubfolder,
                     detectDuplicates: detectDuplicates,
                     notifications: notifications,
                     scheduleEnabled: scheduleEnabled,
                     scheduleAt: scheduleAt,
                     restoreAfterUpload: restoreAfterUpload)
    }

    private func openReports() {
        let dir = base.appendingPathComponent("reports")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    private func resetProgress() {
        guard !runner.running else {
            runner.status = "Stop the queue before resetting progress"
            return
        }
        try? FileManager.default.removeItem(at: stateURL)
        runner.batchRows = []
        runner.sourceProgress = []
        runner.status = "Upload progress reset — next Start re-uploads every batch"
        refreshHistory()
    }

    private func clearOldLogs() {
        let fm = FileManager.default
        try? fm.removeItem(at: base.appendingPathComponent("upload.log"))
        let reports = base.appendingPathComponent("reports")
        if let files = try? fm.contentsOfDirectory(at: reports, includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension.lowercased() == "csv" {
                try? fm.removeItem(at: f)
            }
        }
        history = loadHistory()
        ledger = loadLedger()
        runner.status = "Old upload logs cleared"
    }

    private func performDelete(_ target: HistoryDeleteTarget) {
        switch target {
        case .run(let run):
            guard var state = readJSON(wizardStateURL),
                  var entries = state["history"] as? [[String: Any]] else { return }
            entries.removeAll { entry in
                (entry["when"] as? String) == run.when &&
                (entry["source"] as? String) == run.source &&
                (entry["remote_path"] as? String) == run.remotePath
            }
            state["history"] = entries
            writeJSON(state, to: wizardStateURL)
            runner.status = "History entry removed"
        case .unfinished:
            try? FileManager.default.removeItem(at: stateURL)
            runner.status = "Unfinished resume record cleared"
        }
        deleteTarget = nil
        refreshHistory()
    }

    private func refreshHistory() {
        history = loadHistory()
        ledger = loadLedger()
    }

    private func persist() {
        saveGUISettings(SavedGUI(sources: sources, destination: destination,
                                 batchGB: batchGB, keepStructure: keepStructure,
                                 restoreAfterUpload: restoreAfterUpload,
                                 extendedMode: extendedMode,
                                 sourceDestinations: sourceDestinations,
                                 transfers: transfers, bwlimit: bwlimit,
                                 verifyChecksums: verifyChecksums,
                                 reportEnabled: reportEnabled,
                                 autoSubfolder: autoSubfolder,
                                 detectDuplicates: detectDuplicates,
                                 notifications: notifications,
                                 scheduleEnabled: scheduleEnabled,
                                 scheduleAt: scheduleAt,
                                 batchWorkers: batchWorkers,
                                 maxFiles: maxFiles,
                                 publicViewer: publicViewer,
                                 finishAction: finishAction,
                                 disabledSources: Array(disabledSources),
                                 noMove: noMove,
                                 skipJunk: skipJunk,
                                 webJpeg: webJpeg,
                                 remote: remote,
                                 batchMode: batchMode,
                                 batchCount: batchCount,
                                 pinnedDestinations: pinnedDestinations,
                                 recentDestinations: recentDestinations))
    }
}

// ---------------------------------------------------------------------------
// App
// ---------------------------------------------------------------------------

struct MenuBarLabel: View {
    @ObservedObject var runner: Runner

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: runner.running ? "arrow.up.circle.fill" : "arrow.up.circle")
            if runner.running {
                if runner.totalFiles > 0 {
                    Text("\(runner.doneFiles)/\(runner.totalFiles)").monospacedDigit()
                } else {
                    Text("\(Int((runner.progress * 100).rounded()))%").monospacedDigit()
                }
            }
        }
    }
}

struct MenuBarView: View {
    @ObservedObject var runner: Runner

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Footage Uploader").font(.headline)
            Text(runner.status).font(.callout).lineLimit(2)
            ProgressView(value: runner.progress)
            HStack {
                Text(runner.totalFiles > 0
                     ? "\(runner.doneFiles)/\(runner.totalFiles) files (\(Int((runner.progress * 100).rounded()))%)"
                     : "\(Int((runner.progress * 100).rounded()))% done")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if runner.running {
                    Button("Stop") { runner.stop() }
                }
            }
            if !runner.destURL.isEmpty {
                Button("Copy Drive Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(runner.destURL, forType: .string)
                }
            }
            Divider()
            Button("Open Footage Uploader") {
                NSApp.activate(ignoringOtherApps: true)
                if let w = NSApp.windows.first(where: { $0.title.contains("Footage") }) {
                    w.makeKeyAndOrderFront(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}

@main
struct FootageUploaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var runner = Runner()

    var body: some Scene {
        WindowGroup("Footage Uploader") {
            ContentView(runner: runner, dropped: appDelegate.dropped)
                .onAppear {
                    appDelegate.isRunning = { runner.running }
                }
        }
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarView(runner: runner)
        } label: {
            MenuBarLabel(runner: runner)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Local file thumbnails

private struct FileThumbnail: View {
    let url: URL
    @State private var image: NSImage?
    private static let cache = NSCache<NSString, NSImage>()

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        let key = url.path as NSString
        if let cached = Self.cache.object(forKey: key) {
            image = cached
            return
        }
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 320, height: 180),
            scale: 1,
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            DispatchQueue.main.async {
                if let ns = rep?.nsImage {
                    Self.cache.setObject(ns, forKey: key)
                    image = ns
                } else {
                    image = NSWorkspace.shared.icon(forFile: url.path)
                }
            }
        }
    }
}
