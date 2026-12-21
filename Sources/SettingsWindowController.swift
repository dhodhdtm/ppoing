import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var config: QuickAskConfig
    @Published var guidanceDraft: String
    @Published var agyPathDraft: String
    @Published var geminiModelDraft: String
    @Published var geminiAPIKeyDraft: String
    @Published var hasSavedGeminiKey: Bool
    @Published var isTestingGeminiKey = false
    @Published var isRecordingHotKey = false
    @Published var launchAtLogin: Bool
    @Published var statusMessage: String?

    var onConfigChanged: ((QuickAskConfig) -> Void)?
    var onRecordingStateChanged: ((Bool) -> Void)?

    private let keychainStore: KeychainStore
    private let geminiClient: GeminiClient
    private var localKeyMonitor: Any?

    init(
        config: QuickAskConfig,
        keychainStore: KeychainStore = KeychainStore(),
        geminiClient: GeminiClient = GeminiClient()
    ) {
        let sanitized = config.sanitized()
        self.keychainStore = keychainStore
        self.geminiClient = geminiClient
        self.config = sanitized
        self.guidanceDraft = sanitized.systemGuidance
        self.agyPathDraft = sanitized.agyPath
        self.geminiModelDraft = sanitized.geminiModel
        self.geminiAPIKeyDraft = ""
        self.hasSavedGeminiKey = keychainStore.hasAPIKey()
        self.launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func syncExternalConfig(_ updated: QuickAskConfig) {
        let sanitized = updated.sanitized()
        config = sanitized
        geminiModelDraft = sanitized.geminiModel
        hasSavedGeminiKey = keychainStore.hasAPIKey()
    }

    func openGoogleAIStudio() {
        NSWorkspace.shared.open(GeminiClient.studioAPIKeyURL)
    }

    func testAndSaveGeminiKey() {
        let trimmed = geminiAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            statusMessage = "Gemini API 키를 입력해 주세요."
            return
        }
        isTestingGeminiKey = true
        statusMessage = "Gemini API 연결을 확인하는 중…"
        let trimmedModel = geminiModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = trimmedModel.isEmpty ? GeminiClient.defaultModel : trimmedModel

        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            let result = await self.geminiClient.testConnection(apiKey: trimmed, model: model)
            self.isTestingGeminiKey = false
            switch result {
            case .success(let message):
                do {
                    try self.keychainStore.saveAPIKey(trimmed)
                    self.hasSavedGeminiKey = true
                    self.updateConfig { $0.geminiModel = model }
                    self.statusMessage = "\(message) · Keychain에 안전하게 저장했습니다."
                } catch {
                    self.statusMessage = error.localizedDescription
                }
            case .failure(let error):
                self.statusMessage = error.localizedDescription
            }
        }
    }

    func deleteGeminiKey() {
        do {
            try keychainStore.deleteAPIKey()
            geminiAPIKeyDraft = ""
            hasSavedGeminiKey = false
            statusMessage = "저장된 Gemini API 키를 삭제했습니다."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func updateConfig(_ transform: (inout QuickAskConfig) -> Void) {
        var next = config
        transform(&next)
        let sanitized = next.sanitized()
        config = sanitized
        onConfigChanged?(sanitized)
    }

    func startRecordingHotKey() {
        stopRecordingHotKey()
        isRecordingHotKey = true
        statusMessage = "원하는 단축키 조합(예: ⌥Space, ⌥/)을 눌러주세요… (Esc 취소)"
        onRecordingStateChanged?(true)

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else {
                return event
            }
            if event.keyCode == 53 {
                self.stopRecordingHotKey()
                self.statusMessage = nil
                return nil
            }
            let modifiers = ModifierKey.from(eventFlags: event.modifierFlags)
            guard !modifiers.isEmpty else {
                self.statusMessage = "보조키(⌥, ⌘, ⌃, ⇧ 중 1개 이상)와 함께 눌러주세요."
                return nil
            }
            guard let keyLabel = KeyCodeMap.label(for: UInt32(event.keyCode)) else {
                self.statusMessage = "지원하지 않는 키입니다. 문자·숫자·Space·/ 키를 사용해 주세요."
                return nil
            }
            let spec = HotKeySpec(key: keyLabel, modifiers: modifiers).sanitized()
            self.updateConfig { $0.hotKey = spec }
            self.stopRecordingHotKey()
            self.statusMessage = "단축키가 \(spec.displayCombo)로 저장되었습니다."
            return nil
        }
    }

    func stopRecordingHotKey() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if isRecordingHotKey {
            isRecordingHotKey = false
            onRecordingStateChanged?(false)
        }
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            statusMessage = "로그인 자동 실행 설정 실패: \(error.localizedDescription)"
        }
    }
}

private struct QuickAskSettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Form {
            Section("전역 단축키") {
                HStack {
                    Text("팝업 열기 / 닫기")
                    Spacer()
                    Button(action: {
                        if viewModel.isRecordingHotKey {
                            viewModel.stopRecordingHotKey()
                        } else {
                            viewModel.startRecordingHotKey()
                        }
                    }) {
                        Text(viewModel.isRecordingHotKey ? "키 입력 대기 중…" : viewModel.config.hotKey.displayCombo)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .frame(minWidth: 92)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(viewModel.isRecordingHotKey ? .orange : .accentColor)

                    Button("기본값") {
                        viewModel.stopRecordingHotKey()
                        viewModel.updateConfig { $0.hotKey = .defaultSpec }
                        viewModel.statusMessage = "기본 단축키(⌥Space)로 복원했습니다."
                    }
                }
                if let status = viewModel.statusMessage {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("AI 엔진") {
                Picker(
                    "응답 모델 수준",
                    selection: Binding(
                        get: { viewModel.config.defaultPreset },
                        set: { next in viewModel.updateConfig { $0.defaultPreset = next } }
                    )
                ) {
                    ForEach(ModelPreset.allCases) { preset in
                        Text(preset.description).tag(preset)
                    }
                }

                Picker(
                    "백엔드",
                    selection: Binding(
                        get: { viewModel.config.provider },
                        set: { next in viewModel.updateConfig { $0.provider = next } }
                    )
                ) {
                    ForEach(BackendProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }

                if viewModel.config.provider == .agyCLI {
                    Toggle(
                        "라우터 배지 줄 자동 숨김",
                        isOn: Binding(
                            get: { viewModel.config.stripRouterBadge },
                            set: { next in viewModel.updateConfig { $0.stripRouterBadge = next } }
                        ))

                    HStack {
                        TextField("agy 경로", text: $viewModel.agyPathDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                viewModel.updateConfig { $0.agyPath = viewModel.agyPathDraft }
                            }
                        Button("적용") {
                            viewModel.updateConfig { $0.agyPath = viewModel.agyPathDraft }
                            viewModel.statusMessage = "agy 경로를 저장했습니다."
                        }
                    }

                }

                if viewModel.config.provider.engine != nil {
                    Text("응답이 막히면 Claude Code → AGY → Codex 순으로 자동 전환합니다. API 키가 필요 없습니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if viewModel.config.provider == .geminiAPI {
                    HStack {
                        SecureField("Gemini API 키 (AIzaSy...)", text: $viewModel.geminiAPIKeyDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                viewModel.testAndSaveGeminiKey()
                            }
                        Button(action: { viewModel.testAndSaveGeminiKey() }) {
                            Text(viewModel.isTestingGeminiKey ? "확인 중…" : "테스트·저장")
                        }
                        .disabled(viewModel.isTestingGeminiKey)
                    }

                    HStack {
                        Button("무료 키 받기 (Google AI Studio)") {
                            viewModel.openGoogleAIStudio()
                        }
                        Spacer()
                        if viewModel.hasSavedGeminiKey {
                            Button("키 삭제", role: .destructive) {
                                viewModel.deleteGeminiKey()
                            }
                        }
                    }

                    HStack {
                        TextField("Gemini 모델", text: $viewModel.geminiModelDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                viewModel.updateConfig { $0.geminiModel = viewModel.geminiModelDraft }
                            }
                        Button("적용") {
                            viewModel.updateConfig { $0.geminiModel = viewModel.geminiModelDraft }
                            viewModel.statusMessage = "Gemini 모델을 저장했습니다."
                        }
                    }
                }
            }

            Section("답변 스타일 지침") {
                TextEditor(text: $viewModel.guidanceDraft)
                    .font(.system(size: 12.5))
                    .frame(height: 82)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                HStack {
                    Button("기본 지침 복원") {
                        viewModel.guidanceDraft = QuickAskConfig.defaultSystemGuidance
                        viewModel.updateConfig { $0.systemGuidance = QuickAskConfig.defaultSystemGuidance }
                        viewModel.statusMessage = "기본 응답 스타일 지침으로 복원했습니다."
                    }
                    Spacer()
                    Button("지침 저장") {
                        viewModel.updateConfig { $0.systemGuidance = viewModel.guidanceDraft }
                        viewModel.statusMessage = "응답 스타일 지침을 저장했습니다."
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            Section("동작") {
                Picker(
                    "창 닫은 뒤 자동 초기화",
                    selection: Binding(
                        get: { viewModel.config.autoResetSeconds },
                        set: { next in viewModel.updateConfig { $0.autoResetSeconds = next } }
                    )
                ) {
                    Text("1분 후").tag(60)
                    Text("3분 후 (권장)").tag(180)
                    Text("5분 후").tag(300)
                    Text("10분 후").tag(600)
                }

                Toggle(
                    "로그인 시 자동 실행",
                    isOn: Binding(
                        get: { viewModel.launchAtLogin },
                        set: { viewModel.toggleLaunchAtLogin($0) }
                    ))
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 530)
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let viewModel: SettingsViewModel
    private var window: NSWindow?

    init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
        super.init()
    }

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let created = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 530),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        created.title = "Ppoing 설정"
        created.isReleasedWhenClosed = false
        created.delegate = self
        created.contentView = NSHostingView(rootView: QuickAskSettingsView(viewModel: viewModel))
        created.center()
        self.window = created

        NSApp.activate(ignoringOtherApps: true)
        created.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        viewModel.stopRecordingHotKey()
    }
}
