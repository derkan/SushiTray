import Foundation
import Combine

final class AppConfig: ObservableObject {
    static let shared = AppConfig()

    /// Serving options (context, KV cache, MTP, loop, …) come from Sushi's web settings,
    /// so SushiTray only launches the server and picks the model.
    static let defaultCommand = "sushi serve"

    private let defaults = UserDefaults.standard
    private let commandKey = "serveCommand"
    private let autoStartKey = "autoStartServer"
    private let applyWiredMemoryLimitsKey = "applyWiredMemoryLimits"
    private let preferredTerminalKey = "preferredTerminal"
    private let lastAgentDirectoryKey = "lastAgentWorkingDirectory"
    private let checkForUpdatesKey = "checkForUpdates"
    private let cachedModelsKey = "cachedModels"
    private let legacyCommandProfilesKey = "serveCommandProfiles"
    private let webSettingsMigrationKey = "serveCommandUsesWebSettings"
    private let lastLoadedModelKey = "lastLoadedModel"

    @Published var serveCommand: String {
        didSet { defaults.set(serveCommand, forKey: commandKey) }
    }

    /// When true, start sushi serve on app launch. Default: true.
    @Published var autoStartServer: Bool {
        didSet { defaults.set(autoStartServer, forKey: autoStartKey) }
    }

    @Published var applyWiredMemoryLimits: Bool {
        didSet { defaults.set(applyWiredMemoryLimits, forKey: applyWiredMemoryLimitsKey) }
    }

    /// When true, check sushi + SushiTray versions on launch. Default: true.
    @Published var checkForUpdates: Bool {
        didSet { defaults.set(checkForUpdates, forKey: checkForUpdatesKey) }
    }

    /// Terminal app used for `sushi launch` agents.
    @Published var preferredTerminal: PreferredTerminal {
        didSet { defaults.set(preferredTerminal.rawValue, forKey: preferredTerminalKey) }
    }

    /// Last model seen ready on the server, offered by the card's Load Last Model button.
    @Published var lastLoadedModelID: String? {
        didSet {
            guard lastLoadedModelID != oldValue else { return }
            defaults.set(lastLoadedModelID, forKey: lastLoadedModelKey)
        }
    }

    /// Last directory chosen for an agent launch (panel starting point).
    @Published var lastAgentWorkingDirectory: String? {
        didSet {
            if let lastAgentWorkingDirectory {
                defaults.set(lastAgentWorkingDirectory, forKey: lastAgentDirectoryKey)
            } else {
                defaults.removeObject(forKey: lastAgentDirectoryKey)
            }
        }
    }

    private init() {
        if let saved = defaults.string(forKey: commandKey), !saved.isEmpty {
            let restored = CommandTokenizer.restoringASCIIHyphens(saved)
            serveCommand = defaults.bool(forKey: webSettingsMigrationKey)
                ? restored
                : ServeCommandParser.essentialCommand(from: restored)
        } else {
            serveCommand = Self.defaultCommand
        }
        defaults.set(true, forKey: webSettingsMigrationKey)
        defaults.removeObject(forKey: legacyCommandProfilesKey)
        if defaults.object(forKey: autoStartKey) == nil {
            autoStartServer = true
        } else {
            autoStartServer = defaults.bool(forKey: autoStartKey)
        }
        applyWiredMemoryLimits = defaults.bool(forKey: applyWiredMemoryLimitsKey)
        if defaults.object(forKey: checkForUpdatesKey) == nil {
            checkForUpdates = true
        } else {
            checkForUpdates = defaults.bool(forKey: checkForUpdatesKey)
        }
        if let raw = defaults.string(forKey: preferredTerminalKey),
           let terminal = PreferredTerminal(rawValue: raw)
        {
            preferredTerminal = terminal
        } else {
            preferredTerminal = .default
        }
        lastAgentWorkingDirectory = defaults.string(forKey: lastAgentDirectoryKey)
        lastLoadedModelID = defaults.string(forKey: lastLoadedModelKey)
        defaults.set(serveCommand, forKey: commandKey)
    }

    var logFilePath: String {
        ServeCommandParser.logFilePath(fromCommand: serveCommand)
    }

    var connection: ServeCommandParser.Connection {
        ServeCommandParser.connection(fromCommand: serveCommand)
    }

    func loadCachedModels() -> [SushiModel] {
        guard let data = defaults.data(forKey: cachedModelsKey) else { return [] }
        return (try? JSONDecoder().decode([SushiModel].self, from: data)) ?? []
    }

    func saveCachedModels(_ models: [SushiModel]) {
        if let data = try? JSONEncoder().encode(models) {
            defaults.set(data, forKey: cachedModelsKey)
        }
    }

    func setModel(_ modelPathOrID: String) {
        serveCommand = ServeCommandParser.replacingModel(
            in: serveCommand,
            modelPath: modelPathOrID
        )
    }
}

struct SushiModel: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var loaded: Bool?
    var state: String?
    var bytesOnDisk: UInt64?
    var packUpdate: PackUpdate?

    struct PackUpdate: Codable, Equatable, Hashable {
        var current: String
        var latest: String
        var command: String
        var repo: String?
    }

    var displayName: String { id }

    init(id: String, loaded: Bool? = nil, state: String? = nil, bytesOnDisk: UInt64? = nil, packUpdate: PackUpdate? = nil) {
        self.id = id
        self.loaded = loaded
        self.state = state
        self.bytesOnDisk = bytesOnDisk
        self.packUpdate = packUpdate
    }
}
