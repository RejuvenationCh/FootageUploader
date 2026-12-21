import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import Darwin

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

