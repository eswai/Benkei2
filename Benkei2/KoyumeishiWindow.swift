import SwiftUI
import AppKit

final class KoyumeishiViewModel: ObservableObject {
    @Published var selectedTab: KoyumeishiTab = .ui
    @Published var values: [KoyumeishiKeySlot: String] = [:]
    @Published var errorMessage: String?

    private let store: KoyumeishiStore
    private let onReload: () -> Void

    init(
        store: KoyumeishiStore = .shared,
        onReload: @escaping () -> Void = { KeyRemapper.shared.reloadNaginata() }
    ) {
        self.store = store
        self.onReload = onReload
        self.values = store.loadCurrentValues()
    }

    func reloadFromDisk() {
        values = store.loadCurrentValues()
        errorMessage = nil
    }

    func binding(for slot: KoyumeishiKeySlot) -> Binding<String> {
        Binding(
            get: { [weak self] in self?.values[slot] ?? "" },
            set: { [weak self] newValue in
                self?.values[slot] = newValue
                self?.errorMessage = nil
            }
        )
    }

    @discardableResult
    func save() -> Bool {
        do {
            try store.save(values: values)
            onReload()
            errorMessage = nil
            return true
        } catch {
            errorMessage = "設定の保存に失敗しました: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func resetToDefaults() -> Bool {
        do {
            try store.resetToDefaults()
            onReload()
            values = store.loadDefaultValues()
            errorMessage = nil
            return true
        } catch {
            errorMessage = "初期値へのリセットに失敗しました: \(error.localizedDescription)"
            return false
        }
    }
}

struct KoyumeishiView: View {
    @ObservedObject var viewModel: KoyumeishiViewModel
    let onClose: () -> Void

    @State private var showResetConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Picker("", selection: $viewModel.selectedTab) {
                    ForEach(KoyumeishiTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)

                Text(viewModel.selectedTab.hint)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 12) {
                ForEach(Array(viewModel.selectedTab.rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 10) {
                        ForEach(row) { slot in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(slot.displayLabel)
                                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 2)

                                TextField("未設定", text: viewModel.binding(for: slot))
                                    .textFieldStyle(.roundedBorder)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Button("初期値にリセット…", role: .destructive) {
                    showResetConfirmation = true
                }

                Spacer()

                Button("キャンセル") {
                    onClose()
                }
                .keyboardShortcut(.cancelAction)

                Button("保存") {
                    if viewModel.save() {
                        onClose()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640)
        .alert("初期値にリセットしますか？", isPresented: $showResetConfirmation) {
            Button("キャンセル", role: .cancel) {}
            Button("リセット", role: .destructive) {
                _ = viewModel.resetToDefaults()
            }
        } message: {
            Text("カスタマイズした固有名詞（UI・ERの両面）をすべて破棄して、初期設定（Naginata.yaml）の内容に戻します。この操作は取り消せません。")
        }
    }
}

final class KoyumeishiWindowController {
    private var window: NSWindow?
    private let viewModel = KoyumeishiViewModel()

    func show() {
        viewModel.reloadFromDisk()

        if let window = window {
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            NSApp.activate()
            return
        }

        let contentView = KoyumeishiView(viewModel: viewModel) { [weak self] in
            self?.close()
        }
        let hostingController = NSHostingController(rootView: contentView)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "固有名詞の編集"
        window.contentViewController = hostingController
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window

        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate()
    }

    func close() {
        window?.orderOut(nil)
    }
}
