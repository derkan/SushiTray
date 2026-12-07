import Foundation

/// Per-model overrides saved by Sushi's web settings in `~/.sushi/model-settings.json`,
/// summarised as short badges (e.g. `MTP`, `KV8`, `256k`, `Loop T2`).
enum ModelSettings {
    static let defaultPath = PathExpanding.normalize("~/.sushi/model-settings.json")

    static func load(path: String = defaultPath) -> [String: [String: Any]] {
        guard let data = FileManager.default.contents(atPath: path) else { return [:] }
        return parse(data)
    }

    static func parse(_ data: Data) -> [String: [String: Any]] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var result: [String: [String: Any]] = [:]
        for (key, value) in root where key != "server" {
            if let settings = value as? [String: Any] { result[key] = settings }
        }
        return result
    }

    /// Settings are keyed by pack path; the API reports an ID that is a path suffix (`org/pack` or `pack`).
    static func settings(forModelID id: String, in all: [String: [String: Any]]) -> [String: Any]? {
        if let exact = all[id] { return exact }
        let suffix = "/" + id.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return all.first { $0.key.hasSuffix(suffix) }?.value
    }

    static func badges(_ settings: [String: Any]) -> [String] {
        var badges: [String] = []
        if let mtp = settings["mtp"] as? Bool, mtp { badges.append("MTP") }
        if let kv = settings["kv_quant"] {
            let text = "\(kv)"
            if !text.isEmpty, text != "off", text != "0" { badges.append("KV\(text)") }
        }
        if let ctx = number(settings["ctx_size"]), ctx > 0 { badges.append(contextLabel(Int(ctx))) }
        let loopOn = settings["loop"] as? Bool
        if loopOn != false, let depth = number(settings["loop_depth"]), depth >= 2 {
            var loop = "Loop T\(Int(depth))"
            if let omega = number(settings["loop_cd_omega"]), omega > 0 {
                loop += String(format: " ω%.2g", omega)
            }
            badges.append(loop)
        } else if loopOn == true {
            badges.append("Loop")
        }
        if let vision = settings["vision"] as? Bool, !vision { badges.append("No vision") }
        if let slots = number(settings["max_concurrent"]), slots > 1 { badges.append("×\(Int(slots))") }
        return badges
    }

    static func contextLabel(_ tokens: Int) -> String {
        if tokens >= 1_048_576, tokens % 1_048_576 == 0 { return "\(tokens / 1_048_576)M" }
        if tokens >= 1024 { return "\(Int((Double(tokens) / 1024).rounded()))k" }
        return "\(tokens)"
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let value as NSNumber where CFGetTypeID(value) != CFBooleanGetTypeID():
            return value.doubleValue
        case let value as String:
            return Double(value)
        default:
            return nil
        }
    }
}
