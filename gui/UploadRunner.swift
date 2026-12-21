import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import Darwin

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
    private var statusParseInFlight = false
    private var lastStatusModDate: Date?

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
        guard !statusParseInFlight else { return }
        statusParseInFlight = true
        let url = statusURL
        let prevMod = lastStatusModDate
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let mod = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
            if let mod, let prevMod, mod == prevMod {
                DispatchQueue.main.async { self?.statusParseInFlight = false }
                return
            }
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = obj["batches"] as? [[String: Any]] else {
                DispatchQueue.main.async { self?.statusParseInFlight = false }
                return
            }
            let parsedRows: [BatchRow] = arr.compactMap { d in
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
            let p = obj["phase"] as? String
            let smsg = obj["status_msg"] as? String
            let durl = obj["dest_url"] as? String
            let overall = obj["overall"] as? [String: Any]
            let spd = (overall?["speed"] as? NSNumber)?.doubleValue
            let df = (overall?["done_files"] as? NSNumber)?.intValue
            let tf = (overall?["files"] as? NSNumber)?.intValue
            let fps = (overall?["files_per_sec"] as? NSNumber)?.doubleValue
            let ob = (overall?["bytes"] as? NSNumber)?.int64Value
            let od = (overall?["done"] as? NSNumber)?.int64Value

            DispatchQueue.main.async {
                guard let self else { return }
                self.statusParseInFlight = false
                self.lastStatusModDate = mod
                if let p {
                    self.phase = p
                    self.paused = (p == "paused")
                    if let smsg, !smsg.isEmpty,
                       p == "retrying" || p == "error" || p == "waiting" || p == "watching" || p == "verifying" || p == "done" {
                        self.status = smsg
                    }
                    if p == "verifying", self.queueIndex < self.sourceProgress.count {
                        self.sourceProgress[self.queueIndex].state = "Verifying"
                    }
                }
                if let durl, !durl.isEmpty {
                    self.destURL = durl
                }
                if let spd {
                    self.speedHistory.append(spd)
                    if self.speedHistory.count > 120 { self.speedHistory.removeFirst(self.speedHistory.count - 120) }
                }
                if let df { self.doneFiles = df }
                if let tf { self.totalFiles = tf }
                if let fps { self.filesPerSec = fps }
                if let ob { self.totalBytes = ob }
                if self.running, let ob, ob > 0 {
                    let frac = min(1.0, max(0.0, Double(od ?? 0) / Double(ob)))
                    self.progress = (Double(self.queueIndex) + frac) / Double(max(1, self.queue.count))
                    if self.queueIndex < self.sourceProgress.count {
                        self.sourceProgress[self.queueIndex].fraction = frac
                    }
                }
                self.batchRows = parsedRows
            }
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

