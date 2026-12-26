import GameController
import SwiftUI
import UIKit

/// GCEventViewController subclass that hosts both the Metal 4K view (CPU cores)
/// and the OpenGL ES 3.0 view (N64 / PSP HW cores), and intercepts Siri Remote
/// Menu/Back + D-pad events so tvOS never exits to Home mid-game.
final class EmulatorHostViewController: GCEventViewController {
    let metalView = RetroMetalView(frame: .zero)
    let glesView = RetroGLESView(frame: .zero)

    var isGameplayFocused: Bool = false {
        didSet {
            controllerUserInteractionEnabled = !isGameplayFocused
            if isGameplayFocused {
                becomeFirstResponder()
            } else {
                resignFirstResponder()
            }
        }
    }
    var remotePlayable: Bool = false
    var onMenuPressed: (() -> Void)?

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        metalView.translatesAutoresizingMaskIntoConstraints = false
        glesView.translatesAutoresizingMaskIntoConstraints = false
        glesView.isHidden = true

        view.addSubview(metalView)
        view.addSubview(glesView)

        NSLayoutConstraint.activate([
            metalView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            metalView.topAnchor.constraint(equalTo: view.topAnchor),
            metalView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            glesView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            glesView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            glesView.topAnchor.constraint(equalTo: view.topAnchor),
            glesView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    func switchToHWRender(_ usesHW: Bool) {
        glesView.isHidden = !usesHW
        metalView.isHidden = usesHW
    }

    func applyVideoSettings(filter: RetroVideoFilter, aspect: RetroAspectMode) {
        metalView.filterMode = filter
        metalView.aspectMode = aspect
        glesView.aspectMode = aspect.rawValue
        glesView.smoothFilter = (filter != .nearest)
    }

    // MARK: - Siri Remote Press Interception

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard isGameplayFocused else {
            super.pressesBegan(presses, with: event)
            return
        }
        var unhandled = Set<UIPress>()
        for press in presses {
            if press.type == .menu {
                // Swallow press-down; open pause menu on release
                continue
            }
            if remotePlayable && RetroInputManager.shared.handleRemotePress(type: press.type, down: true) {
                continue
            }
            if press.type == .upArrow || press.type == .downArrow || press.type == .leftArrow ||
                press.type == .rightArrow || press.type == .select || press.type == .playPause {
                continue
            }
            unhandled.insert(press)
        }
        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard isGameplayFocused else {
            super.pressesEnded(presses, with: event)
            return
        }
        var unhandled = Set<UIPress>()
        for press in presses {
            if press.type == .menu {
                if !RetroInputManager.shared.recentlyPressedGamepadFaceButton {
                    onMenuPressed?()
                }
                continue
            }
            if remotePlayable && RetroInputManager.shared.handleRemotePress(type: press.type, down: false) {
                continue
            }
            if press.type == .upArrow || press.type == .downArrow || press.type == .leftArrow ||
                press.type == .rightArrow || press.type == .select || press.type == .playPause {
                continue
            }
            unhandled.insert(press)
        }
        if !unhandled.isEmpty {
            super.pressesEnded(unhandled, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if isGameplayFocused && remotePlayable {
            for press in presses {
                _ = RetroInputManager.shared.handleRemotePress(type: press.type, down: false)
            }
            return
        }
        super.pressesCancelled(presses, with: event)
    }
}

struct EmulatorCanvasRepresentable: UIViewControllerRepresentable {
    let controller: EmulatorHostViewController
    let isGameplayFocused: Bool
    let remotePlayable: Bool
    let filter: RetroVideoFilter
    let aspect: RetroAspectMode
    let onMenuPressed: () -> Void

    func makeUIViewController(context: Context) -> EmulatorHostViewController {
        controller.isGameplayFocused = isGameplayFocused
        controller.remotePlayable = remotePlayable
        controller.onMenuPressed = onMenuPressed
        controller.applyVideoSettings(filter: filter, aspect: aspect)
        return controller
    }

    func updateUIViewController(_ uiViewController: EmulatorHostViewController, context: Context) {
        uiViewController.isGameplayFocused = isGameplayFocused
        uiViewController.remotePlayable = remotePlayable
        uiViewController.onMenuPressed = onMenuPressed
        uiViewController.applyVideoSettings(filter: filter, aspect: aspect)
    }
}
