import Flutter
import UIKit
import UserNotifications

func registerBackgroundKeepAlive(with registrar: FlutterPluginRegistrar) {
  let channel = FlutterMethodChannel(
    name: "com.xinggue.docmasterPei/background_task",
    binaryMessenger: registrar.messenger()
  )
  let controller = BackgroundKeepAliveController.shared
  channel.setMethodCallHandler { call, result in
    controller.handle(call: call, result: result)
  }
}

private final class BackgroundKeepAliveController {
  static let shared = BackgroundKeepAliveController()

  private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
  private var keepAliveRequested: Bool = false

  private init() {
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleWillEnterForeground),
      name: UIApplication.willEnterForegroundNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleDidEnterBackground),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
  }

  @objc private func handleWillEnterForeground() {
    // 回到前台后若仍有活跃任务，重置过期句柄以便下次进入后台重新获取宽限期
    DispatchQueue.main.async {
      if self.keepAliveRequested {
        self.endBackgroundTaskIfNeeded()
      }
    }
  }

  @objc private func handleDidEnterBackground() {
    DispatchQueue.main.async {
      if self.keepAliveRequested {
        self.beginBackgroundTaskIfNeeded()
      }
    }
  }

  func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startKeepAlive", "updateKeepAlive":
      DispatchQueue.main.async {
        self.keepAliveRequested = true
        self.beginBackgroundTaskIfNeeded()
        result(true)
      }

    case "stopKeepAlive":
      DispatchQueue.main.async {
        self.keepAliveRequested = false
        self.endBackgroundTaskIfNeeded()
        result(true)
      }

    case "showCompletionNotification":
      let args = call.arguments as? [String: Any]
      let id = args?["id"] as? Int ?? 41002
      let title = args?["title"] as? String ?? "任务已完成"
      let body = args?["body"] as? String ?? ""
      scheduleLocalNotification(id: id, title: title, body: body)
      result(true)

    case "getPermissionStatus":
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        let enabled: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
          enabled = true
        default:
          enabled = false
        }
        DispatchQueue.main.async {
          result([
            "notificationsEnabled": enabled,
            "batteryOptimizationIgnored": true,
            "supportsBatteryOptimization": false,
          ])
        }
      }

    case "requestNotificationPermission":
      UNUserNotificationCenter.current().requestAuthorization(
        options: [.alert, .sound, .badge]
      ) { granted, _ in
        DispatchQueue.main.async {
          result(granted)
        }
      }

    case "openNotificationSettings":
      DispatchQueue.main.async {
        let urlString: String
        if #available(iOS 16.0, *) {
          urlString = UIApplication.openNotificationSettingsURLString
        } else {
          urlString = UIApplication.openSettingsURLString
        }
        if let url = URL(string: urlString), UIApplication.shared.canOpenURL(url) {
          UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        result(true)
      }

    case "requestIgnoreBatteryOptimizations":
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func beginBackgroundTaskIfNeeded() {
    guard bgTaskId == .invalid else { return }
    bgTaskId = UIApplication.shared.beginBackgroundTask(
      withName: "peipal.task.keepalive"
    ) { [weak self] in
      DispatchQueue.main.async {
        self?.endBackgroundTaskIfNeeded()
      }
    }
  }

  private func endBackgroundTaskIfNeeded() {
    guard bgTaskId != .invalid else { return }
    let taskId = bgTaskId
    bgTaskId = .invalid
    UIApplication.shared.endBackgroundTask(taskId)
  }

  private func scheduleLocalNotification(id: Int, title: String, body: String) {
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      let allowed: Bool
      switch settings.authorizationStatus {
      case .authorized, .provisional, .ephemeral:
        allowed = true
      default:
        allowed = false
      }
      guard allowed else { return }

      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      content.sound = .default

      let trigger = UNTimeIntervalNotificationTrigger(
        timeInterval: 0.1,
        repeats: false
      )
      let request = UNNotificationRequest(
        identifier: "peipal_task_done_\(id)",
        content: content,
        trigger: trigger
      )
      center.add(request, withCompletionHandler: nil)
    }
  }
}
