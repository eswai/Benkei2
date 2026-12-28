import Cocoa
import Carbon
import AppKit

/// macOS バージョンごとの権限設定 UI・許可フローの違いを表すモデル
enum AccessibilityPermissionModel: Equatable {
    /// macOS 26以前: 「アクセシビリティ」（OS標準ダイアログあり・トグルで許可）
    case legacyAccessibility
    /// macOS 27.0〜27.2: 「デバイスの制御とデータへのアクセス」（OS標準ダイアログあり・トグルで許可）
    case deviceControlAndDataAccess
    /// macOS 27.3以降: 「システムとアプリの保護の上書き」（OS標準ダイアログなし・「+」から手動追加し「システム保護を上書き」を選択）
    case systemAndAppProtectionOverride

    static func forOSVersion(_ version: OperatingSystemVersion) -> Self {
        if version.majorVersion > 27 || (version.majorVersion == 27 && version.minorVersion >= 3) {
            return .systemAndAppProtectionOverride
        } else if version.majorVersion == 27 {
            return .deviceControlAndDataAccess
        } else {
            return .legacyAccessibility
        }
    }

    static var current: Self {
        forOSVersion(ProcessInfo.processInfo.operatingSystemVersion)
    }

    /// システム設定「プライバシーとセキュリティ」内の該当項目名
    var settingsPaneName: String {
        switch self {
        case .legacyAccessibility:
            return "アクセシビリティ"
        case .deviceControlAndDataAccess:
            return "デバイスの制御とデータへのアクセス"
        case .systemAndAppProtectionOverride:
            return "システムとアプリの保護の上書き"
        }
    }

    /// OS 標準の権限要求ダイアログが表示されない（アプリ側の案内と手動追加が必要）かどうか
    var requiresManualOnboarding: Bool {
        self == .systemAndAppProtectionOverride
    }
}

class KeyRemapper {
    enum TapState: Equatable {
        case stopped
        case waitingForPermission
        case running
        case relaunching
        case failed
    }

    static let relaunchArgument = "--relaunch-after-permission"
    static let accessibilitySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    private static let hasBeenTrustedKey = "AccessibilityHasBeenTrustedOnce"
    private static let legacyLaunchDefaultKey = "LaunchAtLoginDefaultApplied"

    static let shared = KeyRemapper()
    static let statusChangedNotification = Notification.Name("KeyRemapperStatusChanged")
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var permissionPollTimer: Timer?
    private var hasPromptedAccessibility = false
    private var hasAttemptedStalePermissionReset = false
    private(set) var stalePermissionResetFailed = false
    /// macOS 27.3以降で「アプリを選択」（一部アプリのみ）で許可されており、Mac全体の制御（システム保護を上書き）が未許可の状態
    private(set) var hasScopedPermissionOnly = false {
        didSet {
            if oldValue != hasScopedPermissionOnly {
                NotificationCenter.default.post(name: KeyRemapper.statusChangedNotification, object: nil)
            }
        }
    }
    private var tapRetryCount = 0
    private static let maxTapRetriesAfterPermission = 3
    var tapRetryDelay: TimeInterval = 0.3
    var settingsRepromptDelay: TimeInterval = 0.5
    var permissionModel: AccessibilityPermissionModel = .current

    /// macOS 27.3 SDK で追加された AXIsProcessTrustedWithOptions 用の定数を実行時に解決する。
    /// 旧 SDK（Xcode 26.x 等）のビルド環境でもコンパイルできるよう、シンボルを dlsym で動的に取得する。
    static func resolveAllApplicationsTrustedOption() -> (key: String, value: String)? {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let keySym = dlsym(rtldDefault, "kAXTrustedCheckOptionTargetBundleIdentifier"),
              let valueSym = dlsym(rtldDefault, "kAXTrustedCheckTargetAllApplications"),
              let key = keySym.assumingMemoryBound(to: Unmanaged<CFString>?.self).pointee?.takeUnretainedValue() as String?,
              let value = valueSym.assumingMemoryBound(to: Unmanaged<CFString>?.self).pointee?.takeUnretainedValue() as String? else {
            return nil
        }
        return (key, value)
    }

    /// テスト用に差し替え可能なシステム依存
    /// macOS 27.3以降では「アプリを選択」だけの部分許可でも AXIsProcessTrusted() が true を返すため、
    /// CGEventTap に必要な全体許可（システム保護を上書き）を明示的に確認する。
    var isAccessibilityTrustedProvider: () -> Bool = {
        if #available(macOS 27.3, *),
           let option = KeyRemapper.resolveAllApplicationsTrustedOption() {
            let options: [String: Any] = [option.key: option.value]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        return AXIsProcessTrusted()
    }
    /// 一部アプリのみの許可（「アプリを選択」）を検知するための補助チェック
    var isAnyAccessibilityTrustedProvider: () -> Bool = { AXIsProcessTrusted() }
    var promptAccessibilityProvider: () -> Bool = {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        if #available(macOS 27.3, *) {
            var options: [String: Any] = [promptKey: true]
            if let option = KeyRemapper.resolveAllApplicationsTrustedOption() {
                options[option.key] = option.value
            }
            let trusted = AXIsProcessTrustedWithOptions(options as CFDictionary)
            if !trusted {
                // macOS 27.3ではダイアログは出ないが、PostEvent 要求も合わせて登録することで
                // システム設定の「+」→「最近の要求」にアプリを表示させやすくする。
                _ = CGRequestPostEventAccess()
            }
            return trusted
        }
        return AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
    }
    var openURLProvider: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var hasPreviousTrustedSessionProvider: () -> Bool = {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: KeyRemapper.hasBeenTrustedKey)
            || defaults.bool(forKey: KeyRemapper.legacyLaunchDefaultKey)
    }
    var markTrustedSessionProvider: () -> Void = {
        UserDefaults.standard.set(true, forKey: KeyRemapper.hasBeenTrustedKey)
    }
    var resetAccessibilityPermissionProvider: () -> Bool = {
        KeyRemapper.resetAccessibilityPermissionViaTccutil()
    }
    var createEventTapProvider: () -> CFMachPort? = {
        let eventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        return CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { (_, type, event, _) -> Unmanaged<CGEvent>? in
                return KeyRemapper.shared.handle(event: event, type: type)
            },
            userInfo: nil
        )
    }
    var relaunchAppProvider: () -> Void = { KeyRemapper.relaunchCurrentApp() }
    var isRelaunchedAfterPermission: Bool = CommandLine.arguments.contains(KeyRemapper.relaunchArgument)

    private(set) var tapState: TapState = .stopped {
        didSet {
            if oldValue != tapState {
                NotificationCenter.default.post(name: KeyRemapper.statusChangedNotification, object: nil)
            }
        }
    }

    private(set) var isEnabled: Bool = true {
        didSet {
            if oldValue != isEnabled {
                NotificationCenter.default.post(name: KeyRemapper.statusChangedNotification, object: nil)
            }
        }
    }

    /// 実際にキー入力を変換できる稼働状態かどうか
    var isActive: Bool {
        tapState == .running && isEnabled
    }

    /// 起動時に未許可・エラーだった際、アプリ独自のオンボーディングウィンドウを自動表示すべきか
    var shouldShowOnboardingOnLaunch: Bool {
        switch tapState {
        case .failed:
            return true
        case .waitingForPermission:
            // macOS 27.3以降では OS 標準の権限ダイアログが表示されないため必ず案内ウィンドウを出す。
            // それ以前の macOS でも、自動リセット失敗時や部分許可時は手動手順を案内するため表示する。
            return permissionModel.requiresManualOnboarding
                || stalePermissionResetFailed
                || hasScopedPermissionOnly
        case .running, .stopped, .relaunching:
            return false
        }
    }
    private var ng: Naginata
    private var pressedKeys: Set<Int> = []
    private var keyRepeat = false
    private var allowRepeat: Bool = false // キーリピートを許可するかどうか

    // 英字モードで同時押しするとかなモードへ切り替えるキー（HJ）
    private let kanaOnKeys: [Int] = [kVK_ANSI_H, kVK_ANSI_J]
    private var hjbuf: Int = -1 // かなオン同時押し判定用のバッファ
    private var lastMode: String = "" // 前回のイベント時の日英モード

    private convenience init() {
        // かな変換設定はアプリバンドル同梱の Naginata.yaml のみを使う。
        self.init(naginata: KeyRemapper.loadNaginata())
    }

    init(naginata: Naginata) {
        self.ng = naginata
    }

    private static func loadNaginata() -> Naginata {
        if let naginata = KoyumeishiStore.shared.loadMergedNaginata() {
            return naginata
        }

        // 同梱の設定が読めない = ビルド不良。クラッシュさせず理由を伝えて終了する。
        DispatchQueue.main.async { KeyRemapper.showConfigErrorAlert() }
        return Naginata()
    }

    /// 固有名詞設定の変更・リセット後に変換辞書を再読み込みして即時反映する
    func reloadNaginata(using store: KoyumeishiStore = .shared) {
        guard let naginata = store.loadMergedNaginata() else {
            NSLog("Failed to reload Naginata configuration.")
            return
        }
        resetAllState()
        self.ng = naginata
    }

    private static func showConfigErrorAlert() {
        let alert = NSAlert()
        alert.messageText = "設定ファイルを読み込めませんでした"
        alert.informativeText = "アプリケーションに同梱された Naginata.yaml が読み込めません。アプリを再ダウンロードしてください。"
        alert.alertStyle = .critical
        alert.runModal()
        NSApp.terminate(nil)
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        // 無効中のkeyUpは処理されないので、遷移のたびに押下状態を捨てる
        resetAllState()
        isEnabled = enabled
    }

    /// 押下状態と未変換バッファをすべて捨てる。修飾キーのラッチには触らない。
    private func resetAllState() {
        ng.reset()
        pressedKeys.removeAll()
        hjbuf = -1
    }

    func toggleEnabled() {
        setEnabled(!isEnabled)
    }

    func start() {
        guard eventTap == nil else { return }

        // 権限がない状態で CGEvent.tapCreate を呼ぶと TCC 状態が不整合になりやすいため、
        // 先に権限（macOS 27.3以降は Mac 全体の制御権限）を確認する。
        if isAccessibilityTrustedProvider() {
            hasScopedPermissionOnly = false
            stopPermissionPolling()
            activateEventTap()
            return
        }

        let scopedOnly = permissionModel.requiresManualOnboarding && isAnyAccessibilityTrustedProvider()
        hasScopedPermissionOnly = scopedOnly
        tapState = .waitingForPermission

        // 以前稼働していたのに未許可になっている場合は、バージョンアップ等による
        // 古い TCC エントリ（見た目はオンでも無効な状態）が残っている可能性が高い。
        // 先に古いエントリをリセットしてからプロンプトを出すことで、新しいバイナリを
        // システム設定の一覧にクリーンに再登録する。
        // （macOS 27.3で一部アプリのみ許可されている場合はユーザー操作中なので自動リセットしない）
        if !scopedOnly && !hasAttemptedStalePermissionReset && hasPreviousTrustedSessionProvider() {
            hasAttemptedStalePermissionReset = true
            stalePermissionResetFailed = !resetAccessibilityPermissionProvider()
        }

        // 初回のみプロンプト API を呼ぶことで、macOS 27.2以前はダイアログ表示＆一覧登録、
        // macOS 27.3以降は「最近の要求」への登録を行う（すでに許可されていれば即座にタップ作成へ進む）。
        if !hasPromptedAccessibility {
            hasPromptedAccessibility = true
            if promptAccessibilityProvider() {
                hasScopedPermissionOnly = false
                stopPermissionPolling()
                activateEventTap()
                return
            }
        }

        startPermissionPolling()
    }

    /// ユーザーの明示的な再試行操作からやり直す
    func retryStart() {
        stopPermissionPolling()
        tapRetryCount = 0
        isRelaunchedAfterPermission = false
        start()
    }

    /// 古い権限エントリをリセットして再登録を促す
    @discardableResult
    func resetPermissionAndRetry() -> Bool {
        stopPermissionPolling()
        let succeeded = resetAccessibilityPermissionProvider()
        hasAttemptedStalePermissionReset = true
        stalePermissionResetFailed = !succeeded
        hasScopedPermissionOnly = false
        hasPromptedAccessibility = false
        tapRetryCount = 0
        isRelaunchedAfterPermission = false
        start()
        return succeeded
    }

    private static func resetAccessibilityPermissionViaTccutil() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            return false
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", bundleID]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            NSLog("Failed to reset Accessibility TCC entry via tccutil: \(error)")
            return false
        }
    }

    /// システム設定の該当権限画面を開く
    /// （macOS 26以前: アクセシビリティ / macOS 27.0〜27.2: デバイスの制御とデータへのアクセス / macOS 27.3以降: システムとアプリの保護の上書き）
    func openAccessibilitySettings() {
        if permissionModel.requiresManualOnboarding {
            // macOS 27.3以降では OS 標準ダイアログは表示されないが、システム設定の「+」メニューの
            // 「最近の要求」に Benkei2 を表示させるため、設定を開くタイミングでもリクエストを登録する。
            hasPromptedAccessibility = true
            _ = promptAccessibilityProvider()
            _ = openURLProvider(Self.accessibilitySettingsURL)
            if settingsRepromptDelay > 0 {
                // SecurityPrivacyExtension が開いた後に再登録することで「最近の要求」への反映漏れを防ぐ
                DispatchQueue.main.asyncAfter(deadline: .now() + settingsRepromptDelay) { [weak self] in
                    guard let self = self, self.tapState == .waitingForPermission else { return }
                    _ = self.promptAccessibilityProvider()
                }
            }
        } else {
            if !hasPromptedAccessibility {
                hasPromptedAccessibility = true
                _ = promptAccessibilityProvider()
            }
            _ = openURLProvider(Self.accessibilitySettingsURL)
        }
    }

    private func startPermissionPolling() {
        guard permissionPollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkPermissionAndActivateIfTrusted()
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionPollTimer = timer
    }

    private func stopPermissionPolling() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil
    }

    /// テストからも直接呼び出せるポーリング1回分の判定
    func checkPermissionAndActivateIfTrusted() {
        guard eventTap == nil, tapState == .waitingForPermission else {
            stopPermissionPolling()
            return
        }
        if isAccessibilityTrustedProvider() {
            hasScopedPermissionOnly = false
            stopPermissionPolling()
            tapRetryCount = 0
            activateEventTap()
        } else {
            hasScopedPermissionOnly = permissionModel.requiresManualOnboarding && isAnyAccessibilityTrustedProvider()
        }
    }

    private func activateEventTap() {
        guard eventTap == nil else { return }

        if let createdTap = createEventTapProvider() {
            eventTap = createdTap
            runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdTap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
            CGEvent.tapEnable(tap: createdTap, enable: true)
            tapRetryCount = 0
            stalePermissionResetFailed = false
            hasScopedPermissionOnly = false
            markTrustedSessionProvider()
            tapState = .running
            return
        }

        // 権限許可直後は TCC 反映にわずかな遅延がある場合があるため数回リトライする
        if tapRetryCount < Self.maxTapRetriesAfterPermission {
            tapRetryCount += 1
            if tapRetryDelay <= 0 {
                activateEventTap()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + tapRetryDelay) { [weak self] in
                    self?.activateEventTap()
                }
            }
            return
        }

        // それでも作成できない場合は OS 仕様上プロセス再起動が必要。
        // 無限再起動を防ぐため、すでに再起動済みのプロセスでは failed に遷移する。
        if !isRelaunchedAfterPermission {
            tapState = .relaunching
            relaunchAppProvider()
        } else {
            tapState = .failed
        }
    }

    private static func relaunchCurrentApp() {
        let bundleURL = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = [relaunchArgument]

        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { _, error in
            DispatchQueue.main.async {
                if let error = error {
                    NSLog("Failed to relaunch Benkei2: \(error)")
                    KeyRemapper.shared.tapState = .failed
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    func stop() {
        stopPermissionPolling()
        if let eventTap = eventTap, let runLoopSource = runLoopSource {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
            self.runLoopSource = nil
        }
        tapState = .stopped
    }

    private func getCurrentInputMode() -> String {
        // TISCopyCurrentKeyboardInputSource は Create Rule のため takeRetainedValue で解放責任を引き受ける。
        // takeUnretainedValue だとキー入力ごとにリークする。
        guard let inputSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return "en"
        }
        guard let sourceID = TISGetInputSourceProperty(inputSource, kTISPropertyInputModeID) else {
            return "en"
        }
        let sourceIDString = Unmanaged<CFString>.fromOpaque(sourceID).takeUnretainedValue() as String

        // 各IMEのモードIDは実装依存（例: com.apple.inputmethod.Japanese,
        // dev.seimei.inputmethod.SeimeiIME.Japanese, net.mtgto.inputmethod.macSKK.hiragana）なので、
        // 完全一致リストではなく "japanese"/"hiragana" を含むかで緩く判定する。
        let lowered = sourceIDString.lowercased()
        let isKana = lowered.contains("japanese") || lowered.contains("hiragana")

        return isKana ? "ja" : "en"
    }

    func handle(event: CGEvent, type: CGEventType) -> Unmanaged<CGEvent>? {
        // コールバックがタイムアウト等でOSにタップを無効化された場合、再度有効化する。
        // これをしないと一度無効化されたきり変換が黙って止まる。
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap = eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            // 無効化されていた間のkeyUpは確実に落ちているので、押下状態を捨てる
            resetAllState()
            return nil
        }

        guard type == .keyDown || type == .keyUp else { return Unmanaged.passRetained(event) }

        if event.getIntegerValueField(.eventSourceUserData) == 1 {
            return Unmanaged.passRetained(event)
        }

        let originalKeyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        // control + shift + 1で有効化、control + shift + 0で無効化
        if handleToggleShortcut(for: originalKeyCode, flags: flags, type: type) {
            return nil
        }

        // 無効時（サスペンド中）はすべて素通し。ここより上でトグルショートカットは処理済み。
        guard isEnabled else { return Unmanaged.passRetained(event) }

        let mode = getCurrentInputMode()

        // 打鍵の途中で日英モードが切り替わると、押下中のキーのkeyUpは
        // もう一方のモードの経路へ流れて処理されない。押下状態を捨てる。
        if mode != lastMode {
            lastMode = mode
            resetAllState()
        }

        // 修飾キーが押されている場合は処理をスキップ
        if flags.contains(.maskCommand) || flags.contains(.maskShift) || flags.contains(.maskControl) || flags.contains(.maskAlternate) {
            // このkeyUpはここで素通しされ、なぎなたの押下状態が残り続ける
            // （Fを押したままShiftを押してFを離す等）。取りこぼす前に捨てる。
            resetAllState()
            return Unmanaged.passRetained(event)
        }

        // kVK_ANSI_A to kVK_Escape
        guard originalKeyCode >= 0 && originalKeyCode <= 0x35 else {
            return Unmanaged.passRetained(event)
        }

        // キーリピートが無効
        if type == .keyDown {
            if pressedKeys.contains(originalKeyCode) {
                keyRepeat = true
            } else {
                keyRepeat = false
                pressedKeys.insert(originalKeyCode)
            }
        } else if type == .keyUp {
            keyRepeat = false
            allowRepeat = false
            if pressedKeys.contains(originalKeyCode) {
                pressedKeys.remove(originalKeyCode)
            } else {
                // 押下を記録していないキーのkeyUpは握りつぶさず素通しする。
                // （無効状態で押して有効化後に離した等でキーが押しっぱなしになるのを防ぐ）
                // 双方の押下状態がずれている場合はここで捨てて次の入力に持ち越さない。
                if ng.pressedKeys.contains(originalKeyCode) {
                    resetAllState()
                }
                return Unmanaged.passRetained(event)
            }
        }

        // 英字モードでHJ同時押しするとかなモードへ切り替える。
        // 片方が押されたら送出を保留し、続けてもう片方が押されたらJIS_Kanaを送る。
        if mode == "en" {
            if type == .keyDown {
                if hjbuf == -1 {
                    if !keyRepeat && kanaOnKeys.contains(originalKeyCode) {
                        hjbuf = originalKeyCode
                        return nil
                    }
                } else if keyRepeat && hjbuf == originalKeyCode {
                    // 保留中のH/Jが長押しでキーリピートに入った。
                    // 保留分のkeyDownを1回流して保留を解除し、以降のリピートはOSイベントを素通しする。
                    postKeyEvent(keyCode: hjbuf, keyDown: true)
                    hjbuf = -1
                    return Unmanaged.passRetained(event)
                } else {
                    if hjbuf + originalKeyCode == kanaOnKeys[0] + kanaOnKeys[1] {
                        // HJ同時押し成立。かなモードへ切り替える
                        sendJISKanaKey()
                        hjbuf = -1
                        return nil
                    } else {
                        // 同時押し不成立。保留したキーを送出する。
                        // 今回のキーを素通しすると戻り値が先に下流へ渡り、後から届く
                        // 保留キーに追い越されて順序が逆転する（hu → uh）ため、
                        // 今回のキーも同じ経路で送出して順序を保つ。
                        postKeyEvent(keyCode: hjbuf, keyDown: true)
                        postKeyEvent(keyCode: hjbuf, keyDown: false)
                        pressedKeys.remove(hjbuf)
                        hjbuf = -1
                        postKeyEvent(keyCode: originalKeyCode, keyDown: true)
                        return nil
                    }
                }
            } else if type == .keyUp {
                if hjbuf > -1 && hjbuf == originalKeyCode {
                    // 保留中のキーが単独で離された。通常のキー入力として送出する
                    postKeyEvent(keyCode: hjbuf, keyDown: true)
                    postKeyEvent(keyCode: hjbuf, keyDown: false)
                    pressedKeys.remove(hjbuf)
                    hjbuf = -1
                    return nil
                }
            }
        }

        if mode == "ja" {
            if ng.isNaginata(kc: originalKeyCode) {
                if !allowRepeat && keyRepeat {
                    return nil
                }
                if type == .keyUp {
                    let targetKeys = ng.ngRelease(kc: originalKeyCode)
                    handleTargetKeys(targetKeys)
                    return nil
                } else if type == .keyDown {
                    let targetKeys = ng.ngPress(kc: originalKeyCode)
                    handleTargetKeys(targetKeys)
                    return nil
                }
            }
        }

        return Unmanaged.passRetained(event)
    }

    private func tapKey(keyCode: Int) {
        postKeyEvent(keyCode: keyCode, keyDown: true)
        postKeyEvent(keyCode: keyCode, keyDown: false)
    }

    private func sendJISKanaKey() {
        resetAllState()
        tapKey(keyCode: kVK_JIS_Kana)
    }

    private func postKeyEvent(keyCode: Int, keyDown: Bool) {
        if let keyEvent = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: keyDown) {
            keyEvent.setIntegerValueField(.eventSourceUserData, value: 1)
            keyEvent.post(tap: .cgSessionEventTap)
        }
    }

    private func postKeyEventWithFlags(keyCode: Int, keyDown: Bool, flags: CGEventFlags = []) {
        if let keyEvent = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: keyDown) {
            keyEvent.setIntegerValueField(.eventSourceUserData, value: 1)
            keyEvent.flags = flags
            keyEvent.post(tap: .cgSessionEventTap)
        }
    }

    private func postUnicodeEvent(unicodeString: [UniChar], keyDown: Bool) {
        if let keyEvent = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: keyDown) {
            keyEvent.keyboardSetUnicodeString(stringLength: unicodeString.count, unicodeString: unicodeString)
            keyEvent.setIntegerValueField(.eventSourceUserData, value: 1)
            keyEvent.post(tap: .cgSessionEventTap)
        }
    }

    private var currentModifierFlags: CGEventFlags = []

    private func updateModifierFlags(for key: Int, isPress: Bool) {
        switch key {
        case kVK_Shift, kVK_RightShift:
            if isPress {
                currentModifierFlags.insert(.maskShift)
            } else {
                currentModifierFlags.remove(.maskShift)
            }
        case kVK_Control, kVK_RightControl:
            if isPress {
                currentModifierFlags.insert(.maskControl)
            } else {
                currentModifierFlags.remove(.maskControl)
            }
        case kVK_Command, kVK_RightCommand:
            if isPress {
                currentModifierFlags.insert(.maskCommand)
            } else {
                currentModifierFlags.remove(.maskCommand)
            }
        case kVK_Option, kVK_RightOption:
            if isPress {
                currentModifierFlags.insert(.maskAlternate)
            } else {
                currentModifierFlags.remove(.maskAlternate)
            }
        default:
            break
        }
    }

    private func handleTargetKeys(_ targetKeys: [[String: String]]) {
        for action in targetKeys {
            for (mode, value) in action {
                switch mode {
                case "tap":
                    if let key = NaginataReader.keyCodeMap[value] {
                        postKeyEventWithFlags(keyCode: key, keyDown: true, flags: currentModifierFlags)
                        postKeyEventWithFlags(keyCode: key, keyDown: false, flags: currentModifierFlags)
                    } else {
                        print("Unknown key: \(value)")
                    }
                case "press":
                    if let key = NaginataReader.keyCodeMap[value] {
                        updateModifierFlags(for: key, isPress: true)
                        postKeyEventWithFlags(keyCode: key, keyDown: true, flags: currentModifierFlags)
                    } else {
                        print("Unknown key: \(value)")
                    }
                case "release":
                    if let key = NaginataReader.keyCodeMap[value] {
                        postKeyEventWithFlags(keyCode: key, keyDown: false, flags: currentModifierFlags)
                        updateModifierFlags(for: key, isPress: false)
                    } else {
                        print("Unknown key: \(value)")
                    }
                case "repeat":
                    if value == "true" {
                        allowRepeat = true
                    } else {
                        allowRepeat = false
                    }
                case "reset":
                    resetAllState()
                    currentModifierFlags = []
                case "character":
                    // 未変換を確定
                    tapKey(keyCode: kVK_JIS_Eisu)
                    
                    // Unicode文字を送信（サロゲートペアを含む文字もUTF-16コード単位で安全に送出する）
                    for ch in value {
                        let utf16 = Array(String(ch).utf16)
                        postUnicodeEvent(unicodeString: utf16, keyDown: true)
                        postUnicodeEvent(unicodeString: utf16, keyDown: false)
                    }
                    
                    // 日本語入力へ切り替え
                    postKeyEventWithFlags(keyCode: kVK_Shift, keyDown: true, flags: .maskShift)
                    postKeyEventWithFlags(keyCode: kVK_JIS_Kana, keyDown: true, flags: .maskShift)
                    postKeyEventWithFlags(keyCode: kVK_JIS_Kana, keyDown: false, flags: .maskShift)
                    postKeyEventWithFlags(keyCode: kVK_Shift, keyDown: false)
                    
                    tapKey(keyCode: kVK_JIS_Kana)
                case "unmatch":
                    break
                default:
                    print("Unknown action: \(mode)")
                }
            }
        }
    }
    
    private func handleToggleShortcut(for keyCode: Int, flags: CGEventFlags, type: CGEventType) -> Bool {
        guard type == .keyDown else { return false }
        let modifierMask: CGEventFlags = [.maskShift, .maskControl, .maskCommand, .maskAlternate]
        guard flags.intersection(modifierMask) == [.maskShift, .maskControl] else { return false }
        switch keyCode {
        case kVK_ANSI_1:
            setEnabled(true)
            return true
        case kVK_ANSI_0:
            setEnabled(false)
            return true
        default:
            return false
        }
    }
}
