import Flutter
import UIKit

/// Phone window scene. The CarPlay scene is `CarPlay/CarPlaySceneDelegate.swift`.
///
/// Privacy (finding 10): iOS takes a screenshot of the window when the app leaves the screen and shows it in the app
/// switcher. The map, the vault, plates, tickets and saved places must not be readable there. When the scene is about to
/// resign active (home gesture, app switcher, notification centre, incoming call) a full-window blur is placed over the
/// content BEFORE iOS takes the snapshot, and it is removed when the scene is active again. This is the iOS counterpart of
/// Android's FLAG_SECURE (`ScreenSecurity` on the Dart side). It covers every screen, not only the sensitive ones: the
/// snapshot is taken of whatever is showing, and a blanket cover cannot miss a screen added later.
///
/// NOT compiled or run in the authoring environment (no Xcode). It uses only UIKit API that has existed since iOS 10 and
/// the two UIWindowSceneDelegate callbacks that FlutterSceneDelegate (Flutter 3.38) declares; both `super` calls keep
/// Flutter's own lifecycle forwarding intact.
class SceneDelegate: FlutterSceneDelegate {
    private static let coverTag = 0x43575043 // "CWPC": find our own view again, never add two

    override func sceneWillResignActive(_ scene: UIScene) {
        showPrivacyCover()
        super.sceneWillResignActive(scene)
    }

    override func sceneDidBecomeActive(_ scene: UIScene) {
        super.sceneDidBecomeActive(scene)
        hidePrivacyCover()
    }

    private func showPrivacyCover() {
        guard let window = self.window, window.viewWithTag(SceneDelegate.coverTag) == nil else { return }
        let cover = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        cover.tag = SceneDelegate.coverTag
        cover.frame = window.bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.isUserInteractionEnabled = false
        window.addSubview(cover)
    }

    private func hidePrivacyCover() {
        self.window?.viewWithTag(SceneDelegate.coverTag)?.removeFromSuperview()
    }
}
