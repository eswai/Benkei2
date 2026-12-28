import Foundation
import Carbon
import Yams

enum KoyumeishiTab: String, CaseIterable, Identifiable {
    case ui = "UI"
    case er = "ER"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ui: return "UI + 左手"
        case .er: return "ER + 右手"
        }
    }

    var hint: String {
        switch self {
        case .ui: return "UI を押しながら押すキーに割り当てる文字列を設定します"
        case .er: return "ER を押しながら押すキーに割り当てる文字列を設定します"
        }
    }

    var maeKeyNames: [String] {
        switch self {
        case .ui: return ["U", "I"]
        case .er: return ["E", "R"]
        }
    }

    var maeKeyCodes: Set<Int> {
        switch self {
        case .ui: return [kVK_ANSI_U, kVK_ANSI_I]
        case .er: return [kVK_ANSI_E, kVK_ANSI_R]
        }
    }

    /// 5列3行のキー配列
    var rows: [[KoyumeishiKeySlot]] {
        switch self {
        case .ui:
            return [
                [
                    KoyumeishiKeySlot(tab: .ui, keyName: "Q", displayLabel: "Q"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "W", displayLabel: "W"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "E", displayLabel: "E"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "R", displayLabel: "R"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "T", displayLabel: "T")
                ],
                [
                    KoyumeishiKeySlot(tab: .ui, keyName: "A", displayLabel: "A"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "S", displayLabel: "S"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "D", displayLabel: "D"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "F", displayLabel: "F"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "G", displayLabel: "G")
                ],
                [
                    KoyumeishiKeySlot(tab: .ui, keyName: "Z", displayLabel: "Z"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "X", displayLabel: "X"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "C", displayLabel: "C"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "V", displayLabel: "V"),
                    KoyumeishiKeySlot(tab: .ui, keyName: "B", displayLabel: "B")
                ]
            ]
        case .er:
            return [
                [
                    KoyumeishiKeySlot(tab: .er, keyName: "Y", displayLabel: "Y"),
                    KoyumeishiKeySlot(tab: .er, keyName: "U", displayLabel: "U"),
                    KoyumeishiKeySlot(tab: .er, keyName: "I", displayLabel: "I"),
                    KoyumeishiKeySlot(tab: .er, keyName: "O", displayLabel: "O"),
                    KoyumeishiKeySlot(tab: .er, keyName: "P", displayLabel: "P")
                ],
                [
                    KoyumeishiKeySlot(tab: .er, keyName: "H", displayLabel: "H"),
                    KoyumeishiKeySlot(tab: .er, keyName: "J", displayLabel: "J"),
                    KoyumeishiKeySlot(tab: .er, keyName: "K", displayLabel: "K"),
                    KoyumeishiKeySlot(tab: .er, keyName: "L", displayLabel: "L"),
                    KoyumeishiKeySlot(tab: .er, keyName: "Semicolon", displayLabel: ";")
                ],
                [
                    KoyumeishiKeySlot(tab: .er, keyName: "N", displayLabel: "N"),
                    KoyumeishiKeySlot(tab: .er, keyName: "M", displayLabel: "M"),
                    KoyumeishiKeySlot(tab: .er, keyName: "Comma", displayLabel: ","),
                    KoyumeishiKeySlot(tab: .er, keyName: "Period", displayLabel: "."),
                    KoyumeishiKeySlot(tab: .er, keyName: "Slash", displayLabel: "/")
                ]
            ]
        }
    }

    var allSlots: [KoyumeishiKeySlot] {
        rows.flatMap { $0 }
    }
}

struct KoyumeishiKeySlot: Identifiable, Hashable {
    let tab: KoyumeishiTab
    let keyName: String
    let displayLabel: String

    var id: String { "\(tab.rawValue):\(keyName)" }

    var keyCode: Int? {
        NaginataReader.keyCodeMap[keyName]
    }
}

private struct KoyumeishiYAMLRecord: Encodable {
    let mae: [String]
    let douji: [String]
    let output: String
    let type: [[String: String]]
}

final class KoyumeishiStore {
    static let shared = KoyumeishiStore()

    static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Benkei2", isDirectory: true)
            .appendingPathComponent("koyumeishi.yaml")
    }

    let fileURL: URL
    let baseNaginataPath: String?

    private static let allSlots: [KoyumeishiKeySlot] = KoyumeishiTab.allCases.flatMap { $0.allSlots }

    private static let slotLookup: [Set<Int>: [Int: KoyumeishiKeySlot]] = {
        var result: [Set<Int>: [Int: KoyumeishiKeySlot]] = [:]
        for tab in KoyumeishiTab.allCases {
            var map: [Int: KoyumeishiKeySlot] = [:]
            for slot in tab.allSlots {
                if let kc = slot.keyCode {
                    map[kc] = slot
                }
            }
            result[tab.maeKeyCodes] = map
        }
        return result
    }()

    init(
        fileURL: URL = KoyumeishiStore.defaultFileURL,
        baseNaginataPath: String? = Bundle.main.path(forResource: "Naginata", ofType: "yaml")
    ) {
        self.fileURL = fileURL
        self.baseNaginataPath = baseNaginataPath
    }

    static func isKoyumeishiCommand(_ command: NaginataCommand) -> Bool {
        let maeSet = Set(command.mae)
        return maeSet == KoyumeishiTab.ui.maeKeyCodes || maeSet == KoyumeishiTab.er.maeKeyCodes
    }

    static func extractValues(from commands: [NaginataCommand]) -> [KoyumeishiKeySlot: String] {
        var values: [KoyumeishiKeySlot: String] = [:]
        for command in commands {
            let maeSet = Set(command.mae)
            guard command.douji.count == 1,
                  let doujiKeyCode = command.douji.first,
                  let slot = slotLookup[maeSet]?[doujiKeyCode] else {
                continue
            }
            let text = command.type.compactMap { $0["character"] }.joined()
            if !text.isEmpty {
                values[slot] = text
            }
        }
        return values
    }

    /// バンドル同梱の Naginata.yaml から固有名詞の初期値を読み込む
    func loadDefaultValues() -> [KoyumeishiKeySlot: String] {
        guard let path = baseNaginataPath,
              let commands = NaginataReader.readNaginataFile(path: path) else {
            return [:]
        }
        return Self.extractValues(from: commands)
    }

    /// 現在の有効な固有名詞設定を読み込む（koyumeishi.yaml があれば優先、無ければ初期値）
    func loadCurrentValues() -> [KoyumeishiKeySlot: String] {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            if let customCommands = NaginataReader.readNaginataFile(path: fileURL.path) {
                return Self.extractValues(from: customCommands)
            }
            NSLog("Failed to decode koyumeishi.yaml at \(fileURL.path); falling back to Naginata.yaml defaults.")
        }
        return loadDefaultValues()
    }

    /// 固有名詞設定を koyumeishi.yaml に保存する（Naginata.yaml と同一形式）
    func save(values: [KoyumeishiKeySlot: String]) throws {
        var records: [KoyumeishiYAMLRecord] = []
        for slot in Self.allSlots {
            guard let text = values[slot], !text.isEmpty else { continue }
            records.append(
                KoyumeishiYAMLRecord(
                    mae: slot.tab.maeKeyNames,
                    douji: [slot.keyName],
                    output: text,
                    type: [["character": text]]
                )
            )
        }

        let encoder = YAMLEncoder()
        let yamlString = try encoder.encode(records)

        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try yamlString.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    /// koyumeishi.yaml を削除して初期状態（Naginata.yaml）へ戻す
    func resetToDefaults() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }

    /// Naginata.yaml と koyumeishi.yaml をマージしたコマンド一覧を返す
    func loadMergedCommands() -> [NaginataCommand]? {
        guard let path = baseNaginataPath,
              let baseCommands = NaginataReader.readNaginataFile(path: path) else {
            return nil
        }

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return baseCommands
        }

        guard let customCommands = NaginataReader.readNaginataFile(path: fileURL.path) else {
            NSLog("Failed to decode koyumeishi.yaml at \(fileURL.path); using Naginata.yaml defaults.")
            return baseCommands
        }

        let nonKoyumeishiCommands = baseCommands.filter { !Self.isKoyumeishiCommand($0) }
        return nonKoyumeishiCommands + customCommands
    }

    func loadMergedNaginata() -> Naginata? {
        guard let commands = loadMergedCommands() else {
            return nil
        }
        return Naginata(commands: commands)
    }
}
