import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import Darwin

// ---------------------------------------------------------------------------
// Paths and helpers
// ---------------------------------------------------------------------------

let base: URL = {
    if let env = ProcessInfo.processInfo.environment["FOOTAGE_UPLOADER_BASE"], !env.isEmpty {
        return URL(fileURLWithPath: env)
    }
    if let info = Bundle.main.object(forInfoDictionaryKey: "FootageUploaderBase") as? String, !info.isEmpty {
        return URL(fileURLWithPath: info)
    }
    return URL(fileURLWithPath:
        "/Users/rejuvenation/Data C (General)/Projects/Personal/FootageUploader")
}()

func loadRemotes() -> [String] {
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

func openRcloneInTerminal(_ args: String) {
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

func hasLegacyBatchFolders(_ sources: [String]) -> Bool {
    let fm = FileManager.default
    for src in sources {
        guard let items = try? fm.contentsOfDirectory(atPath: src) else { continue }
        if items.contains(where: { $0.range(of: #"^Batch\s+\d+"#, options: [.regularExpression, .caseInsensitive]) != nil }) {
            return true
        }
    }
    return false
}
let guiStateURL = base.appendingPathComponent("gui_state.json")
let configURL = base.appendingPathComponent("config.json")
let wizardStateURL = base.appendingPathComponent("wizard_state.json")
let stateURL = base.appendingPathComponent("state.json")
let rclonePath = base.appendingPathComponent("bin/rclone").path
let rcloneConfigPath = base.appendingPathComponent("rclone.conf").path

let pythonPath: String = {
    let candidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"
}()

func readJSON(_ url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    return obj
}

func writeJSON(_ obj: [String: Any], to url: URL) {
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

