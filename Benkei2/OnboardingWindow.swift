import SwiftUI
import AppKit

final class OnboardingViewModel: ObservableObject {
    @Published var tapState: KeyRemapper.TapState
    @Published var resetFailed: Bool
    @Published var hasScopedPermissionOnly: Bool
    @Published var permissionModel: AccessibilityPermissionModel
    private var observer: NSObjectProtocol?
    private var autoCloseWorkItem: DispatchWorkItem?
    var onAutoClose: (() -> Void)?

    init() {
        self.tapState = KeyRemapper.shared.tapState
        self.resetFailed = KeyRemapper.shared.stalePermissionResetFailed
        self.hasScopedPermissionOnly = KeyRemapper.shared.hasScopedPermissionOnly
        self.permissionModel = KeyRemapper.shared.permissionModel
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
        hasScopedPermissionOnly = KeyRemapper.shared.hasScopedPermissionOnly
        permissionModel = KeyRemapper.shared.permissionModel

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
        .frame(width: 460)
    }

    @ViewBuilder
    private var contentView: some View {
        switch viewModel.tapState {
        case .waitingForPermission, .stopped:
            VStack(alignment: .leading, spacing: 10) {
                if viewModel.permissionModel.requiresManualOnboarding {
                    Text("キー入力を薙刀式に変換するには、システム設定の「プライバシーとセキュリティ」→「\(viewModel.permissionModel.settingsPaneName)」で Benkei2 を許可してください。")
                        .fixedSize(horizontal: false, vertical: true)

                    if viewModel.hasScopedPermissionOnly {
                        Text("現在は一部のアプリのみ許可されています。すべてのアプリで薙刀式を使うには、システム設定で Benkei2 を選択して左下の「−」で削除し、再度「+」から追加して「システム保護を上書き」を選択してください。")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("1. 下の「システム設定を開く」をクリック")
                                .fixedSize(horizontal: false, vertical: true)
                            Text("2. 一覧左下の「+」から Benkei2 を追加（「最近の要求」または「アプリを選択…」）")
                                .fixedSize(horizontal: false, vertical: true)
                            Text("3. 「システム保護を上書き」をクリック")
                                .fixedSize(horizontal: false, vertical: true)
                            Text("4. すべての確認項目で「OK」を押し、「システムとアプリの保護の上書きを許可」をクリックして認証")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.callout)
                    }

                    Text("許可すると自動で有効になります（手動での再起動は不要です）。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if viewModel.resetFailed {
                        Text("アップデート等で古い権限が残っている場合は、システム設定で Benkei2 を選択して「−」で削除してから、「+」で追加し直してください。")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("「\(viewModel.permissionModel.settingsPaneName)」の許可を待っています…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4)
                } else {
                    Text("キー入力を薙刀式に変換するには、システム設定の「プライバシーとセキュリティ」→「\(viewModel.permissionModel.settingsPaneName)」で Benkei2 をオンにしてください。")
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
                        Text("「\(viewModel.permissionModel.settingsPaneName)」の許可を待っています…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4)
                }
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
                if viewModel.permissionModel.requiresManualOnboarding {
                    Text("システム設定の「プライバシーとセキュリティ」→「\(viewModel.permissionModel.settingsPaneName)」で、Benkei2 に「このMac全体とすべてのアプリを制御します」と表示されているか確認してください。古い設定や一部アプリのみの許可が残っている場合は、「権限をリセット」するか一度「−」で削除してから「+」で追加し直し、「システム保護を上書き」を選択してください。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("システム設定の「プライバシーとセキュリティ」→「\(viewModel.permissionModel.settingsPaneName)」に古い Benkei2 の設定が残っている可能性があります。「権限をリセット」で再登録するか、システム設定で Benkei2 を「−」で一度削除してから追加し直してください。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
            window.orderFrontRegardless()
            NSApp.activate()
            return
        }

        let contentView = OnboardingView(viewModel: viewModel) { [weak self] in
            self?.close()
        }
        let hostingController = NSHostingController(rootView: contentView)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 240),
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
        window.orderFrontRegardless()
        NSApp.activate()
    }

    func close() {
        window?.orderOut(nil)
    }
}
