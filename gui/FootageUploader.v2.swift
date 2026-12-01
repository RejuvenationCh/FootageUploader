import SwiftUI
import AppKit
import Foundation

// ---------------------------------------------------------------------------
// Paths and helpers
// ---------------------------------------------------------------------------

private let base = URL(fileURLWithPath:
    "/Users/rejuvenation/Data C (General)/Projects/Personal/FootageUploader")
private let guiStateURL = base.appendingPathComponent("gui_state.json")
private let configURL = base.appendingPathComponent("config.json")
private let wizardStateURL = base.appendingPathComponent("wizard_state.json")
private let stateURL = base.appendingPathComponent("state.json")
private let rclonePath = base.appendingPathComponent("bin/rclone").path
private let rcloneConfigPath = base.appendingPathComponent("rclone.conf").path

private let pythonPath: String = {
    let candidates = [
        "/opt/homebrew/bin/python3",
        "/usr/local/bin/python3",
        "/usr/bin/python3"
    ]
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
    let url = URL(fileURLWithPath: path)
    let name = url.lastPathComponent
    return name.isEmpty ? path : name
}

struct SavedGUI {
    var source: String = ""
    var destination: String = ""
    var batchGB: Double = 9.0
    var keepStructure: Bool = false
}

func loadGUISettings() -> SavedGUI {
    var s = SavedGUI()

    if let gui = readJSON(guiStateURL) {
        s.source = gui["source"] as? String ?? ""
        s.destination = gui["destination"] as? String ?? ""
        s.batchGB = (gui["batchGB"] as? NSNumber)?.doubleValue ?? 9.0
        s.keepStructure = gui["keepStructure"] as? Bool ?? false
    }

    if s.source.isEmpty, let wizard = readJSON(wizardStateURL),
       let last = wizard["last"] as? [String: Any] {
        s.source = last["source"] as? String ?? ""
        if s.destination.isEmpty {
            let rp = last["remote_path"] as? String ?? ""
            if !rp.isEmpty { s.destination = "gdrive:" + rp }
        }
        if let g = (last["batch_gb"] as? NSNumber)?.doubleValue { s.batchGB = g }
    }

    if s.destination.isEmpty, let cfg = readJSON(configURL) {
        let remote = cfg["remote"] as? String ?? "gdrive"
        let rp = cfg["remote_path"] as? String ?? ""
        if !rp.isEmpty { s.destination = "\(remote):\(rp)" }
    }

    if !s.keepStructure, let cfg = readJSON(configURL) {
        s.keepStructure = cfg["keep_structure"] as? Bool ?? false
    }

    return s
}

func saveGUISettings(_ s: SavedGUI) {
    writeJSON([
        "source": s.source,
        "destination": s.destination,
        "batchGB": s.batchGB,
        "keepStructure": s.keepStructure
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
    let remotePath: String
    let files: Int
    let bytes: Double
}

struct LedgerInfo {
    let source: String
    let verified: Int
    let total: Int
}

func loadHistory() -> [RunRecord] {
    guard let w = readJSON(wizardStateURL),
          let arr = w["history"] as? [[String: Any]]
    else { return [] }
    let records: [RunRecord] = arr.reversed().compactMap { d in
        guard let when = d["when"] as? String else { return nil }
        let source = d["source"] as? String ?? ""
        let rp = d["remote_path"] as? String ?? ""
        let files = (d["clips"] as? NSNumber)?.intValue ?? 0
        let bytes = (d["bytes"] as? NSNumber)?.doubleValue ?? 0
        return RunRecord(when: when, source: source, remotePath: rp, files: files, bytes: bytes)
    }
    return records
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

final class DriveBrowser: ObservableObject {
    @Published var path: String = ""
    @Published var entries: [String] = []
    @Published var loading: Bool = false
    @Published var error: String = ""
    let remote: String

    init(remote: String) {
        self.remote = remote
        load("")
    }

    func load(_ newPath: String) {
        path = newPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        loading = true
        error = ""
        entries = []
        let spec = "\(remote):\(path)"
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: rclonePath)
            p.arguments = ["lsjson", spec, "--config", rcloneConfigPath,
                           "--dirs-only", "--no-mimetype", "--no-modtime"]
            let out = Pipe()
            let err = Pipe()
            p.standardOutput = out
            p.standardError = err
            do {
                try p.run()
            } catch {
                DispatchQueue.main.async {
                    self.loading = false
                    self.error = error.localizedDescription
                }
                return
            }
            p.waitUntilExit()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(),
                                 encoding: .utf8) ?? ""
            if p.terminationStatus != 0 {
                DispatchQueue.main.async {
                    self.loading = false
                    self.error = errText.isEmpty ? "Could not list Drive folders" : String(errText.prefix(220))
                }
                return
            }
            var names: [String] = []
            if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                names = arr.compactMap { item in
                    (item["IsDir"] as? Bool) == true ? (item["Name"] as? String) : nil
                }.sorted()
            }
            DispatchQueue.main.async {
                self.entries = names
                self.loading = false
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
}

// ---------------------------------------------------------------------------
// Backend runner
// ---------------------------------------------------------------------------

enum RunMode { case prepare, upload, resume }

final class Runner: ObservableObject {
    @Published var log: String = ""
    @Published var status: String = "Ready"
    @Published var running: Bool = false
    @Published var prepared: Bool = false
    @Published var progress: Double = 0

    private var process: Process?
    private var pipe: Pipe?
    private var mode: RunMode = .prepare
    private var activity: NSObjectProtocol?
    private var lineBuffer: String = ""

    deinit { endActivity() }

    func prepare(source: String, destination: String, batchGB: Double, keepStructure: Bool = false) {
        guard !running else { return }
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else {
            status = "Choose the footage folder first"
            return
        }
        let dest = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        let wizard = base.appendingPathComponent("wizard.py").path
        var args = [wizard, "--source", source, "--batch-gb", String(format: "%.1f", batchGB),
                    "--no-launch", "--yes"]
        if !dest.isEmpty { args += ["--remote-path", dest] }
        if keepStructure { args.append("--keep-structure") }
        start(args: args, mode: .prepare)
    }

    func resume(source: String, destination: String, keepStructure: Bool = false) {
        guard !running else { return }
        let wizard = base.appendingPathComponent("wizard.py").path
        var args = [wizard, "--source", source, "--no-launch", "--yes"]
        let dest = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dest.isEmpty { args += ["--remote-path", dest] }
        if keepStructure { args.append("--keep-structure") }
        start(args: args, mode: .resume)
    }

    func upload() {
        guard !running else { return }
        let script = base.appendingPathComponent("uploader.py").path
        start(args: [script, "--headless", "--start"], mode: .upload)
    }

    func stop() {
        guard running, let p = process else { return }
        status = "Stopping…"
        p.terminate()
    }

    private func start(args: [String], mode: RunMode) {
        guard !running else { return }
        self.mode = mode
        running = true
        log = ""
        lineBuffer = ""
        progress = 0
        switch mode {
        case .prepare: status = "Preparing batches…"
        case .upload: status = "Uploading…"
        case .resume: status = "Preparing to resume…"
        }
        if mode == .upload {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .userInitiated],
                reason: "Uploading footage to Google Drive")
        }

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
            running = false
            status = "Could not start Python: \(error.localizedDescription)"
            pipe.fileHandleForReading.readabilityHandler = nil
            endActivity()
        }
    }

    private func append(_ text: String) {
        log += text
        if log.count > 240_000 {
            log = String(log.suffix(180_000))
        }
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
        if trimmed.hasPrefix("✓ Ready") { status = "Batches ready — press Start upload" }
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
        progress = min(1.0, max(0.0, done / total))
    }

    private func finished(_ code: Int32) {
        running = false
        process = nil
        pipe?.fileHandleForReading.readabilityHandler = nil
        pipe = nil
        endActivity()

        switch mode {
        case .prepare:
            if code == 0 {
                prepared = true
                status = "Batches ready — press Start upload"
            } else {
                status = "Prepare failed (exit \(code)) — see the log"
            }
        case .resume:
            if code == 0 {
                prepared = true
                status = "Resuming upload…"
                upload()
            } else {
                status = "Could not prepare the old run (exit \(code)) — see the log"
            }
        case .upload:
            if code == 0 && allBatchesVerified() {
                progress = 1.0
                status = "All done — every file verified on Drive"
            } else if code == 0 {
                status = "Uploader finished — check the log"
            } else {
                status = "Uploader stopped (exit \(code)) — see the log"
            }
        }
    }

    private func endActivity() {
        if let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }
}

// ---------------------------------------------------------------------------
// Drive browser sheet
// ---------------------------------------------------------------------------

struct DriveBrowserView: View {
    @ObservedObject var browser: DriveBrowser
    @Binding var destination: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button {
                    browser.up()
                } label: {
                    Label("Up", systemImage: "arrow.up")
                }
                .disabled(browser.path.isEmpty)
                Text("\(browser.remote):/\(browser.path)")
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Button {
                    browser.load(browser.path)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            if browser.loading {
                HStack { ProgressView(); Text("Listing Drive…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if !browser.error.isEmpty {
                Text(browser.error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
            } else {
                List(browser.entries, id: \.self) { name in
                    Button {
                        browser.open(name)
                    } label: {
                        Label(name, systemImage: "folder")
                    }
                    .buttonStyle(.plain)
                }
                .frame(minHeight: 240)
            }
            HStack {
                Text("Pick the folder the clips should land in.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        .frame(width: 560, height: 440)
    }
}

// ---------------------------------------------------------------------------
// Main window
// ---------------------------------------------------------------------------

struct ContentView: View {
    @StateObject private var runner = Runner()
    @StateObject private var browser = DriveBrowser(remote: "gdrive")
    @State private var source: String
    @State private var destination: String
    @State private var batchGB: Double
    @State private var keepStructure: Bool
    @State private var showHelp = false
    @State private var showDriveBrowser = false
    @State private var history: [RunRecord] = []
    @State private var ledger: LedgerInfo?

    init() {
        let s = loadGUISettings()
        _source = State(initialValue: s.source)
        _destination = State(initialValue: s.destination)
        _batchGB = State(initialValue: s.batchGB)
        _keepStructure = State(initialValue: s.keepStructure)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            sourceBox
            destinationBox
            batchBox
            controls
            progressBox
            historyBox
            logBox
        }
        .padding(20)
        .frame(minWidth: 860, minHeight: 760)
        .onChange(of: source) { _ in persist() }
        .onChange(of: destination) { _ in persist() }
        .onChange(of: batchGB) { _ in persist() }
        .onChange(of: keepStructure) { _ in persist() }
        .onChange(of: runner.running) { running in
            if !running { refreshHistory() }
        }
        .onAppear { refreshHistory() }
        .sheet(isPresented: $showDriveBrowser) {
            DriveBrowserView(browser: browser, destination: $destination)
        }
        .alert("How this works", isPresented: $showHelp) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("1. Choose the folder with this event's files.\n" +
                 "2. Press Prepare — files are moved into 5–10 GB Batch folders, " +
                 "config.json is updated and the run is remembered.\n" +
                 "3. Press Start upload — progress appears here and the Mac stays awake.\n\n" +
                 "Use Browse Drive… to pick the destination folder visually. " +
                 "History lists previous runs and lets you resume an unfinished one. " +
                 "Nothing is compressed, renamed or deleted.")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Footage → Google Drive")
                    .font(.system(size: 23, weight: .bold))
                Text("Batch, upload and verify any file type. Nothing is compressed.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                showHelp = true
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 20))
            }
            .buttonStyle(.plain)
            .help("How this works")
        }
    }

    private var sourceBox: some View {
        GroupBox(label: Text("1 · Footage folder").bold()) {
            HStack(spacing: 10) {
                TextField("Choose the folder with this event's files", text: $source)
                    .textFieldStyle(.roundedBorder)
                Button("Choose…") { chooseFolder() }
                Button("Reveal") {
                    if !source.isEmpty {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: source)])
                    }
                }
                .disabled(source.isEmpty)
            }
            .padding(.top, 4)
        }
    }

    private var destinationBox: some View {
        GroupBox(label: Text("2 · Drive destination").bold()) {
            HStack(spacing: 10) {
                TextField("gdrive:UC/2026/Event/Dokum/Videos", text: $destination)
                    .textFieldStyle(.roundedBorder)
                Button {
                    browser.load(browser.path)
                    showDriveBrowser = true
                } label: {
                    Label("Browse Drive…", systemImage: "folder")
                }
                Button("Open Drive") {
                    if let url = URL(string: "https://drive.google.com/drive/my-drive") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            .padding(.top, 4)
            Text("Browse Drive… lists your Drive folders and fills this path. Batch folders never appear on Drive.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
    }

    private var batchBox: some View {
        GroupBox(label: Text("3 · Batch size").bold()) {
            HStack(spacing: 14) {
                Slider(value: $batchGB, in: 5...10, step: 0.5)
                Text(String(format: "%.1f GB", batchGB))
                    .monospacedDigit()
                    .frame(width: 64, alignment: .trailing)
                Stepper("", value: $batchGB, in: 5...10, step: 0.5)
                    .labelsHidden()
            }
            .padding(.top, 4)
            Toggle("Preserve the source folder structure on Drive", isOn: $keepStructure)
                .padding(.top, 6)
            Text("Off: files land flat. On: subfolders are recreated under the destination and verified by relative path.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                persist()
                runner.prepare(source: source, destination: destination, batchGB: batchGB,
                               keepStructure: keepStructure)
            } label: {
                Label("Prepare batches", systemImage: "square.stack.3d.up")
            }
            .buttonStyle(.borderedProminent)
            .disabled(runner.running || source.isEmpty)

            Button {
                persist()
                runner.upload()
            } label: {
                Label("Start upload", systemImage: "arrow.up.circle")
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(runner.running || !runner.prepared)

            Button {
                runner.stop()
            } label: {
                Label("Stop", systemImage: "stop.circle")
            }
            .disabled(!runner.running)

            Spacer()

            Text(runner.status)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 360, alignment: .trailing)
        }
    }

    private var progressBox: some View {
        HStack(spacing: 12) {
            ProgressView(value: runner.progress)
            Text(String(format: "%.0f%%", runner.progress * 100))
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
    }

    private var historyBox: some View {
        GroupBox(label: HStack {
            Text("History & resume").bold()
            Spacer()
            Button {
                refreshHistory()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .help("Refresh history")
        }) {
            VStack(alignment: .leading, spacing: 6) {
                if let l = ledger, l.verified < l.total {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.orange)
                        Text("Unfinished: \(l.verified)/\(l.total) batches verified · \(shortPath(l.source))")
                            .lineLimit(1)
                        Spacer()
                        Button("Resume") {
                            resume(source: l.source, destination: destination)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                ForEach(history.prefix(4)) { run in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(shortPath(run.source)).lineLimit(1)
                            Text("\(run.when) · \(run.files) files · \(run.remotePath)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("Resume") {
                            resume(source: run.source, destination: "gdrive:" + run.remotePath)
                        }
                    }
                }
                if history.isEmpty && (ledger?.verified ?? 0) >= (ledger?.total ?? 0) {
                    Text("No previous runs yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)
        }
    }

    private var logBox: some View {
        GroupBox(label: Text("Log").bold()) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(runner.log.isEmpty ? "Ready. Choose a folder, then press Prepare batches." : runner.log)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .id("bottom")
                }
                .frame(minHeight: 150)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .onChange(of: runner.log) { _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .padding(.top, 4)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Use this folder"
        panel.message = "Choose the folder containing this event's files"
        if panel.runModal() == .OK, let url = panel.url {
            source = url.path
        }
    }

    private func resume(source: String, destination: String) {
        self.source = source
        self.destination = destination
        persist()
        runner.resume(source: source, destination: destination, keepStructure: keepStructure)
    }

    private func refreshHistory() {
        history = loadHistory()
        ledger = loadLedger()
    }

    private func persist() {
        saveGUISettings(SavedGUI(source: source, destination: destination,
                                 batchGB: batchGB, keepStructure: keepStructure))
    }
}

// ---------------------------------------------------------------------------
// App
// ---------------------------------------------------------------------------

@main
struct FootageUploaderApp: App {
    var body: some Scene {
        WindowGroup("Footage Uploader") {
            ContentView()
        }
        .windowResizability(.contentMinSize)
    }
}
