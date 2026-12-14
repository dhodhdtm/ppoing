import AppKit
import SwiftUI

@MainActor
final class OnboardingViewModel: ObservableObject {
    @Published var apiKeyInput = ""
    @Published var isTesting = false
    @Published var statusMessage: String?
    @Published var isError = false

    private let keychainStore: KeychainStore
    private let geminiClient: GeminiClient
    private let geminiModel: String

    var onCompleted: (() -> Void)?

    init(
        keychainStore: KeychainStore,
        geminiClient: GeminiClient,
        geminiModel: String = GeminiClient.defaultModel
    ) {
        self.keychainStore = keychainStore
        self.geminiClient = geminiClient
        self.geminiModel = geminiModel
        self.apiKeyInput = keychainStore.loadAPIKey() ?? ""
    }

    func openGoogleAIStudio() {
        NSWorkspace.shared.open(GeminiClient.studioAPIKeyURL)
    }

    func testAndSave() {
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isError = true
            statusMessage = "먼저 Google AI Studio에서 발급한 API 키를 붙여넣어 주세요."
            return
        }

        isTesting = true
        isError = false
        statusMessage = "무료 API 키 연결을 확인하는 중…"

        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            let result = await self.geminiClient.testConnection(apiKey: trimmed, model: self.geminiModel)
            self.isTesting = false
            switch result {
            case .success:
                do {
                    try self.keychainStore.saveAPIKey(trimmed)
                    self.isError = false
                    self.statusMessage = "연결 완료! 이제 ⌥Space 로 바로 물어보세요."
                    self.onCompleted?()
                } catch {
                    self.isError = true
                    self.statusMessage = error.localizedDescription
                }
            case .failure(let error):
                self.isError = true
                self.statusMessage = error.localizedDescription
            }
        }
    }
}

private struct OnboardingView: View {
    @ObservedObject var viewModel: OnboardingViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("QuickAsk 시작하기")
                        .font(.system(size: 17, weight: .semibold))
                    Text("카드 등록 없이 Google Gemini 무료 API 키를 30초 만에 연결하세요.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("1. Google AI Studio에서 무료 API 키 발급")
                    .font(.system(size: 13, weight: .semibold))
                Button(action: { viewModel.openGoogleAIStudio() }) {
                    Label("Google AI Studio 무료 키 받기 (카드 불필요)", systemImage: "arrow.up.right.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("2. 발급받은 키 붙여넣기 (macOS Keychain 안전 저장)")
                    .font(.system(size: 13, weight: .semibold))
                SecureField("AIzaSy...", text: $viewModel.apiKeyInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        viewModel.testAndSave()
                    }
            }

            if let status = viewModel.statusMessage {
                Text(status)
                    .font(.system(size: 12))
                    .foregroundStyle(viewModel.isError ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            HStack {
                Text("API 키는 내 Mac Keychain에만 저장됩니다.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button(action: { viewModel.testAndSave() }) {
                    if viewModel.isTesting {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 96)
                    } else {
                        Text("연결 테스트 및 저장")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isTesting)
            }
        }
        .padding(22)
        .frame(width: 440, height: 295)
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let viewModel: OnboardingViewModel
    private var window: NSWindow?

    init(viewModel: OnboardingViewModel) {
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
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 295),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        created.title = "QuickAsk 무료 AI 연결"
        created.isReleasedWhenClosed = false
        created.delegate = self
        created.contentView = NSHostingView(rootView: OnboardingView(viewModel: viewModel))
        created.center()
        self.window = created

        NSApp.activate(ignoringOtherApps: true)
        created.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }
}
