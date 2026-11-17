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

let server = Server(
    name: "logic-studio",
    version: "0.1.0",
    capabilities: .init(tools: .init(listChanged: false))
)

await server.withMethodHandler(ListTools.self) { _ in
    ListTools.Result(tools: [pluginManagerTool])
}

await server.withMethodHandler(CallTool.self) { params in
    guard params.name == pluginManagerTool.name else {
        return CallTool.Result(content: [.text(text: "Unknown tool \(params.name)", annotations: nil, _meta: nil)], isError: true)
    }
    let command = params.arguments?["command"]?.stringValue ?? ""
    let cmdParams = params.arguments?["params"]?.objectValue ?? [:]
    let (value, isError) = await pluginManager.handle(command, cmdParams)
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
