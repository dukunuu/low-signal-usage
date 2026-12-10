import AppKit
import SwiftUI

/// A Control Center–style panel: a borderless window whose whole surface is
/// system Liquid Glass (`NSGlassEffectView`), attached below the menu bar item.
/// NSPopover draws an opaque background here, so it cannot provide real glass.
@MainActor
final class GlassPanel: NSPanel {
    static let cornerRadius: CGFloat = 26
    private var outsideClickMonitor: Any?
    private(set) var lastClosed = Date.distantPast
    /// Development captures keep the panel open while other apps are clicked.
    var staysOpen = false

    init<Content: View>(rootView: Content) {
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        // NSGlassEffectView renders its own edge and depth; a window shadow would trace the square bounds.
        hasShadow = false
        level = .popUpMenu
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .transient, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .utilityWindow
        setAccessibilitySubrole(.floatingWindow)
        contentView = Self.surface(for: NSHostingView(rootView: rootView))
    }

    /// Glass where available; an opaque, system-colored sheet otherwise or with Reduce Transparency.
    private static func surface(for hosting: NSView) -> NSView {
        if #available(macOS 26.0, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            // A light veil keeps dense numbers legible over vivid wallpapers, as in Control Center.
            glass.tintColor = NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    ? NSColor(white: 0, alpha: 0.28) : NSColor(white: 1, alpha: 0.32)
            }
            glass.contentView = hosting
            return clipped(glass)
        }
        let sheet = NSVisualEffectView()
        sheet.material = .popover
        sheet.state = .active
        let container = clipped(sheet)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        return container
    }

    /// The glass samples its full bounds; clip it so nothing outside the rounded corners is blurred.
    private static func clipped(_ view: NSView) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = cornerRadius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        return container
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Shows the panel centered under `anchor`, kept inside the screen's visible area.
    func show(size: NSSize, below anchor: NSRect, on screen: NSScreen) {
        let visible = screen.visibleFrame
        let x = min(max(anchor.midX - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        let y = anchor.minY - size.height - 6
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        closing = false
        contentView?.layer?.removeAnimation(forKey: "close")
        alphaValue = 0
        makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.2 : 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
        if !reduceMotion {
            // Grow out of the menu bar item, settling with a soft spring, as Control Center does.
            let spring = CASpringAnimation(keyPath: "transform")
            spring.fromValue = NSValue(caTransform3D: scaleFromTop(0.9))
            spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            spring.mass = 1
            spring.stiffness = 340
            spring.damping = 27
            spring.duration = spring.settlingDuration
            contentView?.layer?.add(spring, forKey: "open")
        }
        guard !staysOpen else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in Task { @MainActor in self?.dismiss() }
        }
    }

    private var closing = false
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// A scale about the top center of the content, whatever the layer's anchor and orientation.
    private func scaleFromTop(_ scale: CGFloat) -> CATransform3D {
        guard let view = contentView, let layer = view.layer else { return CATransform3DIdentity }
        let bounds = view.bounds
        let pivotX = bounds.midX - layer.anchorPoint.x * bounds.width
        let pivotY = (view.isFlipped ? bounds.minY : bounds.maxY) - layer.anchorPoint.y * bounds.height
        var transform = CATransform3DMakeTranslation(pivotX, pivotY, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -pivotX, -pivotY, 0)
    }

    func dismiss() {
        guard isVisible, !closing else { return }
        closing = true
        if let monitor = outsideClickMonitor { NSEvent.removeMonitor(monitor); outsideClickMonitor = nil }
        lastClosed = Date()
        if !reduceMotion, let layer = contentView?.layer {
            let shrink = CABasicAnimation(keyPath: "transform")
            shrink.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            shrink.toValue = NSValue(caTransform3D: scaleFromTop(0.96))
            shrink.duration = 0.16
            shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
            shrink.fillMode = .forwards
            shrink.isRemovedOnCompletion = false
            layer.add(shrink, forKey: "close")
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                // Reopening during the fade cancels the close.
                guard let self, self.closing else { return }
                self.orderOut(nil)
                self.contentView?.layer?.removeAnimation(forKey: "close")
            }
        })
    }

    override func resignKey() {
        super.resignKey()
        // Menus opened from the panel keep the app active; leaving the app closes the panel.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.staysOpen, !NSApp.isActive else { return }
            self.dismiss()
        }
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }
}
