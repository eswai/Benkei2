import SwiftUI
import AppKit

final class OnboardingViewModel: ObservableObject {
    @Published var tapState: KeyRemapper.TapState
    @Published var resetFailed: Bool
    private var observer: NSObjectProtocol?
    private var autoCloseWorkItem: DispatchWorkItem?
    var onAutoClose: (() -> Void)?

    init() {
        self.tapState = KeyRemapper.shared.tapState
        self.resetFailed = KeyRemapper.shared.stalePermissionResetFailed
        observer = NotificationCenter.default.addObserver(
            forName: KeyRemapper.statusChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncState()
        }
    }

    deinit {
        if let observer = observer {
            NotificationCenter.default.removeObserver(observer)
        }
        autoCloseWorkItem?.cancel()
    }

    func syncState() {
        let newState = KeyRemapper.shared.tapState
        let wasRunning = (tapState == .running)
        tapState = newState
        resetFailed = KeyRemapper.shared.stalePermissionResetFailed

        if newState == .running && !wasRunning {
            scheduleAutoClose()
        } else if newState != .running {
            autoCloseWorkItem?.cancel()
            autoCloseWorkItem = nil
        }
    }

    private func scheduleAutoClose() {
        autoCloseWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.onAutoClose?()
        }
        autoCloseWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: workItem)
    }

    func openSettings() {
        KeyRemapper.shared.openAccessibilitySettings()
    }

    func retry() {
        KeyRemapper.shared.retryStart()
    }

    func resetPermissionAndRetry() {
        _ = KeyRemapper.shared.resetPermissionAndRetry()
        syncState()
    }
}

struct OnboardingView: View {
    @ObservedObject var viewModel: OnboardingViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 48, height: 48)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Benkei2 の初期設定")
                        .font(.headline)
                    Text("薙刀式かな入力を有効にするための準備")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            contentView

            HStack {
                Spacer()
                footerButtons
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    @ViewBuilder
    private var contentView: some View {
        switch viewModel.tapState {
        case .waitingForPermission, .stopped:
            VStack(alignment: .leading, spacing: 10) {
                Text("キー入力を薙刀式に変換するには、システム設定の「プライバシーとセキュリティ」→「アクセシビリティ」で Benkei2 をオンにしてください。")
                    .fixedSize(horizontal: false, vertical: true)

                Text("許可すると自動で有効になります（手動での再起動は不要です）。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if viewModel.resetFailed {
                    Text("アップデート等で古い権限が残っている場合は、システム設定で Benkei2 を「−」ボタンで一度削除してから追加し直してください。")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("すでにオンになっているのに動かない場合は、古い設定が残っている可能性があります。「権限をリセット」をお試しください。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("アクセシビリティの許可を待っています…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }

        case .relaunching:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("権限を確認しました。有効化のため Benkei2 を自動で再起動しています…")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)

        case .running:
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("準備完了しました")
                        .font(.headline)
                    Text("このまま薙刀式で入力できます。ウィンドウは自動で閉じます。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 8)

        case .failed:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    Text("キー入力の監視を開始できませんでした")
                        .font(.headline)
                }
                Text("システム設定の「プライバシーとセキュリティ」→「アクセシビリティ」に古い Benkei2 の設定が残っている可能性があります。「権限をリセット」で再登録するか、システム設定で Benkei2 を「−」で一度削除してから追加し直してください。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var footerButtons: some View {
        switch viewModel.tapState {
        case .waitingForPermission, .stopped:
            Button("権限をリセット") {
                viewModel.resetPermissionAndRetry()
            }
            Button("あとで") {
                onClose()
            }
            Button("システム設定を開く") {
                viewModel.openSettings()
            }
            .keyboardShortcut(.defaultAction)

        case .relaunching:
            EmptyView()

        case .running:
            Button("閉じる") {
                onClose()
            }
            .keyboardShortcut(.defaultAction)

        case .failed:
            Button("権限をリセット") {
                viewModel.resetPermissionAndRetry()
            }
            Button("システム設定を開く") {
                viewModel.openSettings()
            }
            Button("再試行") {
                viewModel.retry()
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}

final class OnboardingWindowController {
    private var window: NSWindow?
    private let viewModel = OnboardingViewModel()

    init() {
        viewModel.onAutoClose = { [weak self] in
            self?.close()
        }
    }

    func show() {
        viewModel.syncState()

        if let window = window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentView = OnboardingView(viewModel: viewModel) { [weak self] in
            self?.close()
        }
        let hostingController = NSHostingController(rootView: contentView)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Benkei2 の初期設定"
        window.contentViewController = hostingController
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.orderOut(nil)
    }
}
