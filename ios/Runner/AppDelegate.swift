import Flutter
import UIKit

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
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AppleVisionOcrPlugin") {
      registerAppleVisionOcr(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ConfigFileExportPlugin") {
      registerConfigFileExport(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "StorefrontPlugin") {
      registerStorefrontPlugin(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AppleSpeechAsrPlugin") {
      registerAppleSpeechAsr(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BackgroundKeepAlivePlugin") {
      registerBackgroundKeepAlive(with: registrar)
    }
  }
}
