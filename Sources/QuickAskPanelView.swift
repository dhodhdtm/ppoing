import AppKit
import SwiftUI

struct VisualEffectBackdrop: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

struct QuickAskInputField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusTrigger: Int
    let onSubmit: () -> Void
    let onEscape: () -> Void
    let onUpArrow: () -> Void
    let onDownArrow: () -> Void

    func makeCoordinator() -> Coordinator {
        return Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 22, weight: .regular)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        context.coordinator.textField = field
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
                if let editor = nsView.currentEditor() {
                    let length = (nsView.stringValue as NSString).length
                    editor.selectedRange = NSRange(location: length, length: 0)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: QuickAskInputField
        var lastFocusTrigger = -1
        weak var textField: NSTextField?

        init(_ parent: QuickAskInputField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else {
                return
            }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if textView.hasMarkedText() {
                    return false
                }
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if textView.hasMarkedText() {
                    return false
                }
                parent.onEscape()
                return true
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                if textView.hasMarkedText() {
                    return false
                }
                parent.onUpArrow()
                return true
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                if textView.hasMarkedText() {
                    return false
                }
                parent.onDownArrow()
                return true
            }
            return false
        }
    }
}

struct MarkdownAnswerView: View {
    let text: String

    private enum LineKind {
        case text(String)
        case code(String)
    }

    var body: some View {
        let parsed = parseLines(text)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(parsed.enumerated()), id: \.offset) { _, item in
                switch item {
                case .code(let codeLine):
                    Text(codeLine)
                        .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Color.primary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                case .text(let trimmed):
                    lineView(trimmed)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func parseLines(_ raw: String) -> [LineKind] {
        var result: [LineKind] = []
        var inCodeBlock = false
        for rawLine in raw.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }
            if inCodeBlock {
                if !trimmed.isEmpty {
                    result.append(.code(rawLine))
                }
            } else if !trimmed.isEmpty {
                result.append(.text(trimmed))
            }
        }
        return result
    }

    @ViewBuilder
    private func lineView(_ line: String) -> some View {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
            let content = String(line.dropFirst(2))
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("•")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                formattedInlineText(content)
            }
        } else if line.hasPrefix("### ") || line.hasPrefix("## ") || line.hasPrefix("# ") {
            let content = line.drop(while: { $0 == "#" || $0 == " " })
            formattedInlineText(String(content), isHeading: true)
        } else {
            formattedInlineText(line)
        }
    }

    private func formattedInlineText(_ content: String, isHeading: Bool = false) -> some View {
        let font: Font =
            isHeading
            ? .system(size: 14.5, weight: .semibold)
            : .system(size: 14, weight: .regular)
        let attributed =
            (try? AttributedString(
                markdown: content,
                options: AttributedString.MarkdownParsingOptions(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace
                )
            )) ?? AttributedString(content)
        return Text(attributed)
            .font(font)
            .lineSpacing(4)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct QuickAskPanelView: View {
    @ObservedObject var viewModel: QuickAskViewModel
    let focusTrigger: Int

    private var cornerRadius: CGFloat {
        return viewModel.isExpanded ? 20 : 28
    }

    var body: some View {
        ZStack {
            VisualEffectBackdrop(material: .hudWindow, blendingMode: .behindWindow)

            VStack(spacing: 0) {
                inputBar

                if viewModel.showFirstRunCoach && viewModel.exchanges.isEmpty {
                    Divider()
                        .opacity(0.35)

                    firstRunCoachCard
                } else if !viewModel.exchanges.isEmpty {
                    Divider()
                        .opacity(0.35)

                    conversationArea
                }
            }
        }
        .background(hiddenKeyboardShortcuts)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.28),
                            Color.primary.opacity(0.10),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
        )
        .frame(width: 680)
    }

    private var inputBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)

            QuickAskInputField(
                text: $viewModel.inputText,
                placeholder: inputPlaceholder,
                focusTrigger: focusTrigger,
                onSubmit: { viewModel.submitCurrentInput() },
                onEscape: { viewModel.handleEscape() },
                onUpArrow: { viewModel.recallPreviousPrompt() },
                onDownArrow: { viewModel.recallNextPrompt() }
            )
            .frame(height: 28)

            if viewModel.isStreaming {
                ProgressView()
                    .controlSize(.small)
            }

            Button(action: { viewModel.toggleThreadMode() }) {
                Image(systemName: viewModel.isThreadMode ? "pin.fill" : "pin")
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(
                        viewModel.isThreadMode ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary)
                    )
                    .rotationEffect(.degrees(viewModel.isThreadMode ? 0 : 45))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(viewModel.isThreadMode ? "고정됨 (⌘T) — 창을 닫아도 대화가 유지됩니다" : "핀 고정 (⌘T) — 켜면 대화가 계속 이어집니다")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var firstRunCoachCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                        Text("검색창 · \(viewModel.hotKeyDisplay)")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    Text("어디서든 \(viewModel.hotKeyDisplay)로 띄워 개념을 바로 물어보세요. 단축키와 모델 수준은 설정(⌘,)에서 바꿀 수 있어요.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 5) {
                    HStack(spacing: 5) {
                        Text("핀 고정 · ⌘T")
                            .font(.system(size: 12.5, weight: .semibold))
                        Image(systemName: "arrow.up")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                    }
                    Text("평소엔 창을 닫으면 대화가 깔끔히 지워져요. 계속 이어서 학습할 때만 위 핀을 눌러 고정하세요.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            HStack {
                Button("단축키 · 설정 열기 (⌘,)") {
                    viewModel.dismissFirstRunCoach()
                    viewModel.onOpenSettings?()
                }
                .buttonStyle(.link)
                .font(.system(size: 12))

                Spacer()

                Button("알겠어요, 바로 시작") {
                    viewModel.dismissFirstRunCoach()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    private var inputPlaceholder: String {
        return !viewModel.exchanges.isEmpty ? "이어서 질문하기" : "Ppoing"
    }

    private var conversationArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(viewModel.exchanges) { item in
                        exchangeBlock(item)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("quickask-bottom")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .frame(minHeight: 96, maxHeight: 400)
            .onChange(of: viewModel.exchanges.last?.answer) { _, _ in
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo("quickask-bottom", anchor: .bottom)
                }
            }
            .onChange(of: viewModel.exchanges.count) { _, _ in
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo("quickask-bottom", anchor: .bottom)
                }
            }
        }
    }

    private func exchangeBlock(_ item: QAExchange) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.question)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            if let error = item.errorMessage {
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } else if item.answer.isEmpty && item.isStreaming {
                Text("생각하는 중…")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.tertiary)
            } else {
                MarkdownAnswerView(text: item.answer)
            }

            if let notice = item.notice {
                Label(notice, systemImage: "arrow.triangle.branch")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hiddenKeyboardShortcuts: some View {
        Group {
            Button("") { viewModel.copyLatestAnswer() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Button("") { viewModel.resetConversation() }
                .keyboardShortcut("k", modifiers: .command)
            Button("") { viewModel.toggleThreadMode() }
                .keyboardShortcut("t", modifiers: .command)
            Button("") { viewModel.onOpenSettings?() }
                .keyboardShortcut(",", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
    }
}
