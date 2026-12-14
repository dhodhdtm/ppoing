import AppKit
import SwiftUI

@MainActor
final class OnboardingViewModel: ObservableObject {
    @Published var apiKeyInput = ""
    @Published var isTesting = false
    @Published var statusMessage: String?
    @Published var isError = false
    @Published var hasSavedKey = false

    private let keychainStore: KeychainStore
    private let geminiClient: GeminiClient
    private let geminiModel: String

    var onCompleted: (() -> Void)?
    var onDismiss: (() -> Void)?

    init(
        keychainStore: KeychainStore,
        geminiClient: GeminiClient,
        geminiModel: String = GeminiClient.defaultModel
    ) {
        self.keychainStore = keychainStore
        self.geminiClient = geminiClient
        self.geminiModel = geminiModel
        let saved = keychainStore.loadAPIKey()
        self.apiKeyInput = saved ?? ""
        self.hasSavedKey = saved != nil
    }

    func refreshSavedState() {
        let saved = keychainStore.loadAPIKey()
        apiKeyInput = saved ?? ""
        hasSavedKey = saved != nil
    }

    func openGoogleAIStudio() {
        NSWorkspace.shared.open(GeminiClient.studioAPIKeyURL)
    }

    func testAndSave() {
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isError = true
            statusMessage = "Google AI Studio에서 발급한 무료 API 키를 붙여넣어 주세요."
            return
        }

        isTesting = true
        isError = false
        statusMessage = "연결 확인 중…"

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
                    self.hasSavedKey = true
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

private struct GuideChip: View {
    let badge: String
    let symbol: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(badge)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Color.primary.opacity(0.07), in: Capsule())

            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }
}

private struct OnboardingView: View {
    @ObservedObject var viewModel: OnboardingViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.22, green: 0.74, blue: 0.97),
                                    Color(red: 0.39, green: 0.40, blue: 0.95),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 40, height: 40)
                    Image(systemName: "bubble.left.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ppoing")
                        .font(.system(size: 18, weight: .bold))
                    Text("궁금할 때 0.1초 만에 띄우고, 보고 바로 사라지는 미니 AI")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 9) {
                GuideChip(
                    badge: "⌥Space",
                    symbol: "magnifyingglass",
                    title: "어디서든 호출",
                    subtitle: "작업 중 바로 1줄 검색창 띄우기"
                )
                GuideChip(
                    badge: "Esc",
                    symbol: "sparkles",
                    title: "닫으면 자동 정리",
                    subtitle: "일회성 질문은 깔끔하게 초기화"
                )
                GuideChip(
                    badge: "⌘T",
                    symbol: "pin.fill",
                    title: "핀으로 심화 학습",
                    subtitle: "계속 이어 물을 때만 핀 고정"
                )
            }

            Divider()
                .opacity(0.6)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("무료 Google Gemini API 키 연결")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Button(action: { viewModel.openGoogleAIStudio() }) {
                        Label("무료 키 받기 (카드 불필요)", systemImage: "arrow.up.right.square")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(.link)
                }

                HStack(spacing: 8) {
                    SecureField("AIzaSy... 키 붙여넣기 (Keychain 안전 저장)", text: $viewModel.apiKeyInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            viewModel.testAndSave()
                        }

                    Button(action: { viewModel.testAndSave() }) {
                        if viewModel.isTesting {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 72)
                        } else {
                            Text("연결 · 저장")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.isTesting)
                }
            }

            if let status = viewModel.statusMessage {
                Text(status)
                    .font(.system(size: 11.5))
                    .foregroundStyle(viewModel.isError ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("중간 서버 없음 · 키는 내 Mac Keychain에만 저장됩니다")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("바로 시작") {
                    viewModel.onDismiss?()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(20)
        .frame(width: 470)
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let viewModel: OnboardingViewModel
    private var window: NSWindow?

    init(viewModel: OnboardingViewModel) {
        self.viewModel = viewModel
        super.init()
        self.viewModel.onDismiss = { [weak self] in
            self?.close()
        }
    }

    func show() {
        viewModel.refreshSavedState()
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let host = NSHostingView(rootView: OnboardingView(viewModel: viewModel))
        let fitting = host.fittingSize
        let created = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: max(470, fitting.width), height: max(310, fitting.height)),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        created.title = "Ppoing 빠른 시작"
        created.isReleasedWhenClosed = false
        created.delegate = self
        created.contentView = host
        created.center()
        self.window = created

        NSApp.activate(ignoringOtherApps: true)
        created.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }
}
