# Graph Report - .  (2026-12-01)

## Corpus Check
- 14 files · ~90,731 words
- Verdict: corpus is large enough that graph structure adds value.

## Summary
- 503 nodes · 1169 edges · 19 communities (17 shown, 2 thin omitted)
- Extraction: 98% EXTRACTED · 2% INFERRED · 0% AMBIGUOUS · INFERRED: 28 edges (avg confidence: 0.87)
- Token cost: 0 input · 0 output

## Community Hubs (Navigation)
- [[_COMMUNITY_Core Uploader Engine|Core Uploader Engine]]
- [[_COMMUNITY_Uploader Unit Tests|Uploader Unit Tests]]
- [[_COMMUNITY_Wizard and Restore CLI|Wizard and Restore CLI]]
- [[_COMMUNITY_Drive Auth and Documentation|Drive Auth and Documentation]]
- [[_COMMUNITY_Wizard Unit Tests|Wizard Unit Tests]]
- [[_COMMUNITY_GUI Queue Runner|GUI Queue Runner]]
- [[_COMMUNITY_GUI Batch Views|GUI Batch Views]]
- [[_COMMUNITY_GUI Run Modes|GUI Run Modes]]
- [[_COMMUNITY_Legacy GUI v2|Legacy GUI v2]]
- [[_COMMUNITY_GUI History and Logs|GUI History and Logs]]
- [[_COMMUNITY_GUI Drive Browser|GUI Drive Browser]]
- [[_COMMUNITY_GUI Running Screenshot|GUI Running Screenshot]]
- [[_COMMUNITY_Restore Unit Tests|Restore Unit Tests]]
- [[_COMMUNITY_GUI Options Screenshot|GUI Options Screenshot]]
- [[_COMMUNITY_Terminal TUI Screenshot|Terminal TUI Screenshot]]
- [[_COMMUNITY_GUI Settings Persistence|GUI Settings Persistence]]
- [[_COMMUNITY_GUI Gallery and Files|GUI Gallery and Files]]
- [[_COMMUNITY_GUI Progress and Sparkline|GUI Progress and Sparkline]]
- [[_COMMUNITY_macOS App Build Script|macOS App Build Script]]

## God Nodes (most connected - your core abstractions)
1. `App` - 53 edges
2. `Runner` - 46 edges
3. `ContentView` - 39 edges
4. `run()` - 27 edges
5. `Runner` - 21 edges
6. `UploaderTestBase` - 15 edges
7. `WizardTestBase` - 15 edges
8. `SourceProgress` - 14 edges
9. `ContentView` - 14 edges
10. `uploader.py` - 14 edges

## Surprising Connections (you probably didn't know these)
- `FootageUploaderApp` --implements--> `App`  [EXTRACTED]
  gui/FootageUploader.swift → uploader.py
- `FootageUploaderApp` --implements--> `App`  [EXTRACTED]
  gui/FootageUploader.v2.swift → uploader.py
- `OWN_CLIENT_ID.md` --semantically_similar_to--> `Fix Slow Upload / Own OAuth Client ID Guide`  [EXTRACTED] [semantically similar]
  README.md → OWN_CLIENT_ID.md
- `rclone Shared OAuth Quota Exhaustion (202264815644)` --semantically_similar_to--> `rclone Shared OAuth Client (project_number:202264815644)`  [EXTRACTED] [semantically similar]
  README.md → OWN_CLIENT_ID.md
- `bin/rclone (v1.75.2)` --semantically_similar_to--> `Bundled rclone (./bin/rclone)`  [EXTRACTED] [semantically similar]
  README.md → OWN_CLIENT_ID.md

## Import Cycles
- None detected.

## Communities (19 total, 2 thin omitted)

### Community 0 - "Core Uploader Engine"
Cohesion: 0.07
Nodes (26): datetime, Popen, App, apply_cli_overrides(), clean_logs(), human_bytes(), human_eta(), human_speed() (+18 more)

### Community 1 - "Uploader Unit Tests"
Cohesion: 0.05
Nodes (15): TestBandwidthAndSchedule, TestChecksumVerification, TestCliOverrides, TestControls, TestDestinations, TestDiscovery, TestFormatting, TestLogCleanup (+7 more)

### Community 2 - "Wizard and Restore CLI"
Cohesion: 0.11
Nodes (47): Path, _cleanup_batches(), format_stats(), load_manifest(), load_undo_map(), main(), Map (batch folder, basename) -> original relative path from the undo script., restore() (+39 more)

### Community 3 - "Drive Auth and Documentation"
Cohesion: 0.07
Nodes (45): Google Drive for Desktop Alternative, Drive Owner Account (cbrilianto@student.ciputra.ac.id), Google Drive Web Upload Alternative, Google Cloud Project (rclone-upload), Google Drive API (drive.googleapis.com), Fix Slow Upload / Own OAuth Client ID Guide, OAuth Consent Screen (rclone uploader), Desktop OAuth Client ID (rclone desktop) (+37 more)

### Community 4 - "Wizard Unit Tests"
Cohesion: 0.07
Nodes (14): make_clip(), TestConfig, TestDrivePath, TestDuplicates, TestExistingLayout, TestManifest, TestMove, TestPlan (+6 more)

### Community 5 - "GUI Queue Runner"
Cohesion: 0.13
Nodes (14): Date, findDuplicateNames(), run, nextScheduleDate(), RunMode, prepare, restore, upload (+6 more)

### Community 6 - "GUI Batch Views"
Cohesion: 0.14
Nodes (9): Binding, Color, BatchRow, ContentView, safeFolderName(), Int, NSItemProvider, Set (+1 more)

### Community 7 - "GUI Run Modes"
Cohesion: 0.19
Nodes (9): Bool, allBatchesVerified(), RunMode, prepare, resume, upload, Runner, Int32 (+1 more)

### Community 8 - "Legacy GUI v2"
Cohesion: 0.19
Nodes (13): AppKit, Foundation, ContentView, LedgerInfo, loadGUISettings(), loadHistory(), loadLedger(), readJSON() (+5 more)

### Community 9 - "GUI History and Logs"
Cohesion: 0.17
Nodes (13): Darwin, allBatchesVerified(), FootageUploaderApp, LedgerInfo, loadGUISettings(), loadHistory(), loadLedger(), readJSON() (+5 more)

### Community 10 - "GUI Drive Browser"
Cohesion: 0.16
Nodes (10): DriveBrowser, DriveBrowserView, FileThumbnail, MenuBarLabel, MenuBarView, DriveBrowser, DriveBrowserView, NSImage (+2 more)

### Community 11 - "GUI Running Screenshot"
Cohesion: 0.18
Nodes (16): Prepare Batches, Start Upload, and Stop Action Bar, Footage Uploader macOS Window, Dark-Mode macOS Desktop GUI, Automatic Reuse of Last Drive Destination, Flat Drive Upload Without Batch Subfolders, Background Google Drive Web Window, Footage to Google Drive Header, Monospace Log Output Console (+8 more)

### Community 13 - "GUI Options Screenshot"
Cohesion: 0.18
Nodes (12): Upload Options Panel (Bandwidth Limit, MD5 Verification, CSV Report, Auto-Create Subfolder, Duplicate Warnings, Notifications, Scheduled Start), Batch Size Slider and Stepper Control (9.0 GB), Dark-Themed macOS Desktop Window Layout, Step 2 Drive Destination Path Input with Browse Drive and Open Drive Actions, Folder Structure Preservation Checkbox and Simultaneous File Uploads Stepper (2), History and Resume Section with Monospace Activity Log Console, Three-Step Numbered Upload Workflow (Source Folders, Drive Destination, Batching Speed and Options), Grouped Card Hierarchy with Inline Explanations to Reduce Configuration Errors (+4 more)

### Community 14 - "Terminal TUI Screenshot"
Cohesion: 0.31
Nodes (9): Local Batch Partitioning (~7.7-9.0 GB) with Auto-Advance and 2 Concurrent Transfers, Batch Queue Table (9 Batches, 1,032 Clips, 76.08 GB), Caffeinate Wrapper via Start Upload.command Prevents Mac Sleep During Upload, Flat Google Drive Destination Structure (Clips Placed Directly in Target Folder), TUI Header and Session Summary (MANTAI HALLOWEEN 2026 -> GOOGLE DRIVE), Single-Key Interactive Footer Controls ([space], [a], [n], [v], [r], [o], [q]), Overall Progress Bar and Timestamped Event Log, Paused Initial State Enables Preflight Drive Verification Before Starting Transfers (+1 more)

### Community 15 - "GUI Settings Persistence"
Cohesion: 0.32
Nodes (6): Any, SavedGUI, saveGUISettings(), writeJSON(), writeJSON(), URL

### Community 16 - "GUI Gallery and Files"
Cohesion: 0.38
Nodes (6): GalleryFile, HistoryDeleteTarget, unfinished, UploadFileRow, Identifiable, Int64

### Community 17 - "GUI Progress and Sparkline"
Cohesion: 0.40
Nodes (3): Double, shortBytes(), SpeedSparkline

## Knowledge Gaps
- **32 isolated node(s):** `UniformTypeIdentifiers`, `QuickLookThumbnailing`, `Darwin`, `unfinished`, `prepare` (+27 more)
  These have ≤1 connection - possible missing edges or undocumented components.
- **2 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `App` connect `Core Uploader Engine` to `GUI History and Logs`?**
  _High betweenness centrality (0.401) - this node is a cross-community bridge._
- **Why does `FootageUploaderApp` connect `GUI History and Logs` to `Core Uploader Engine`, `GUI Queue Runner`?**
  _High betweenness centrality (0.254) - this node is a cross-community bridge._
- **Why does `Runner` connect `GUI Queue Runner` to `GUI Batch Views`, `GUI Run Modes`, `GUI History and Logs`, `GUI Drive Browser`, `GUI Progress and Sparkline`?**
  _High betweenness centrality (0.166) - this node is a cross-community bridge._
- **What connects `UniformTypeIdentifiers`, `QuickLookThumbnailing`, `Darwin` to the rest of the system?**
  _53 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `Core Uploader Engine` be split into smaller, more focused modules?**
  _Cohesion score 0.06701754385964913 - nodes in this community are weakly interconnected._
- **Should `Uploader Unit Tests` be split into smaller, more focused modules?**
  _Cohesion score 0.05370843989769821 - nodes in this community are weakly interconnected._
- **Should `Wizard and Restore CLI` be split into smaller, more focused modules?**
  _Cohesion score 0.10714285714285714 - nodes in this community are weakly interconnected._