import AppKit
import SwiftUI

private final class QuickAskPanel: NSPanel {
    override var canBecomeKey: Bool {
        return true
    }

    override var canBecomeMain: Bool {
        return false
    }
}

@MainActor
final class QuickAskPanelController: NSObject, NSWindowDelegate {
    private static let panelWidth: CGFloat = 680

    private let viewModel: QuickAskViewModel
    private var panel: QuickAskPanel?
    private var hostingView: NSHostingView<QuickAskPanelView>?
    private var focusTrigger = 0
    private var globalClickMonitor: Any?
    private var previousApp: NSRunningApplication?
    private var anchorTopY: CGFloat?

    var isVisible: Bool {
        return panel?.isVisible == true
    }

    init(viewModel: QuickAskViewModel) {
        self.viewModel = viewModel
        super.init()
        self.viewModel.onPreferredHeightChanged = { [weak self] in
            self?.resizePanelKeepingTopAnchor()
        }
        self.viewModel.onRequestDismiss = { [weak self] in
            self?.hide(restorePreviousApp: true)
        }
    }

    deinit {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
    }

    func toggle() {
        if isVisible {
            hide(restorePreviousApp: true)
        } else {
            show(resetFirst: false)
        }
    }

    func show(resetFirst: Bool) {
        if resetFirst {
            viewModel.resetConversation()
        } else {
            viewModel.prepareForPresentation()
        }

        if let frontmost = NSWorkspace.shared.frontmostApplication,
            frontmost.bundleIdentifier != Bundle.main.bundleIdentifier
        {
            previousApp = frontmost
        }

        let panel = ensurePanel()
        focusTrigger += 1
        hostingView?.rootView = QuickAskPanelView(viewModel: viewModel, focusTrigger: focusTrigger)

        let targetSize = fittingSize()
        let screen = screenForMouseCursor() ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1_280, height: 800)

        let originX = round(visibleFrame.midX - targetSize.width / 2)
        let topY = round(visibleFrame.maxY - min(180, visibleFrame.height * 0.20))
        anchorTopY = topY
        let originY = max(visibleFrame.minY + 24, topY - targetSize.height)

        panel.setFrame(
            NSRect(x: originX, y: originY, width: targetSize.width, height: targetSize.height), display: true)
        panel.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.13
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        installOutsideClickMonitor()
    }

    func hide(restorePreviousApp: Bool) {
        removeOutsideClickMonitor()
        guard let panel, panel.isVisible else {
            return
        }
        viewModel.recordDismissal()
        panel.orderOut(nil)

        if restorePreviousApp, let previousApp, !previousApp.isTerminated {
            previousApp.activate()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !viewModel.isPinned else {
            return
        }
        hide(restorePreviousApp: false)
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel else {
            return
        }
        anchorTopY = panel.frame.maxY
    }

    private func ensurePanel() -> QuickAskPanel {
        if let panel {
            return panel
        }

        let created = QuickAskPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 56),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isFloatingPanel = true
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.isMovableByWindowBackground = true
        created.hidesOnDeactivate = false
        created.delegate = self

        let rootView = QuickAskPanelView(viewModel: viewModel, focusTrigger: focusTrigger)
        let host = NSHostingView(rootView: rootView)
        created.contentView = host

        self.panel = created
        self.hostingView = host
        return created
    }

    private func fittingSize() -> NSSize {
        guard let hostingView else {
            return NSSize(width: Self.panelWidth, height: 56)
        }
        hostingView.layoutSubtreeIfNeeded()
        let measured = hostingView.fittingSize
        let height = max(56, min(520, ceil(measured.height)))
        return NSSize(width: Self.panelWidth, height: height)
    }

    private func resizePanelKeepingTopAnchor() {
        guard let panel, panel.isVisible else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else {
                return
            }
            let targetSize = self.fittingSize()
            let currentFrame = panel.frame
            let topY = self.anchorTopY ?? currentFrame.maxY
            let screenMinY = (panel.screen?.visibleFrame.minY ?? 24) + 16
            let newOriginY = max(screenMinY, topY - targetSize.height)
            let targetFrame = NSRect(
                x: currentFrame.origin.x,
                y: newOriginY,
                width: targetSize.width,
                height: targetSize.height
            )
            if abs(currentFrame.height - targetFrame.height) < 1 {
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetFrame, display: true)
            }
        }
    }

    private func screenForMouseCursor() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouseLocation) }
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.viewModel.isPinned else {
                    return
                }
                self.hide(restorePreviousApp: false)
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }
}
