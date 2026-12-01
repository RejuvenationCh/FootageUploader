# Graph Report - .  (2026-12-01)

## Corpus Check
- 13 files · ~91,951 words
- Verdict: corpus is large enough that graph structure adds value.

## Summary
- 506 nodes · 1160 edges · 19 communities (11 shown, 8 thin omitted)
- Extraction: 98% EXTRACTED · 2% INFERRED · 0% AMBIGUOUS · INFERRED: 28 edges (avg confidence: 0.87)
- Token cost: 0 input · 0 output

## Community Hubs (Navigation)
- [[_COMMUNITY_Community 0|Community 0]]
- [[_COMMUNITY_Community 1|Community 1]]
- [[_COMMUNITY_Community 2|Community 2]]
- [[_COMMUNITY_Community 3|Community 3]]
- [[_COMMUNITY_Community 4|Community 4]]
- [[_COMMUNITY_Community 5|Community 5]]
- [[_COMMUNITY_Community 6|Community 6]]
- [[_COMMUNITY_Community 7|Community 7]]
- [[_COMMUNITY_Community 8|Community 8]]
- [[_COMMUNITY_Community 9|Community 9]]
- [[_COMMUNITY_Community 10|Community 10]]
- [[_COMMUNITY_Community 11|Community 11]]
- [[_COMMUNITY_Community 12|Community 12]]
- [[_COMMUNITY_Community 13|Community 13]]
- [[_COMMUNITY_Community 14|Community 14]]
- [[_COMMUNITY_Community 15|Community 15]]
- [[_COMMUNITY_Community 16|Community 16]]
- [[_COMMUNITY_Community 17|Community 17]]
- [[_COMMUNITY_Community 18|Community 18]]

## God Nodes (most connected - your core abstractions)
1. `App` - 59 edges
2. `Runner` - 50 edges
3. `ContentView` - 40 edges
4. `run()` - 29 edges
5. `UploaderTestBase` - 16 edges
6. `SourceProgress` - 15 edges
7. `WizardTestBase` - 15 edges
8. `uploader.py` - 14 edges
9. `Footage Uploader.app (SwiftUI GUI)` - 13 edges
10. `DriveBrowser` - 12 edges

## Surprising Connections (you probably didn't know these)
- `FootageUploaderApp` --implements--> `App`  [EXTRACTED]
  gui/FootageUploader.swift → uploader.py
- `OWN_CLIENT_ID.md` --semantically_similar_to--> `Fix Slow Upload / Own OAuth Client ID Guide`  [EXTRACTED] [semantically similar]
  README.md → OWN_CLIENT_ID.md
- `rclone Shared OAuth Quota Exhaustion (202264815644)` --semantically_similar_to--> `rclone Shared OAuth Client (project_number:202264815644)`  [EXTRACTED] [semantically similar]
  README.md → OWN_CLIENT_ID.md
- `bin/rclone (v1.75.2)` --semantically_similar_to--> `Bundled rclone (./bin/rclone)`  [EXTRACTED] [semantically similar]
  README.md → OWN_CLIENT_ID.md
- `rclone.conf` --semantically_similar_to--> `rclone.conf`  [EXTRACTED] [semantically similar]
  README.md → OWN_CLIENT_ID.md

## Import Cycles
- None detected.

## Communities (19 total, 8 thin omitted)

### Community 0 - "Community 0"
Cohesion: 0.06
Nodes (32): datetime, Popen, App, apply_cli_overrides(), clean_logs(), human_bytes(), human_eta(), human_speed() (+24 more)

### Community 1 - "Community 1"
Cohesion: 0.06
Nodes (51): Any, AppKit, Binding, Color, Darwin, Date, Foundation, allBatchesVerified() (+43 more)

### Community 2 - "Community 2"
Cohesion: 0.09
Nodes (53): Path, _cleanup_batches(), format_stats(), load_manifest(), load_undo_map(), main(), Map (batch folder, basename) -> original relative path from the undo script., restore() (+45 more)

### Community 3 - "Community 3"
Cohesion: 0.11
Nodes (19): Bool, Double, findDuplicateNames(), FootageUploaderApp, run, openRcloneInTerminal(), RunMode, prepare (+11 more)

### Community 4 - "Community 4"
Cohesion: 0.07
Nodes (14): make_clip(), TestConfig, TestDrivePath, TestDuplicates, TestExistingLayout, TestManifest, TestMove, TestPlan (+6 more)

### Community 5 - "Community 5"
Cohesion: 0.07
Nodes (45): Google Drive for Desktop Alternative, Drive Owner Account (cbrilianto@student.ciputra.ac.id), Google Drive Web Upload Alternative, Google Cloud Project (rclone-upload), Google Drive API (drive.googleapis.com), Fix Slow Upload / Own OAuth Client ID Guide, OAuth Consent Screen (rclone uploader), Desktop OAuth Client ID (rclone desktop) (+37 more)

### Community 6 - "Community 6"
Cohesion: 0.18
Nodes (16): Prepare Batches, Start Upload, and Stop Action Bar, Footage Uploader macOS Window, Dark-Mode macOS Desktop GUI, Automatic Reuse of Last Drive Destination, Flat Drive Upload Without Batch Subfolders, Background Google Drive Web Window, Footage to Google Drive Header, Monospace Log Output Console (+8 more)

### Community 8 - "Community 8"
Cohesion: 0.12
Nodes (5): TestBandwidthAndSchedule, TestFormatting, TestLogCleanup, TestParallelQueue, TestPublicViewerConfig

### Community 11 - "Community 11"
Cohesion: 0.18
Nodes (12): Upload Options Panel (Bandwidth Limit, MD5 Verification, CSV Report, Auto-Create Subfolder, Duplicate Warnings, Notifications, Scheduled Start), Batch Size Slider and Stepper Control (9.0 GB), Dark-Themed macOS Desktop Window Layout, Step 2 Drive Destination Path Input with Browse Drive and Open Drive Actions, Folder Structure Preservation Checkbox and Simultaneous File Uploads Stepper (2), History and Resume Section with Monospace Activity Log Console, Three-Step Numbered Upload Workflow (Source Folders, Drive Destination, Batching Speed and Options), Grouped Card Hierarchy with Inline Explanations to Reduce Configuration Errors (+4 more)

### Community 13 - "Community 13"
Cohesion: 0.22
Nodes (3): TestReport, TestStatusSnapshot, UploaderTestBase

### Community 15 - "Community 15"
Cohesion: 0.31
Nodes (9): Local Batch Partitioning (~7.7-9.0 GB) with Auto-Advance and 2 Concurrent Transfers, Batch Queue Table (9 Batches, 1,032 Clips, 76.08 GB), Caffeinate Wrapper via Start Upload.command Prevents Mac Sleep During Upload, Flat Google Drive Destination Structure (Clips Placed Directly in Target Folder), TUI Header and Session Summary (MANTAI HALLOWEEN 2026 -> GOOGLE DRIVE), Single-Key Interactive Footer Controls ([space], [a], [n], [v], [r], [o], [q]), Overall Progress Bar and Timestamped Event Log, Paused Initial State Enables Preflight Drive Verification Before Starting Transfers (+1 more)

## Knowledge Gaps
- **32 isolated node(s):** `SwiftUI`, `AppKit`, `Foundation`, `UniformTypeIdentifiers`, `QuickLookThumbnailing` (+27 more)
  These have ≤1 connection - possible missing edges or undocumented components.
- **8 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `App` connect `Community 0` to `Community 3`?**
  _High betweenness centrality (0.377) - this node is a cross-community bridge._
- **Why does `FootageUploaderApp` connect `Community 3` to `Community 0`, `Community 1`?**
  _High betweenness centrality (0.302) - this node is a cross-community bridge._
- **Why does `Runner` connect `Community 3` to `Community 1`?**
  _High betweenness centrality (0.178) - this node is a cross-community bridge._
- **What connects `SwiftUI`, `AppKit`, `Foundation` to the rest of the system?**
  _60 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `Community 0` be split into smaller, more focused modules?**
  _Cohesion score 0.057711950970377936 - nodes in this community are weakly interconnected._
- **Should `Community 1` be split into smaller, more focused modules?**
  _Cohesion score 0.05553923009109609 - nodes in this community are weakly interconnected._
- **Should `Community 2` be split into smaller, more focused modules?**
  _Cohesion score 0.09225589225589226 - nodes in this community are weakly interconnected._