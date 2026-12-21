import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import Darwin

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
    @State private var activeTab: String = "upload"
    @State private var showSettings: Bool = false
    @State private var expandSetupWhileRunning: Bool = false
    @State private var showDedupe = false
    @State private var pinnedDestinations: [String]
    @State private var recentDestinations: [String]
    @State private var resolvingLink = false
    @State private var resolvedDestForURL = ""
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

    private var hasActiveActivity: Bool {
        runner.running || !runner.batchRows.isEmpty || runner.phase == "done" || runner.phase == "error"
    }

    private var currentErrorBanner: String? {
        if let bad = runner.batchRows.first(where: { ($0.status == "error" || $0.status == "local_error") && !$0.msg.isEmpty }) {
            return bad.msg
        }
        if runner.phase == "error" || runner.phase == "retrying" {
            return runner.status.isEmpty ? "Upload encountered an error — see Log" : runner.status
        }
        return nil
    }

    private var activeAdvancedBadges: [String] {
        var tags: [String] = []
        if !bwlimit.trimmingCharacters(in: .whitespaces).isEmpty { tags.append("BW \(bwlimit)") }
        if verifyChecksums { tags.append("MD5") }
        if webJpeg { tags.append("Web JPEGs") }
        if scheduleEnabled { tags.append("Sched \(scheduleAt)") }
        if batchWorkers > 1 { tags.append("\(batchWorkers) parallel batches") }
        if maxFiles > 0 { tags.append("Max \(maxFiles) files") }
        if finishAction != "none" { tags.append("Finish: \(finishAction)") }
        if !skipJunk { tags.append("Include junk") }
        if !publicViewer { tags.append("Private Drive") }
        return tags
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if activeTab == "upload" {
                        if !runner.running || expandSetupWhileRunning {
                            sourceBox
                            destinationBox
                            batchBox
                        } else {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.fill").foregroundStyle(.orange)
                                Text(runner.lastSourceName.isEmpty ? "Uploading" : runner.lastSourceName)
                                    .font(.callout.weight(.medium))
                                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                                Text(destination).font(.callout).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Show setup") { expandSetupWhileRunning = true }
                                    .buttonStyle(.borderless).font(.caption)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.secondary.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        controls
                        if hasActiveActivity {
                            progressBox
                            if runner.batchRows.count > 1 {
                                batchTableView
                            }
                            fileGalleryView
                        }
                    } else if activeTab == "history" {
                        historyBox
                    } else {
                        logBox
                    }
                }
                .padding(20)
            }
        }
        .frame(minWidth: 820, minHeight: 620)
        .onChange(of: sources) { _ in persist() }
        .onChange(of: destination) { val in
            if val.contains("drive.google.com/") && !resolvingLink {
                resolvePastedDriveURL(val)
            } else if val != resolvedDestForURL && !runner.running {
                runner.destURL = ""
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
            if running { expandSetupWhileRunning = false }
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
        .sheet(isPresented: $showSettings) {
            settingsSheet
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
        HStack(spacing: 12) {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(.orange)
            Text("Footage Uploader")
                .font(.system(size: 18, weight: .bold))
            Spacer()
            Picker("View", selection: $activeTab) {
                Text("Upload").tag("upload")
                Text((ledger != nil && (ledger!.verified < ledger!.total)) ? "History •" : "History").tag("history")
                Text(runner.phase == "error" ? "Log •" : "Log").tag("log")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
            Button { showSettings = true } label: {
                Image(systemName: "gearshape").font(.system(size: 16))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(",", modifiers: .command)
            .help("Settings (⌘,)")
            Button { showHelp = true } label: { Image(systemName: "questionmark.circle").font(.system(size: 16)) }
                .buttonStyle(.plain)
                .help("How this works")
        }
    }

    private var settingsSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Upload Settings").font(.headline)
            Form {
                Section("Transfer & Verification") {
                    HStack(spacing: 10) {
                        Text("Bandwidth limit")
                        TextField("unlimited — e.g. 20M", text: $bwlimit)
                            .textFieldStyle(.roundedBorder).frame(width: 150)
                    }
                    Stepper("Parallel batches: \(batchWorkers)", value: $batchWorkers, in: 1...4)
                    Stepper("Max files per batch: \(maxFiles == 0 ? "no limit" : "\(maxFiles)")",
                            value: $maxFiles, in: 0...5000, step: 50)
                    Toggle("Skip camera & OS junk (.THM, .LRV, .xmp, Thumbs.db)", isOn: $skipJunk)
                    Toggle("Public Drive link (anyone with link can preview)", isOn: $publicViewer)
                    Toggle("Upload web-sized JPEG copies (2048px via macOS sips)", isOn: $webJpeg)
                    Toggle("Verify MD5 checksums after upload (slower)", isOn: $verifyChecksums)
                    Toggle("Write per-file CSV report in reports/", isOn: $reportEnabled)
                }
                Section("Automation & Safety") {
                    Toggle("Auto-create Drive subfolder per source", isOn: $autoSubfolder)
                    Toggle("Warn on duplicate filenames across sources", isOn: $detectDuplicates)
                    Toggle("Desktop notifications on finish/error", isOn: $notifications)
                    if !noMove {
                        Toggle("Restore original folders after upload", isOn: $restoreAfterUpload)
                    }
                    Picker("When queue finishes", selection: $finishAction) {
                        Text("Do nothing").tag("none")
                        Text("Sleep the Mac").tag("sleep")
                        Text("Eject the source SSD").tag("eject")
                        Text("Quit the app").tag("quit")
                    }
                    HStack(spacing: 10) {
                        Toggle("Schedule start", isOn: $scheduleEnabled)
                        TextField("01:00", text: $scheduleAt)
                            .textFieldStyle(.roundedBorder).frame(width: 64)
                            .disabled(!scheduleEnabled)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { showSettings = false }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 520, height: 520)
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
                    let resolved = "\(curRemote):\(path)"
                    resolvedDestForURL = resolved
                    destination = resolved
                    if !fid.isEmpty {
                        runner.destURL = "https://drive.google.com/drive/folders/\(fid)"
                    }
                    rememberRecentDestination(destination)
                    runner.status = "Resolved Drive link → \(path)"
                } else if !fid.isEmpty {
                    let resolved = "\(curRemote):id:\(fid)"
                    resolvedDestForURL = resolved
                    destination = resolved
                    runner.destURL = "https://drive.google.com/drive/folders/\(fid)"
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
        GroupBox(label: HStack {
            Text("3 · Options").bold()
            Spacer()
            if runner.running {
                Button("Hide setup") { expandSetupWhileRunning = false }
                    .buttonStyle(.borderless).font(.caption)
            }
            Button { showSettings = true } label: {
                Label("More settings…", systemImage: "slider.horizontal.3").font(.caption)
            }
            .buttonStyle(.borderless)
        }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Picker("Batching", selection: $batchMode) {
                        Text("Single batch").tag("single")
                        Text("Split into N").tag("count")
                        Text("By size (GB)").tag("size")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 290)

                    if batchMode == "count" {
                        Stepper("\(batchCount) batches", value: $batchCount, in: 2...20)
                            .monospacedDigit()
                    } else if batchMode == "size" {
                        Slider(value: $batchGB, in: 0.15...10, step: 0.05).frame(maxWidth: 160)
                        Text(batchGB < 1 ? String(format: "%.2f GB", batchGB) : String(format: "%.1f GB", batchGB))
                            .monospacedDigit().frame(width: 56, alignment: .trailing)
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        Text("Parallel files").font(.callout).foregroundStyle(.secondary)
                        Stepper(value: $transfers, in: 1...16) {
                            Text("\(transfers)").monospacedDigit().frame(width: 22, alignment: .trailing)
                        }
                    }
                }
                .padding(.top, 2)

                HStack(spacing: 16) {
                    Toggle("Zero-move (leave SSD untouched)", isOn: $noMove)
                    Toggle("Keep folder structure", isOn: $keepStructure)
                    if !activeAdvancedBadges.isEmpty {
                        Spacer()
                        Text(activeAdvancedBadges.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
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
            } else if let errText = currentErrorBanner {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.title3)
                    Text(errText)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                    Spacer()
                    Button("View Log") { activeTab = "log" }
                        .controlSize(.small)
                }
                .padding(10)
                .background(Color.red.opacity(0.12))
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
