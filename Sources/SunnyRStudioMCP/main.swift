import Foundation
import MCP
import SunnyRStudio

// Sunny*R studio companion server. Runs alongside upstream's `LogicProMCP`
// and holds our own tools, so upstream merges stay conflict-free.

let pluginManager = PluginManagerService()

let pluginManagerTool = Tool(
    name: "logic_plugin_manager",
    title: "Logic Pro Plug-in Manager",
    description: """
    Organize Logic Pro's Plug-in Manager (categories, favorites, hidden plug-ins, nicknames) by editing \
    its database in ~/Music/Audio Music Apps/Databases/Tags. Reads work any time. Writes require Logic \
    Pro to be QUIT (it holds the database in memory), back up the whole folder first, and accept \
    dry_run: true to preview. Changes to more than 25 plug-ins need confirm: true.
    Commands and params:
    - status -> {}
    - list_categories -> {}  (sidebar order + plug-in counts)
    - list_plugins -> { manufacturer?, query?, category?, kind?: effect|instrument|midi_effect|logic_builtin, uncategorized?: Bool, installed?: Bool, favorites?: Bool, hidden?: Bool, limit?: Int (≤500, default 100), offset?: Int }
    - get_plugin -> { plugin: name or id }
    - create_category -> { name, parent? }  (parent makes a subcategory "Parent:Name")
    - rename_category -> { from, to, merge?: Bool }  (subcategories follow)
    - delete_category -> { name, confirm: true }
    - move_category -> { name, before? | after? | position? }
    - reorder_categories -> { order: [names to put first, in order] }
    - assign -> { categories: [String], mode?: add|remove|replace (default add), plugins?: [names or ids], match?: { manufacturer?, query?, category?, kind?, uncategorized?, installed? } }
    - set_favorite -> { enabled: Bool, plugins? | match? }
    - set_hidden -> { enabled: Bool, plugins? | match? }
    - set_nickname -> { plugin, nickname?: String (omit to clear) }
    - list_backups -> {} ; restore_backup -> { backup_id, confirm: true }
    - refresh_names -> {}  (re-scan the Audio Unit registry after installing plug-ins)
    Every write command also takes dry_run?: Bool and confirm?: Bool.
    Plug-in references: an id like "61756678-…" or a name ("Pro-Q 4", "FabFilter: Pro-Q 4", or a nickname).
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(PluginManagerService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Logic Pro Plug-in Manager", readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
)

let trackColors = TrackColorService()

let trackColorsTool = Tool(
    name: "logic_track_colors",
    title: "Logic Pro track colors",
    description: """
    Read and set Logic Pro track (channel strip) colors. Logic stores a color as a palette id 1...120 \
    (the 24 x 5 grid in View > Colors). Colors can be given as an id, "[shade] hue" ("dark teal", \
    "violet"; shades bright/light/medium/dark/deep, default medium), "#RRGGBB" (nearest swatch), \
    "row,col", or {row, column}.
    Commands and params:
    - palette -> {}  (all 120 colors: id, row, column, name, approximate hex)
    - read -> { project: path to .logicx (or its ProjectData), alternative?: Int, query?: name filter }
      Reads the last SAVED state, so it works with Logic closed.
    - set -> { project, strips: [names or object ids], color, alternative?, all_matches?: Bool, dry_run?: Bool }
      Edits the saved project file. The project must NOT be open in Logic. Backs up ProjectData first.
    - auto_color -> { project, rules?: [{ match: [words], color, label? }], dry_run? }  color every strip whose
      name contains a rule's word (first rule wins). Default families: drums red, bass orange, guitar gold,
      keys olive, synth teal, vocals violet, fx/returns dark cobalt, buses dark azure. Project must be closed.
    - set_live -> { color, verify?: Bool, close_palette?: Bool (default true) }
      Colors the tracks currently SELECTED in the running Logic by clicking the palette swatch. Needs the
      screen unlocked and Accessibility permission; moves the mouse for one click. verify: true saves the
      project and reports which strips changed. Select tracks first (e.g. with upstream logic_tracks).
    - list_backups -> {} ; restore_backup -> { backup_id, confirm: true }  (project must be closed)
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(TrackColorService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Logic Pro track colors", readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
)

let keyCommands = KeyCommandService()

let keyCommandsTool = Tool(
    name: "logic_key_commands",
    title: "Logic Pro key commands",
    description: """
    Search Logic Pro's key commands and change their keyboard shortcuts. Names come from a catalog \
    extracted from the installed Logic binary (cached per Logic version, ~1,700 commands); \
    assignments are Logic's active set in its preferences. Writes require Logic Pro to be QUIT \
    (it rewrites key commands on quit), back up the current set first, and take effect on next launch.
    Shortcuts: "⌥⌘R", "opt+cmd+r", "shift+F5", "ctrl+up", "keypad 7", "keypadenter", "digit1", "space".
    Commands and params:
    - status -> {}
    - search -> { query?, group?: window group (e.g. "Global", "Mixer", "Piano Roll"), assigned?: Bool, shortcut?: find what a shortcut does, limit? }
    - get -> { command: name or id }
    - list_assigned -> { group? }
    - conflicts -> {}  (one shortcut on several commands in overlapping windows)
    - assign -> { command, shortcut, replace?: Bool (move it from commands that use it), group?: disambiguate, dry_run? }
    - unassign -> { command, dry_run? }
    - list_presets -> {} ; list_backups -> {} ; restore_backup -> { backup_id, confirm: true }
    - refresh_catalog -> {}  (re-extract after a Logic update; takes ~30 s)
    Some assigned ids have no catalog name (shown as "Unknown command #id").
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(KeyCommandService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Logic Pro key commands", readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
)

let projectInfo = ProjectInfoService()

let projectInfoTool = Tool(
    name: "logic_project_info",
    title: "Logic Pro project info",
    description: """
    Facts from saved Logic projects (no need for Logic to be open). Only trash_unreferenced_audio writes.
    - summary -> { project: .logicx path, alternative? }  tempo, key, time signature, sample rate, \
      Logic version, track strips with colors, plug-in count, missing plug-ins
    - plugins -> { project, alternative?, missing_only?: Bool }  every plug-in instance: name, \
      component (type:subtype:manufacturer), preset, installed on this Mac
    - timeline -> { project, alternative? }  tempo map and markers (all marker sets) with bar positions
    - tracks -> { project, alternative?, stack?: name }  Tracks-area rows in order with track-stack nesting, \
      and each stack with its subtracks
    - find_projects -> { folders?: [paths] (default ~/Music/Logic, ~/Music, ~/Documents, ~/Desktop), \
      query?, include_templates?, limit? }  newest first, with tempo/key/track count
    - hygiene -> { project }  sizes (media, backups, undo), alternatives, audio files nobody references, \
      missing audio, Logic's own unused list
    - trash_unreferenced_audio -> { project, dry_run: true | confirm: true }  project must be closed; Finder Trash
    Reflects the last save of each project.
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(ProjectInfoService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Logic Pro project info", readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)
)

let library = LibraryService()

let libraryTool = Tool(
    name: "logic_library",
    title: "Logic Pro user library",
    description: """
    Your Logic content in ~/Music/Audio Music Apps: patches, channel strip settings (.cst), plug-in \
    presets (Plug-In Settings), project templates, key-command presets, Step Sequencer settings.
    Kinds: patches, channel_strips, plugin_presets, templates, key_command_presets, step_sequencer.
    - overview -> {}  counts per kind
    - list -> { kind, query?, folder?, limit? }
    - inspect -> { path }  plug-ins inside a patch/.cst/template (+ which are not installed), patch channels & sends
    - audit -> { include_templates?: Bool }  presets/patches that use missing plug-ins, preset folders for
      plug-ins not on this Mac, empty preset folders
    - backup -> { kinds?: [kind] }  copy those folders to Application Support/SunnyRStudio/LibraryBackups
    - list_backups -> {}
    - rename -> { path, new_name, dry_run? }  inside the library only, keeps the extension
    - trash -> { paths: [..], confirm: true | dry_run: true }  moves to the Finder Trash (recoverable)
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(LibraryService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Logic Pro user library", readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
)

let settings = SettingsService()

let settingsTool = Tool(
    name: "logic_settings",
    title: "Logic Pro settings",
    description: """
    Logic Pro's app settings (Logic Pro > Settings and other app-wide preferences in com.apple.logic10). \
    Plain values only (on/off, numbers, text); window positions, licensing and key commands are excluded. \
    set requires Logic to be QUIT (it rewrites settings on quit) and snapshots everything first.
    - search -> { query?, limit? }  keys contain words like Metronome, Bounce, Automation, Record, MP3, Export
    - get -> { key }
    - set -> { key, value (same type as current), dry_run? }
    - snapshot -> { label? } ; diff -> { snapshot_id }  learn which key a Settings control changes:
      snapshot, change it in Logic, quit Logic, diff
    - list_snapshots -> {} ; restore_snapshot -> { snapshot_id, confirm: true }
    Meanings come from key names; notes are given where known. Enum-like integers are unverified.
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(SettingsService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Logic Pro settings", readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
)

let automation = AutomationService()

let automationTool = Tool(
    name: "logic_automation",
    title: "Logic Pro track automation",
    description: """
    Read and write track automation in saved Logic projects (format decoded from Logic 13). Writes edit the \
    project file, so the project must NOT be open in Logic; ProjectData is backed up first (restore with \
    logic_track_colors restore_backup). Logic draws the ramps between the points you write.
    - read -> { project, strip?: name or object id }  every lane: parameter number, points (bar, value, dB for volume)
    - write_volume -> { project, strip, points: [{ bar, db }], dry_run? }  replaces that strip's volume automation
      (bar may be fractional, e.g. 9.5; db <= +6; 0 dB = unity)
    - write_raw -> { project, strip, parameter, points: [{ bar, value 0...127 }], dry_run? }  any parameter number
      already seen in read (e.g. pan/sends/plug-in params); value uses Logic's 0-127 automation scale
    - clear -> { project, strip, parameter?: (default 7 = volume), dry_run? }
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(AutomationService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Logic Pro track automation", readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
)

let studioProfile = StudioProfileService(trackColorService: trackColors)

let studioProfileTool = Tool(
    name: "logic_studio_profile",
    title: "Sunny*R Studio Profile",
    description: """
    Read, save, and apply the user's Sunny*R studio profile (~/Library/Application Support/SunnyRStudio/studio-profile.json): \
    project sample-rate/grid defaults, naming & export rules, instrument-family auto-color rules, START26 channel-strip & bus \
    chains, routing conventions, and template map.
    - get -> {}  active profile JSON and whether loaded from disk or built-in default
    - save -> { profile?: StudioProfile JSON, reset_default?: Bool, dry_run?: Bool }  validate and write studio-profile.json
    - check_project -> { project: .logicx path, alternative?: Int, mode?: "song" | "game" }  audit a saved project against \
      profile sample rate, time signature, installed plug-ins, strip colors, and (in game mode) stem-bounce readiness
    - apply_colors -> { project: .logicx path, alternative?: Int, dry_run?: Bool }  apply the profile's color rules offline
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(StudioProfileService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Sunny*R Studio Profile", readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
)

let markers = MarkerService()

let markersTool = Tool(
    name: "logic_markers",
    title: "Logic Pro markers (offline)",
    description: """
    Write named markers on the marker track of a SAVED Logic project (format decoded from Logic 13). Writes edit \
    the project file, so the project must NOT be open in Logic (save and close it first); ProjectData is backed \
    up first (restore with logic_track_colors restore_backup). Bars use the project's main time signature.
    - read -> { project, alternative? }  markers on the marker track (tick, bar, name)
    - write -> { project, markers: [{ bar, name }], mode?: add|replace (default add), dry_run? }  add keeps \
      existing markers and renames one already at the same bar; replace removes all existing markers first
    - every -> { project, to: last bar, from?: 1, step?: 4, name?: "Bar {bar}" ({bar}, {n} = 1-based count), \
      mode?, dry_run? }  e.g. from 1 to 57 step 4 -> markers at bars 1, 5, 9 ... 57
    - delete -> { project, bars: [Number], dry_run? } ; clear -> { project, dry_run? }
    Names are written as plain text (Logic's default marker text style).
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(MarkerService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Logic Pro markers (offline)", readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false)
)

let stacks = TrackStackService()

let stacksTool = Tool(
    name: "logic_stacks",
    title: "Logic Pro track stacks (live)",
    description: """
    Inspect, expand/collapse, and create tracks inside Logic Pro track stacks (Logic 13.0). Guards against \
    Stage Manager off-stage thumbnails (160x180), uses HID clicks at AX frames (restoring cursor and prior app), \
    and renames via inline AXTextField AXValue (never raw keystrokes).
    - list -> { project?: .logicx path, offline_only?: Bool }  visible headers + hidden counts from track-number gaps, \
      plus saved-file stack nesting when project is provided
    - expand -> { stack: name or track number }  HID-clicks the stack's disclosure triangle and verifies expanded
    - collapse -> { stack: name or track number }  HID-clicks the stack's disclosure triangle and verifies collapsed
    - create_in_stack -> { stack: name or number, template_subtrack?: name, name?: new name, restore_collapsed?: Bool } \
      expands stack, selects subtrack, runs Track > Other > New Track With Duplicate Settings, and optionally renames via AXValue
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(TrackStackService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Logic Pro track stacks (live)", readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
)

let stripPlugins = StripPluginService()

let stripPluginsTool = Tool(
    name: "logic_strip_plugins",
    title: "Logic Pro strip plug-ins",
    description: """
    List, insert, remove, and bypass Audio FX plug-ins (built-ins and third-party Audio Units) on a Logic Pro \
    channel strip. Automatically ensures the Mixer is visible and Logic's window is on-stage.
    - list -> { strip: name, project?: .logicx path }  Audio FX slots (offline from saved project if project given, else live Mixer)
    - resolve_menu -> { plugin: name, category?, manufacturer?, format?: "Stereo", menu_path?: [String] }  preview resolved Audio FX menu path
    - insert -> { strip: name, plugin: name, slot?: 1-based Int, category?, manufacturer?, format?: "Stereo", menu_path?: [String] }
    - remove -> { strip: name, slot?: 1-based Int, plugin?: name }  selects "No Plug-in" on that slot
    - bypass -> { strip: name, bypassed: Bool, slot?: 1-based Int, plugin?: name }  toggles bypass only if state differs
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(StripPluginService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Logic Pro strip plug-ins", readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
)

let auxChannels = AuxChannelService()

let auxChannelsTool = Tool(
    name: "logic_aux",
    title: "Logic Pro aux channel strips",
    description: """
    List, create, and safely rename Auxiliary channel strips in Logic Pro's Mixer (ensuring Mixer is visible and \
    on-stage, and renaming via inline AXTextField AXValue with zero raw keystrokes).
    - list -> { project?: .logicx path }  lists aux/bus strips (offline from saved project if project given, else live Mixer)
    - create -> { name?: String, input_bus?: String (e.g. "Bus 21") }  triggers Options > Create New Auxiliary Channel Strip, \
      optionally renames it via AXValue and routes its Bus input
    - rename -> { from: String, to: String }  safely renames an existing Aux strip via AXValue
    """,
    inputSchema: .object([
        "type": "object",
        "properties": .object([
            "command": .object(["type": "string", "enum": .array(AuxChannelService.commands.map { .string($0) })]),
            "params": .object(["type": "object", "description": "Command parameters (see description)."]),
        ]),
        "required": .array(["command"]),
    ]),
    annotations: .init(title: "Logic Pro aux channel strips", readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)
)

let server = Server(
    name: "logic-studio",
    version: "0.9.0",
    capabilities: .init(tools: .init(listChanged: false))
)

await server.withMethodHandler(ListTools.self) { _ in
    ListTools.Result(tools: [
        pluginManagerTool, trackColorsTool, keyCommandsTool, projectInfoTool, libraryTool,
        settingsTool, automationTool, studioProfileTool, markersTool,
        stacksTool, stripPluginsTool, auxChannelsTool,
    ])
}

await server.withMethodHandler(CallTool.self) { params in
    let command = params.arguments?["command"]?.stringValue ?? ""
    let cmdParams = params.arguments?["params"]?.objectValue ?? [:]
    let value: Value
    let isError: Bool
    switch params.name {
    case pluginManagerTool.name:
        (value, isError) = await pluginManager.handle(command, cmdParams)
    case trackColorsTool.name:
        (value, isError) = await trackColors.handle(command, cmdParams)
    case keyCommandsTool.name:
        (value, isError) = await keyCommands.handle(command, cmdParams)
    case projectInfoTool.name:
        (value, isError) = await projectInfo.handle(command, cmdParams)
    case libraryTool.name:
        (value, isError) = await library.handle(command, cmdParams)
    case settingsTool.name:
        (value, isError) = await settings.handle(command, cmdParams)
    case automationTool.name:
        (value, isError) = await automation.handle(command, cmdParams)
    case studioProfileTool.name:
        (value, isError) = await studioProfile.handle(command, cmdParams)
    case markersTool.name:
        (value, isError) = await markers.handle(command, cmdParams)
    case stacksTool.name:
        (value, isError) = await stacks.handle(command, cmdParams)
    case stripPluginsTool.name:
        (value, isError) = await stripPlugins.handle(command, cmdParams)
    case auxChannelsTool.name:
        (value, isError) = await auxChannels.handle(command, cmdParams)
    default:
        return CallTool.Result(content: [.text(text: "Unknown tool \(params.name)", annotations: nil, _meta: nil)], isError: true)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let text = (try? String(decoding: encoder.encode(value), as: UTF8.self)) ?? "\(value)"
    return try CallTool.Result(
        content: [.text(text: text, annotations: nil, _meta: nil)],
        structuredContent: value,
        isError: isError
    )
}

let transport = StdioTransport()
try await server.start(transport: transport)
await server.waitUntilCompleted()
