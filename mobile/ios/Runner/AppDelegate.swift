import Flutter
import UIKit

/// Uses the implicit-engine template (Flutter 3.38+ / UIScene lifecycle). On an older Flutter template,
/// call `AutomotiveStore.shared.attach(messenger:)` with `controller.binaryMessenger` from
/// `application(_:didFinishLaunchingWithOptions:)` instead.
@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
        if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CurbWatchAutomotive") {
            AutomotiveStore.shared.attach(messenger: registrar.messenger())
        }
    }
}
