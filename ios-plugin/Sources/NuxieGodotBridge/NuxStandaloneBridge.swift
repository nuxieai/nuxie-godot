import Foundation
import UIKit
import Nux

/// Thin zero-cloud standalone Nux bridge for Godot iOS players, delegating wire codecs
/// and session lifecycle to the shared `Nux.NuxStandaloneBridgeCore`.
internal final class GodotNuxStandaloneBridge: @unchecked Sendable {
  @MainActor
  private final class PassThroughOverlayWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      guard let root = rootViewController else { return nil }
      if root.presentedViewController == nil {
        return nil
      }
      let hit = super.hitTest(point, with: event)
      return (hit === self || hit === root.view) ? nil : hit
    }
  }

  @MainActor
  private final class OverlayHost {
    private var window: UIWindow?
    private weak var previousKeyWindow: UIWindow?
    private var tornDown = false

    init(scene: UIWindowScene) {
      let prev = scene.windows.first(where: { $0.isKeyWindow })
      let win = PassThroughOverlayWindow(windowScene: scene)
      win.frame = scene.coordinateSpace.bounds
      win.windowLevel = .normal + 1
      win.backgroundColor = .clear
      let rootVC = UIViewController()
      rootVC.view.backgroundColor = .clear
      rootVC.view.isOpaque = false
      win.rootViewController = rootVC
      win.isHidden = false
      self.window = win
      self.previousKeyWindow = prev
    }

    var rootViewController: UIViewController? { window?.rootViewController }

    func tearDown(immediate: Bool = false) {
      guard !tornDown else { return }
      tornDown = true
      guard let win = window else {
        previousKeyWindow?.makeKey()
        previousKeyWindow = nil
        return
      }
      let finish: @MainActor () -> Void = { [weak self] in
        win.isHidden = true
        win.rootViewController = nil
        self?.window = nil
        self?.previousKeyWindow?.makeKey()
        self?.previousKeyWindow = nil
      }
      if immediate || win.rootViewController?.presentedViewController == nil {
        finish()
      } else if win.rootViewController?.presentedViewController?.isBeingDismissed == true {
        Task { @MainActor in
          for _ in 0..<25 {
            if win.rootViewController?.presentedViewController == nil { break }
            try? await Task.sleep(nanoseconds: 40_000_000)
          }
          if win.rootViewController?.presentedViewController != nil {
            win.rootViewController?.dismiss(animated: false)
          }
          finish()
        }
      } else {
        win.rootViewController?.dismiss(animated: false, completion: finish)
      }
    }
  }

  internal let core: NuxStandaloneBridgeCore

  init(emitJSON: @escaping @Sendable (String) -> Void) {
    self.core = NuxStandaloneBridgeCore(
      eventSink: { event in
        guard let json = try? event.envelopeJSONString(stringifyInt64: true) else {
          return false
        }
        emitJSON(json)
        return true
      },
      options: NuxStandaloneBridgeOptions(
        bridgeLabel: "Godot",
        trackHandlerGenerations: true,
        modalHostProvider: {
          try Self.makeModalHost()
        }
      )
    )
  }

  func preload(sourceJson: String) async throws {
    try await core.preload(sourceJson: sourceJson)
  }

  @MainActor
  func present(startPayloadJson: String) throws {
    try core.present(startPayloadJson: startPayloadJson)
  }

  @MainActor
  func updateResources(sessionId: String, resourcesJson: String) throws {
    try core.updateResources(sessionId: sessionId, resourcesJson: resourcesJson)
  }

  @MainActor
  func setColorScheme(sessionId: String, colorScheme: String) throws {
    try core.setColorScheme(sessionId: sessionId, colorScheme: colorScheme)
  }

  @MainActor
  func updateHandlers(sessionId: String, handlersJson: String) throws {
    try core.updateHandlers(sessionId: sessionId, handlersJson: handlersJson)
  }

  @MainActor
  func dismiss(sessionId: String, reason: String?) async {
    await core.dismiss(sessionId: sessionId, reason: reason)
  }

  func completeExternCall(requestId: String, resultJson: String) {
    core.completeExternCall(requestId: requestId, resultJson: resultJson)
  }

  func completeStoreProduct(requestId: String, responseJson: String) {
    core.completeStoreProduct(requestId: requestId, responseJson: responseJson)
  }

  func completeStoreHas(requestId: String, responseJson: String) {
    core.completeStoreHas(requestId: requestId, responseJson: responseJson)
  }

  func completeStoreStatus(requestId: String, status: String) {
    core.completeStoreStatus(requestId: requestId, status: status)
  }

  @MainActor
  func cancelAll(reason: String) {
    core.cancelAll(reason: reason)
  }

  static func errorCodeAndMessage(_ error: Error) -> (String, String) {
    let mapped = NuxBridgeWire.errorCodeAndMessage(error)
    return (mapped.code, mapped.message)
  }

  @MainActor
  private static func makeModalHost() throws -> NuxBridgeModalPresentationHost {
    guard let scene = activeWindowScene() else {
      throw NuxBridgeFailure(
        code: "noHostViewController",
        message: "No active iOS window scene is available to present Nux."
      )
    }
    let overlay = OverlayHost(scene: scene)
    guard let rootVC = overlay.rootViewController else {
      overlay.tearDown(immediate: true)
      throw NuxBridgeFailure(
        code: "noHostViewController",
        message: "Failed to create iOS overlay presenter for Nux."
      )
    }
    return NuxBridgeModalPresentationHost(
      viewController: rootVC,
      onTeardown: { immediate in
        overlay.tearDown(immediate: immediate)
      }
    )
  }

  @MainActor
  private static func activeWindowScene() -> UIWindowScene? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return scenes.first { $0.activationState == .foregroundActive }
      ?? scenes.first { $0.activationState == .foregroundInactive }
      ?? scenes.first
  }
}
