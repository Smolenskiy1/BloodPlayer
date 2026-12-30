import Foundation

/// Atomic JSON persistence in Application Support/bloodPlayer/state.json.
actor StatePersistence {
    static let shared = StatePersistence()

    private let fileManager = FileManager.default
    private let stateURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("bloodPlayer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.stateURL = dir.appendingPathComponent("state.json")

        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    func load() -> PersistedAppState {
        guard fileManager.fileExists(atPath: stateURL.path),
              let data = try? Data(contentsOf: stateURL),
              let decoded = try? decoder.decode(PersistedAppState.self, from: data) else {
            return .default
        }
        return decoded
    }

    func save(_ state: PersistedAppState) {
        do {
            let data = try encoder.encode(state)
            let dir = stateURL.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: dir.path) {
                try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let tmpURL = dir.appendingPathComponent("state.json.tmp.\(UUID().uuidString)")
            try data.write(to: tmpURL, options: [.atomic])
            if fileManager.fileExists(atPath: stateURL.path) {
                _ = try fileManager.replaceItemAt(stateURL, withItemAt: tmpURL)
            } else {
                try fileManager.moveItem(at: tmpURL, to: stateURL)
            }
        } catch {
            // Non-fatal persistence failure; never log secrets (tokens live only in Keychain)
        }
    }
}
