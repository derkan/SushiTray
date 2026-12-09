import Foundation

enum ModelsClient {
    enum LoadState: String {
        case loading, ready, evicting, error, unloaded

        var action: Action? {
            switch self {
            case .ready: return .unload
            case .unloaded, .error: return .load
            case .loading, .evicting: return nil
            }
        }
    }

    enum Action: String {
        case load, unload
    }

    static func loadState(models: [SushiModel], preferredID: String?) -> LoadState {
        if let preferredID, let selected = models.first(where: { $0.id == preferredID }) {
            return state(of: selected)
        }
        if models.contains(where: { $0.state == "loading" }) { return .loading }
        if models.contains(where: { $0.state == "ready" || $0.loaded == true }) { return .ready }
        if models.contains(where: { $0.state == "error" }) { return .error }
        return .unloaded
    }

    static func state(of model: SushiModel) -> LoadState {
        if let state = model.state, let known = LoadState(rawValue: state) { return known }
        return model.loaded == true ? .ready : .unloaded
    }

    enum Source: Equatable {
        case api
        case cache
        case disk
    }

    struct Result {
        var models: [SushiModel]
        var source: Source
        var errorMessage: String?
    }

    private struct OpenAIModelsResponse: Decodable {
        struct Item: Decodable {
            var id: String
            var loaded: Bool?
            var state: String?
            var bytes_on_disk: UInt64?
            struct Meta: Decodable { var pack_update: SushiModel.PackUpdate? }
            var meta: Meta?
        }

        var data: [Item]
    }

    private struct ActionBody: Encodable {
        var model: String
    }

    private struct ErrorResponse: Decodable {
        struct Detail: Decodable {
            var message: String
        }
        var error: Detail
    }

    private struct ActionError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static func perform(
        _ action: Action,
        modelID: String,
        connection: ServeCommandParser.Connection,
        session: URLSession = .shared
    ) async throws {
        guard let url = connection.url(path: "/v1/\(action.rawValue)-model"),
              let origin = connection.url(path: "") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 30 * 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        request.httpBody = try JSONEncoder().encode(ActionBody(model: modelID))
        authorize(&request, connection: connection)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            let detail = try? JSONDecoder().decode(ErrorResponse.self, from: data)
            throw ActionError(message: detail?.error.message ?? "Sushi returned HTTP \(http.statusCode).")
        }
    }

    /// Fetch models: API when running, else cache, else disk.
    static func resolve(
        isRunning: Bool,
        connection: ServeCommandParser.Connection,
        command: String,
        cached: [SushiModel]
    ) async -> Result {
        if isRunning {
            do {
                let models = try await fetchAPI(connection: connection)
                return Result(models: models, source: .api, errorMessage: nil)
            } catch {
                if !cached.isEmpty {
                    return Result(
                        models: cached,
                        source: .cache,
                        errorMessage: "failed to refresh"
                    )
                }
                let disk = ModelDiscovery.scanDisk(command: command)
                return Result(
                    models: disk,
                    source: .disk,
                    errorMessage: "failed to refresh"
                )
            }
        }

        if !cached.isEmpty {
            return Result(models: cached, source: .cache, errorMessage: nil)
        }

        let disk = ModelDiscovery.scanDisk(command: command)
        return Result(models: disk, source: .disk, errorMessage: nil)
    }

    static func fetchAPI(connection: ServeCommandParser.Connection, session: URLSession = .shared) async throws -> [SushiModel] {
        guard let url = connection.url(path: "/v1/models") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "GET"
        authorize(&request, connection: connection)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let decoded = try JSONDecoder().decode(OpenAIModelsResponse.self, from: data)
        return decoded.data.map {
            SushiModel(
                id: $0.id,
                loaded: $0.loaded,
                state: $0.state,
                bytesOnDisk: $0.bytes_on_disk,
                packUpdate: $0.meta?.pack_update
            )
        }
    }

    /// A pack download from `/v1/downloads` (the web Models ▸ Available queue).
    struct PackDownload: Decodable, Equatable {
        var repo: String
        var phase: String
        var done_bytes: UInt64?
        var total_bytes: UInt64?

        var isActive: Bool { !["done", "failed", "cancelled"].contains(phase) }
        var fraction: Double? {
            guard let total = total_bytes, total > 0 else { return nil }
            return min(1, Double(done_bytes ?? 0) / Double(total))
        }
    }

    private struct DownloadsResponse: Decodable { var jobs: [PackDownload] }
    private struct DownloadBody: Encodable { var repo: String }

    /// Download jobs; `background=1` reuses the server's catalog instead of asking Hugging Face.
    static func fetchDownloads(connection: ServeCommandParser.Connection, session: URLSession = .shared) async throws -> [PackDownload] {
        guard let url = connection.url(path: "/v1/downloads")
            .flatMap({ URL(string: $0.absoluteString + "?background=1") }) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 5)
        authorize(&request, connection: connection)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(DownloadsResponse.self, from: data).jobs
    }

    /// Start (or resume) a pack download; for an installed pack this is the web "Update".
    static func startDownload(repo: String, connection: ServeCommandParser.Connection, session: URLSession = .shared) async throws {
        guard let url = connection.url(path: "/v1/downloads"),
              let origin = connection.url(path: "") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        request.httpBody = try JSONEncoder().encode(DownloadBody(repo: repo))
        authorize(&request, connection: connection)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            let detail = try? JSONDecoder().decode(ErrorResponse.self, from: data)
            throw ActionError(message: detail?.error.message ?? "Sushi returned HTTP \(http.statusCode).")
        }
    }

    private static func authorize(_ request: inout URLRequest, connection: ServeCommandParser.Connection) {
        if let key = connection.apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }
}
