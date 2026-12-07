# Sunny*R production assistant: roadmap (Logic Pro 13.0)

Two MCP servers run side by side:
- `logic-pro` (upstream LogicProMCP): transport, tracks, mixer, plug-in insert/params, MIDI, edit, navigate, project, bounce/export.
- `logic-studio` (ours, `Sources/SunnyRStudio*`): everything below.

Guiding rule: prefer **files on disk** (exact, works with Logic closed or the Mac locked) over **UI driving**
(needs the screen, Accessibility, and is fragile). Each feature says which it uses.

## Done
| Tool | What | How | Verified |
|---|---|---|---|
| `logic_plugin_manager` | categories, favorites, hide, nicknames | Tags database files (Logic quit) | write → Logic sidebar showed the category with its plug-in ✅ |
| `logic_track_colors` | palette, read, set (offline), set_live | ProjectData byte +155 / Colors palette click | offline write re-opened in Logic ✅; set_live clicked + verified ✅ |
| `logic_key_commands` | search, what-does-this-shortcut-do, conflicts, assign/unassign, backups | id→name catalog extracted from Logic.framework; prefs `KeyCommands` (Logic quit) | catalog vs defaults ✅; assigned shortcut opened its window in Logic ✅ |
| `logic_project_info` | summary (tracks + plug-in chains), plug-ins by track, missing plug-ins, tempo map + markers, hygiene (unreferenced/missing audio, backups), find projects | MetaData.plist + ProjectData (AuCU, Envi, EvSq, TxSq) | real projects ✅ |
| `logic_library` | patches, channel strips, presets, templates: list/inspect/audit/backup/rename/trash | ~/Music/Audio Music Apps | your library ✅ |
| `logic_settings` | search/get/set app settings, snapshot + diff to map any Settings control | prefs `com.apple.logic10` (Logic quit) | write survived a Logic launch + quit ✅ |
| `logic_automation` | read lanes (volume in dB), write volume / raw parameter points, clear | ProjectData *Automation MSeq/EvSq | drawn curve decoded ✅; offline write opened in Logic with ramps ✅ |
| `logic_track_colors auto_color` | color strips by name rules (vocals violet, drums red, bass orange, …; reads StudioProfile) | ProjectData +155 | dry run on a real session ✅ |
| `logic_studio_profile` | get/save Sunny*R studio profile JSON (START26 chains, routing, export pattern, family colors), audit projects (`song` / `game` stem-bounce checks), apply profile colors | `~/Library/Application Support/SunnyRStudio/studio-profile.json` + ProjectData | unit tests + `01-first-lightlogicx` audit ✅ |
| `logic_markers` | read/write/every/delete/clear named markers on the marker track (offline, backup first) | ProjectData EvSq 0x16/4 (48-byte 0x12 events) + TxSq 0x20 plain-text records, inserted before UStk | template copy: 15 markers "Bar 1"…"Bar 57" written closed, Logic opened it showing all 15 in the Marker List ✅ (2026-12-06) |
| `logic_project_info tracks` | Tracks-area rows in order with stack nesting; each stack with its subtracks | ProjectData arrange MSeq 0x17/4 → `Trak` rows (Envi index +8, level +14, stack bit 0x40 at +40) | template: Foundation_Ln1 ⊃ Electronic Pop (24 kit pieces), Low_Ln2 ⊃ Bass, Body_Ln3 ⊃ Keys/Synth/Guitar, Lead_Ln4 ⊃ Vocals ✅ (unit test on the saved template) |

## Needs you at the Mac
- Naming automation parameter numbers beyond volume (pan, sends, plug-in params): one more drawn lane each.

## Next (ordered by value / feasibility)
1. ~~Automation writing~~ done for volume (and raw parameters). Next: name pan/send/plug-in parameter
   numbers. Guide notes kept below.
   Guide: modes Read/Touch/Latch/Write (+Trim, Relative); track vs region automation;
   Mix > Convert Automation; Automation Event List (⌃⌘E); Automation Quick Access.
   - Live path: set mode (Latch) on the track + move the parameter via MCU/CoreMIDI (upstream channels)
     during playback/cycle → records real automation. Then read back from ProjectData.
     Tried remotely 2026-11-17: upstream's MCU port was held by another server instance, and the
     menu-only routes (Create Track Automation) need a selection/cycle range drawn in the Tracks area.
   - Offline path: differential save experiment (draw 2 points, save, diff) to learn the event format,
     then write ramps/curves directly. Needs ~5 min with the screen.
2. ~~Track ↔ plug-in mapping~~ done: strip u16 after the name = container + 1.
3. **Settings**: app settings done (logic_settings). Next: add notes for more keys via snapshot/diff
   sessions; project settings live in ProjectData (same differential method).
4. ~~Library management~~ done (logic_library).
5. ~~**Markers**~~ done: offline writing (`logic_markers`). Marker sequence = EvSq class 0x16 index 4
   (header +6 / +10), present even when empty; text ids step by 4 and are shared with every TxSq.
   Still open: tempo-map writing, arrangement markers (EvSq class 0x05, length at +28), time signatures.
6. **Track stacks, live** (findings 2026-12-06, Logic 13.0, not yet a tool):
   - Headers: `AXGroup "Tracks header"` → `AXLayoutItem "Track N “name”"`; a stack row has an `AXDisclosureTriangle`
     (value 0 closed / 1 open). Numbers count hidden rows, so a closed stack at N followed by M hides M−N−1
     descendants. AX gives no indentation; nesting comes from those gaps or from the saved file (`tracks`).
   - AXPress on the triangle returns success and does nothing (also frontmost); so does AXSelectedChildren /
     AXFocused for selection (upstream's "live-verified" select path). A HID click at the AX frame works, but only
     with Logic frontmost and its window on stage (under Stage Manager an off-stage window is a 160×180 thumbnail,
     which is also why background screenshots come out distorted).
   - Track ▸ New Audio Track with a subtrack selected puts the track AFTER the stack, at top level.
     Track ▸ Other ▸ New Track With Duplicate Settings puts it directly below the selected subtrack, INSIDE the
     stack (verified by the closed-stack gap growing 3 → 4); it inherits that subtrack's type and channel strip.
   - Rename: Track ▸ Rename Track did not focus an editor; double-click on the name field opens Logic's editor
     (focused AXTextField, settable). Typing with CGEvent keystrokes is unsafe: when the editor is not open the
     letters are key commands (it fired ⌘D, ⌘E export dialog and ⌘S on the test copy). Set the editor's AXValue
     instead, then confirm, and only after reading back that the focused element IS that editor.
   Plan: `logic_stacks` live tool = list (visible headers + gaps + saved-file nesting), expand/collapse (HID click,
   restore cursor and previous app), create_in_stack (expand, select subtrack by click, Duplicate Settings,
   rename via editor AXValue, verify by collapse gap).
7. **Track organisation**: rename/reorder/hide/track stacks/icons. Upstream does rename/select;
   stacks and icons via menus + key commands (catalog makes any key command addressable).
7. ~~Session hygiene~~ done (project_info hygiene / trash_unreferenced_audio).
8. **Bounce/export recipes**: stems (File > Export > All Tracks as Audio Files), mastering bounce;
   upstream has export plan/run — add presets and naming conventions.
9. ~~Studio profile~~ done (`logic_studio_profile`, persisted at `~/Library/Application Support/SunnyRStudio/studio-profile.json` and read by `auto_color`).

## Logic 13 features worth knowing (from "What's new in Logic Pro 13")
Intelligent assistant (Creator Studio, beta), unified Browser (incl. Splice), Stem Splitter for drum
pieces, Liquid Glass UI, Sidecar Play Surface, Audio Quick Look, Step Sequencer multi-select,
consolidated inspector with region position/length, Mixer track-stack view unlinkable from Tracks.

## Sources
Apple Logic Pro for Mac User Guide 13.0 (support.apple.com/guide/logicpro): key commands, automation
modes, track vs region automation, Automation Event List, AQA, What's new in 13, intelligent assistant.
