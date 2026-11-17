# Sunny*R production assistant: roadmap (Logic Pro 13.0)

Two MCP servers run side by side:
- `logic-pro` (upstream LogicProMCP): transport, tracks, mixer, plug-in insert/params, MIDI, edit, navigate, project, bounce/export.
- `logic-studio` (ours, `Sources/SunnyRStudio*`): everything below.

Guiding rule: prefer **files on disk** (exact, works with Logic closed or the Mac locked) over **UI driving**
(needs the screen, Accessibility, and is fragile). Each feature says which it uses.

## Done
| Tool | What | How | Verified |
|---|---|---|---|
| `logic_plugin_manager` | categories, favorites, hide, nicknames | Tags database files (Logic quit) | unit tests; live write test pending |
| `logic_track_colors` | palette, read, set (offline), set_live | ProjectData byte +155 / Colors palette click | offline write re-opened in Logic ✅; set_live not yet run live |
| `logic_key_commands` | search, what-does-this-shortcut-do, conflicts, assign/unassign, backups | id→name catalog extracted from Logic.framework; prefs `KeyCommands` (Logic quit) | catalog vs defaults ✅; live write test pending |
| `logic_project_info` | summary, plug-in inventory + missing plug-ins, find projects | MetaData.plist + ProjectData AuCU | real projects ✅ |

## Next (ordered by value / feasibility)
1. **Automation writing.** Guide: modes Read/Touch/Latch/Write (+Trim, Relative); track vs region automation;
   Mix > Convert Automation; Automation Event List (⌃⌘E); Automation Quick Access.
   - Live path: set mode (Latch) on the track + move the parameter via MCU/CoreMIDI (upstream channels)
     during playback/cycle → records real automation. Then read back from ProjectData.
   - Offline path: differential save experiment (draw 2 points, save, diff) to learn the event format,
     then write ramps/curves directly. Needs ~5 min with the screen.
2. **Track ↔ plug-in mapping.** Link AuCU containers to named strips (one differential save: insert a
   plug-in on a known track) so project_info can say "Vox: Pro-Q 3, Decapitator".
3. **Settings.** Logic > Settings lives in `com.apple.logic10` prefs (opaque key names). Map the useful
   ones by differential reads (toggle in UI, diff prefs), then expose named get/set (Logic quit).
   Project settings live in ProjectData; same differential method.
4. **Library management** (files): user Patches, Channel Strip Settings (`~/Music/Audio Music Apps/Channel
   Strip Settings`), Plug-In Settings presets, Project Templates: list, search, back up, rename, tidy;
   flag presets for plug-ins no longer installed.
5. **Markers / arrangement markers / tempo / key / signature** — upstream covers some navigation;
   writing markers via key commands (Create Marker ⌥', Rename) + Marker List. Offline read from
   ProjectData once the marker record is identified.
6. **Track organisation**: rename/reorder/hide/track stacks/icons. Upstream does rename/select;
   stacks and icons via menus + key commands (catalog makes any key command addressable).
7. **Session hygiene**: missing plug-ins per project (done), unused audio files (MetaData
   `UnusedAudioFiles`), project size, backups (`Project File Backups`), alternatives listing.
8. **Bounce/export recipes**: stems (File > Export > All Tracks as Audio Files), mastering bounce;
   upstream has export plan/run — add presets and naming conventions.
9. **Studio profile**: one JSON describing your preferences (default colors per instrument family,
   naming rules, key-command overrides, favorite plug-in chains) applied by the tools above.

## Logic 13 features worth knowing (from "What's new in Logic Pro 13")
Intelligent assistant (Creator Studio, beta), unified Browser (incl. Splice), Stem Splitter for drum
pieces, Liquid Glass UI, Sidecar Play Surface, Audio Quick Look, Step Sequencer multi-select,
consolidated inspector with region position/length, Mixer track-stack view unlinkable from Tracks.

## Sources
Apple Logic Pro for Mac User Guide 13.0 (support.apple.com/guide/logicpro): key commands, automation
modes, track vs region automation, Automation Event List, AQA, What's new in 13, intelligent assistant.
