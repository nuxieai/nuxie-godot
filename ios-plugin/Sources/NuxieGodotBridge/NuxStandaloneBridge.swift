import Foundation
import UIKit
import Nux

/// Zero-cloud standalone Nux bridge for Godot iOS players.
internal final class GodotNuxStandaloneBridge: @unchecked Sendable {
  private struct PendingExtern {
    let sessionId: String
    let continuation: CheckedContinuation<NuxExternResult, Never>
  }

  private struct PendingStoreProduct {
    let sessionId: String
    let continuation: CheckedContinuation<Result<NuxStoreProduct?, Error>, Never>
  }

  private struct PendingStoreHas {
    let sessionId: String
    let continuation: CheckedContinuation<Result<Bool, Error>, Never>
  }

  private struct PendingStoreStatus {
    let sessionId: String
    let continuation: CheckedContinuation<NuxStorePurchaseStatus, Never>
  }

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

  @MainActor
  private final class OverlayHostBox {
    var host: OverlayHost?
    func tearDown(immediate: Bool = false) {
      host?.tearDown(immediate: immediate)
      host = nil
    }
  }

  private struct ModalSession {
    let handle: NuxPresentationHandle
    let overlayHost: OverlayHostBox
    var resources: [String: NuxValue]
    let colorScheme: NuxColorSchemeMode
    let registeredExternKeys: Set<NuxExternKey>
    let useDefaultAppAdapter: Bool
    let storeMode: String
    var requestedDismissReason: String?
  }

  private final class OutcomeFlag: @unchecked Sendable {
    var finished = false
  }

  private let emitJSON: @Sendable (String) -> Void
  private let lock = NSLock()
  private var pendingExterns: [String: PendingExtern] = [:]
  private var pendingStoreProducts: [String: PendingStoreProduct] = [:]
  private var pendingStoreHas: [String: PendingStoreHas] = [:]
  private var pendingStoreStatuses: [String: PendingStoreStatus] = [:]
  private var handlerGenerations: [String: Int] = [:]
  private var handlerGenerationOrder: [String] = []
  private static let maxRetainedGenerations = 64

  @MainActor
  private var sessions: [String: ModalSession] = [:]
  @MainActor
  private var canceledBeforePresent: Set<String> = []
  @MainActor
  private var canceledBeforePresentOrder: [String] = []
  private static let maxCanceledBeforePresent = 64

  private func recordHandlerGeneration(sessionId: String, generation: Int) {
    lock.withLock {
      if handlerGenerations[sessionId] == nil {
        handlerGenerationOrder.append(sessionId)
      }
      handlerGenerations[sessionId] = generation
      while handlerGenerationOrder.count > Self.maxRetainedGenerations {
        let evicted = handlerGenerationOrder.removeFirst()
        handlerGenerations.removeValue(forKey: evicted)
      }
    }
  }

  init(emitJSON: @escaping @Sendable (String) -> Void) {
    self.emitJSON = emitJSON
  }

  private func emitStandaloneEvent(name: String, payload: [String: Any]) {
    let envelope: [String: Any] = [
      "standalone": true,
      "name": name,
      "payload": payload,
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: envelope, options: []),
          let json = String(data: data, encoding: .utf8) else {
      return
    }
    emitJSON(json)
  }

  func preload(sourceJson: String) async throws {
    let sourceObj = try Self.decodeJSONObject(sourceJson, label: "source")
    let bundle = try Self.parseBundle(sourceObj)
    _ = try await NuxLoader.shared.load(bundle)
  }

  @MainActor
  func present(startPayloadJson: String) throws {
    let payload = try Self.decodeJSONObject(startPayloadJson, label: "startPayload")
    let overlayHost = OverlayHostBox()
    let parsed = try parseSessionStart(payload, overlayHost: overlayHost)
    if canceledBeforePresent.remove(parsed.sessionId) != nil {
      canceledBeforePresentOrder.removeAll { $0 == parsed.sessionId }
      throw Self.bridgeFailure("cancelled", "Standalone presentation was cancelled before starting.")
    }
    guard let scene = Self.activeWindowScene() else {
      throw Self.bridgeFailure("noHostViewController", "No active iOS window scene is available to present Nux.")
    }
    let hostWindow = OverlayHost(scene: scene)
    guard let hostVC = hostWindow.rootViewController else {
      hostWindow.tearDown(immediate: true)
      throw Self.bridgeFailure("noHostViewController", "Failed to create iOS overlay presenter for Nux.")
    }
    overlayHost.host = hostWindow
    recordHandlerGeneration(sessionId: parsed.sessionId, generation: 0)
    let handle = NuxPresenter.present(
      parsed.bundle,
      from: hostVC,
      configuration: parsed.configuration
    )
    if parsed.outcomeFlag.finished {
      overlayHost.tearDown()
    } else {
      sessions[parsed.sessionId] = ModalSession(
        handle: handle,
        overlayHost: overlayHost,
        resources: parsed.initialResources,
        colorScheme: parsed.colorScheme,
        registeredExternKeys: parsed.registeredExternKeys,
        useDefaultAppAdapter: parsed.useDefaultAppAdapter,
        storeMode: parsed.storeMode,
        requestedDismissReason: nil
      )
    }
  }

  @MainActor
  func updateResources(sessionId: String, resourcesJson: String) throws {
    let rawMap = try Self.decodeJSONObject(resourcesJson, label: "resources")
    let patch = try Self.parseValueMap(rawMap)
    guard var session = sessions[sessionId] else { return }
    for (k, v) in patch {
      session.resources[k] = v
    }
    sessions[sessionId] = session
    session.handle.updateResources(session.resources)
  }

  @MainActor
  func setColorScheme(sessionId: String, colorScheme: String) throws {
    let mode = try Self.parseColorScheme(colorScheme)
    guard let session = sessions[sessionId] else { return }
    if session.colorScheme != mode {
      throw Self.bridgeFailure(
        "unsupportedOperation",
        "iOS modal Nux presentations do not support changing colorScheme after start; pass colorScheme in NuxConfiguration."
      )
    }
  }

  @MainActor
  func updateHandlers(sessionId: String, handlersJson: String) throws {
    let obj = try Self.decodeJSONObject(handlersJson, label: "handlers")
    let sendKeys = try Self.parseWireExternKeys(obj["sendKeys"] as? [[String: Any]] ?? [])
    let sourceKeys = try Self.parseWireExternKeys(obj["sourceKeys"] as? [[String: Any]] ?? [])
    let allKeys = Set(sendKeys).union(sourceKeys)
    guard let session = sessions[sessionId] else { return }
    let useDefaultAppAdapter = (obj["useDefaultAppAdapter"] as? Bool) ?? session.useDefaultAppAdapter
    let storeMode = (obj["storeMode"] as? String) ?? session.storeMode
    try Self.validateStoreMode(storeMode)
    if session.registeredExternKeys != allKeys
      || session.useDefaultAppAdapter != useDefaultAppAdapter
      || session.storeMode != storeMode {
      throw Self.bridgeFailure(
        "unsupportedOperation",
        "iOS modal Nux presentations do not support changing registered extern keys or host adapters after start; swap handler closures with the same keys."
      )
    }
    if let generation = obj["handlerGeneration"] as? Int {
      recordHandlerGeneration(sessionId: sessionId, generation: generation)
    }
  }

  @MainActor
  func dismiss(sessionId: String, reason: String?) async {
    guard var session = sessions[sessionId] else {
      if reason == "present_timeout" && !sessionId.isEmpty {
        if canceledBeforePresent.insert(sessionId).inserted {
          canceledBeforePresentOrder.append(sessionId)
          while canceledBeforePresentOrder.count > Self.maxCanceledBeforePresent {
            let evicted = canceledBeforePresentOrder.removeFirst()
            canceledBeforePresent.remove(evicted)
          }
        }
      }
      return
    }
    let normalizedReason = reason?.isEmpty == false ? reason : nil
    session.requestedDismissReason = normalizedReason
    sessions[sessionId] = session
    await session.handle.dismiss()
    sessions.removeValue(forKey: sessionId)
    session.overlayHost.tearDown()
    cancelPending(sessionId: sessionId, reason: normalizedReason ?? "dismissed")
  }

  func completeExternCall(requestId: String, resultJson: String) {
    let pending = lock.withLock { pendingExterns.removeValue(forKey: requestId) }
    pending?.continuation.resume(returning: Self.parseExternResult(resultJson))
  }

  func completeStoreProduct(requestId: String, responseJson: String) {
    let pending = lock.withLock { pendingStoreProducts.removeValue(forKey: requestId) }
    pending?.continuation.resume(returning: Self.parseStoreProductResponse(responseJson))
  }

  func completeStoreHas(requestId: String, responseJson: String) {
    let pending = lock.withLock { pendingStoreHas.removeValue(forKey: requestId) }
    pending?.continuation.resume(returning: Self.parseStoreHasResponse(responseJson))
  }

  func completeStoreStatus(requestId: String, status: String) {
    let pending = lock.withLock { pendingStoreStatuses.removeValue(forKey: requestId) }
    pending?.continuation.resume(returning: NuxStorePurchaseStatus(rawValue: status) ?? .failed)
  }

  @MainActor
  func cancelAll(reason: String) {
    let (externs, products, hasCalls, statuses) = lock.withLock {
      let snapshot = (
        Array(pendingExterns.values),
        Array(pendingStoreProducts.values),
        Array(pendingStoreHas.values),
        Array(pendingStoreStatuses.values)
      )
      pendingExterns.removeAll()
      pendingStoreProducts.removeAll()
      pendingStoreHas.removeAll()
      pendingStoreStatuses.removeAll()
      handlerGenerations.removeAll()
      handlerGenerationOrder.removeAll()
      return snapshot
    }
    externs.forEach {
      $0.continuation.resume(returning: .failure(code: .refused, reason: reason, message: "Godot bridge detached."))
    }
    products.forEach { $0.continuation.resume(returning: .failure(NuxStoreError.other(reason))) }
    hasCalls.forEach { $0.continuation.resume(returning: .failure(NuxStoreError.other(reason))) }
    statuses.forEach { $0.continuation.resume(returning: .failed) }
    // Tear down active session handles and overlay windows synchronously without
    // calling handle.dismiss() so persisted checkpoints survive scene exit / app quit.
    let activeSessions = Array(sessions.values)
    sessions.removeAll()
    canceledBeforePresent.removeAll()
    canceledBeforePresentOrder.removeAll()
    activeSessions.forEach {
      $0.handle.teardown()
      $0.overlayHost.tearDown(immediate: true)
    }
  }

  private func cancelPending(sessionId: String, reason: String) {
    let (externs, products, hasCalls, statuses) = lock.withLock {
      var matchedExterns: [PendingExtern] = []
      for (k, v) in pendingExterns where v.sessionId == sessionId {
        matchedExterns.append(v); pendingExterns.removeValue(forKey: k)
      }
      var matchedProducts: [PendingStoreProduct] = []
      for (k, v) in pendingStoreProducts where v.sessionId == sessionId {
        matchedProducts.append(v); pendingStoreProducts.removeValue(forKey: k)
      }
      var matchedHas: [PendingStoreHas] = []
      for (k, v) in pendingStoreHas where v.sessionId == sessionId {
        matchedHas.append(v); pendingStoreHas.removeValue(forKey: k)
      }
      var matchedStatuses: [PendingStoreStatus] = []
      for (k, v) in pendingStoreStatuses where v.sessionId == sessionId {
        matchedStatuses.append(v); pendingStoreStatuses.removeValue(forKey: k)
      }
      return (matchedExterns, matchedProducts, matchedHas, matchedStatuses)
    }
    externs.forEach {
      $0.continuation.resume(returning: .failure(code: .refused, reason: reason, message: "Standalone Nux session ended."))
    }
    products.forEach { $0.continuation.resume(returning: .failure(NuxStoreError.other(reason))) }
    hasCalls.forEach { $0.continuation.resume(returning: .failure(NuxStoreError.other(reason))) }
    statuses.forEach { $0.continuation.resume(returning: .failed) }
  }

  private func invokeExtern(
    sessionId: String,
    kind: String,
    key: NuxExternKey,
    arguments: [String: NuxValue]
  ) async -> NuxExternResult {
    let requestId = UUID().uuidString
    let generation = lock.withLock { handlerGenerations[sessionId] ?? 0 }
    var payload: [String: Any] = [
      "requestId": requestId,
      "sessionId": sessionId,
      "kind": kind,
      "name": key.name,
      "awaited": kind == "source",
      "handlerGeneration": generation,
      "arguments": arguments.mapValues(Self.encodeValue),
    ]
    if let library = key.library { payload["library"] = library }
    if kind == "source" {
      payload["expiresAtMs"] = Int64((Date().timeIntervalSince1970 * 1000.0).rounded()) + 30_000
    }
    return await withCheckedContinuation { continuation in
      lock.withLock {
        pendingExterns[requestId] = PendingExtern(sessionId: sessionId, continuation: continuation)
      }
      emitStandaloneEvent(name: "nuxExternCall", payload: payload)
      Task { [weak self] in
        try? await Task.sleep(nanoseconds: 30_000_000_000)
        guard let self else { return }
        let expired = self.lock.withLock { self.pendingExterns.removeValue(forKey: requestId) }
        expired?.continuation.resume(returning: .failure(
          code: .timeout,
          reason: "extern_timeout",
          message: "Godot handler for \(key.displayName) timed out."
        ))
      }
    }
  }

  fileprivate func requestStoreProduct(sessionId: String, productId: String) async throws -> NuxStoreProduct? {
    let requestId = UUID().uuidString
    let generation = lock.withLock { handlerGenerations[sessionId] ?? 0 }
    let result: Result<NuxStoreProduct?, Error> = await withCheckedContinuation { continuation in
      lock.withLock {
        pendingStoreProducts[requestId] = PendingStoreProduct(sessionId: sessionId, continuation: continuation)
      }
      emitStandaloneEvent(name: "nuxStoreRequest", payload: [
        "requestId": requestId,
        "sessionId": sessionId,
        "operation": "product",
        "productId": productId,
        "handlerGeneration": generation,
        "expiresAtMs": Int64((Date().timeIntervalSince1970 * 1000.0).rounded()) + 30_000,
      ])
      Task { [weak self] in
        try? await Task.sleep(nanoseconds: 30_000_000_000)
        guard let self else { return }
        let expired = self.lock.withLock { self.pendingStoreProducts.removeValue(forKey: requestId) }
        expired?.continuation.resume(returning: .failure(NuxStoreError.timeout))
      }
    }
    return try result.get()
  }

  fileprivate func requestStoreHas(sessionId: String, productId: String) async throws -> Bool {
    let requestId = UUID().uuidString
    let generation = lock.withLock { handlerGenerations[sessionId] ?? 0 }
    let result: Result<Bool, Error> = await withCheckedContinuation { continuation in
      lock.withLock {
        pendingStoreHas[requestId] = PendingStoreHas(sessionId: sessionId, continuation: continuation)
      }
      emitStandaloneEvent(name: "nuxStoreRequest", payload: [
        "requestId": requestId,
        "sessionId": sessionId,
        "operation": "has",
        "productId": productId,
        "handlerGeneration": generation,
        "expiresAtMs": Int64((Date().timeIntervalSince1970 * 1000.0).rounded()) + 30_000,
      ])
      Task { [weak self] in
        try? await Task.sleep(nanoseconds: 30_000_000_000)
        guard let self else { return }
        let expired = self.lock.withLock { self.pendingStoreHas.removeValue(forKey: requestId) }
        expired?.continuation.resume(returning: .failure(NuxStoreError.timeout))
      }
    }
    return try result.get()
  }

  fileprivate func requestStoreStatus(sessionId: String, operation: String, productId: String?) async -> NuxStorePurchaseStatus {
    let requestId = UUID().uuidString
    let generation = lock.withLock { handlerGenerations[sessionId] ?? 0 }
    var payload: [String: Any] = [
      "requestId": requestId,
      "sessionId": sessionId,
      "operation": operation,
      "handlerGeneration": generation,
      "expiresAtMs": Int64((Date().timeIntervalSince1970 * 1000.0).rounded()) + 120_000,
    ]
    if let productId { payload["productId"] = productId }
    return await withCheckedContinuation { continuation in
      lock.withLock {
        pendingStoreStatuses[requestId] = PendingStoreStatus(sessionId: sessionId, continuation: continuation)
      }
      emitStandaloneEvent(name: "nuxStoreRequest", payload: payload)
      Task { [weak self] in
        try? await Task.sleep(nanoseconds: 120_000_000_000)
        guard let self else { return }
        let expired = self.lock.withLock { self.pendingStoreStatuses.removeValue(forKey: requestId) }
        expired?.continuation.resume(returning: .failed)
      }
    }
  }

  private struct ParsedSessionStart {
    let sessionId: String
    let bundle: NuxBundle
    let configuration: NuxConfiguration
    let initialResources: [String: NuxValue]
    let colorScheme: NuxColorSchemeMode
    let registeredExternKeys: Set<NuxExternKey>
    let useDefaultAppAdapter: Bool
    let storeMode: String
    let outcomeFlag: OutcomeFlag
  }

  @MainActor
  private func parseSessionStart(_ payload: [String: Any], overlayHost: OverlayHostBox) throws -> ParsedSessionStart {
    guard let sessionId = payload["sessionId"] as? String, !sessionId.isEmpty else {
      throw Self.bridgeFailure("invalidArgument", "Missing standalone sessionId.")
    }
    guard let sourceObj = payload["source"] as? [String: Any] else {
      throw Self.bridgeFailure("invalidArgument", "Missing standalone source.")
    }
    let bundle = try Self.parseBundle(sourceObj)
    let resources = try (payload["resources"] as? [String: Any]).map(Self.parseValueMap) ?? [:]
    let startEvent = payload["startEvent"] as? String
    let startArguments = try (payload["startArguments"] as? [String: Any]).map(Self.parseValueMap) ?? [:]
    let presentationMode = try Self.parsePresentationMode(payload["presentationMode"] as? String ?? "automatic")
    let colorScheme = try Self.parseColorScheme(payload["colorScheme"] as? String ?? "system")
    let persistenceURL = (payload["persistencePath"] as? String).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    let useDefaultAppAdapter = (payload["useDefaultAppAdapter"] as? Bool) ?? true
    let storeMode = (payload["storeMode"] as? String) ?? "default"
    let sendKeys = try Self.parseWireExternKeys(payload["sendKeys"] as? [[String: Any]] ?? [])
    let sourceKeys = try Self.parseWireExternKeys(payload["sourceKeys"] as? [[String: Any]] ?? [])
    let orderedKeys = Self.uniqueOrderedKeys(sendKeys, sourceKeys)
    let outcomeFlag = OutcomeFlag()

    let configuration = NuxConfiguration(
      resources: resources,
      startEvent: startEvent,
      startArguments: startArguments,
      presentationMode: presentationMode,
      colorScheme: colorScheme,
      persistenceURL: persistenceURL,
      loader: NuxLoader.shared,
      app: useDefaultAppAdapter ? NuxDefaultAppAdapter() : nil,
      store: try makeStoreDelegate(sessionId: sessionId, storeMode: storeMode),
      // Register the union of keys in both maps so native router fallback preserves call-site `awaited` polarity.
      sendHandlers: makeExternHandlers(sessionId: sessionId, kind: "send", keys: orderedKeys),
      sourceHandlers: makeExternHandlers(sessionId: sessionId, kind: "source", keys: orderedKeys),
      onOutcome: { [weak self] outcome in
        outcomeFlag.finished = true
        overlayHost.tearDown()
        guard let self else { return }
        let removed = self.sessions.removeValue(forKey: sessionId)
        self.cancelPending(sessionId: sessionId, reason: "session_ended")
        self.emitStandaloneEvent(
          name: "nuxOutcome",
          payload: Self.encodeOutcomePayload(
            sessionId: sessionId,
            outcome: outcome,
            fallbackDismissReason: removed?.requestedDismissReason
          )
        )
      }
    )
    return ParsedSessionStart(
      sessionId: sessionId,
      bundle: bundle,
      configuration: configuration,
      initialResources: resources,
      colorScheme: colorScheme,
      registeredExternKeys: Set(orderedKeys),
      useDefaultAppAdapter: useDefaultAppAdapter,
      storeMode: storeMode,
      outcomeFlag: outcomeFlag
    )
  }

  private static func uniqueOrderedKeys(_ first: [NuxExternKey], _ second: [NuxExternKey]) -> [NuxExternKey] {
    var seen: Set<NuxExternKey> = []
    var ordered: [NuxExternKey] = []
    for key in first where seen.insert(key).inserted { ordered.append(key) }
    for key in second where seen.insert(key).inserted { ordered.append(key) }
    return ordered
  }

  private static func validateStoreMode(_ storeMode: String) throws {
    switch storeMode {
    case "default", "disabled", "custom": return
    default: throw bridgeFailure("invalidArgument", "Unknown storeMode '\(storeMode)'.")
    }
  }

  private func makeExternHandlers(
    sessionId: String,
    kind: String,
    keys: [NuxExternKey]
  ) -> [NuxExternKey: NuxExternHandler] {
    var handlers: [NuxExternKey: NuxExternHandler] = [:]
    for key in keys {
      handlers[key] = { [weak self] arguments in
        guard let self else {
          return .failure(code: .refused, reason: "bridge_detached", message: "Godot bridge detached.")
        }
        return await self.invokeExtern(sessionId: sessionId, kind: kind, key: key, arguments: arguments)
      }
    }
    return handlers
  }

  private func makeStoreDelegate(sessionId: String, storeMode: String) throws -> (any NuxStoreDelegate)? {
    switch storeMode {
    case "default": return NuxStoreKitAdapter()
    case "disabled": return nil
    case "custom": return GodotNuxStoreDelegate(sessionId: sessionId, bridge: self)
    default: throw Self.bridgeFailure("invalidArgument", "Unknown storeMode '\(storeMode)'.")
    }
  }

  private static func parseBundle(_ object: [String: Any]) throws -> NuxBundle {
    guard let kind = object["kind"] as? String else {
      throw bridgeFailure("invalidArgument", "Missing NuxSource kind.")
    }
    switch kind {
    case "app_bundle":
      guard let name = object["name"] as? String, !name.isEmpty else {
        throw bridgeFailure("invalidArgument", "Missing app_bundle name.")
      }
      return .appBundle(named: name, in: .main)
    case "directory":
      guard let path = object["path"] as? String, !path.isEmpty else {
        throw bridgeFailure("invalidArgument", "Missing directory path.")
      }
      return .localDirectory(url: URL(fileURLWithPath: path), trust: try parseTrustPolicy(object["trust"] as? [String: Any]))
    case "archive":
      guard let path = object["path"] as? String, !path.isEmpty else {
        throw bridgeFailure("invalidArgument", "Missing archive path.")
      }
      return .archive(url: URL(fileURLWithPath: path), trust: try parseTrustPolicy(object["trust"] as? [String: Any]))
    case "remote":
      guard let urlString = object["url"] as? String, let url = URL(string: urlString) else {
        throw bridgeFailure("invalidURL", "Invalid remote NuxSource URL.")
      }
      let trustObj = object["trust"] as? [String: Any]
      if trustObj?["kind"] as? String == "development",
         (trustObj?["allowLoopbackHttp"] as? Bool) == false,
         url.scheme?.lowercased() == "http" {
        throw bridgeFailure("invalidURL", "Loopback HTTP is disabled by NuxTrustPolicy.development(allowLoopbackHttp: false).")
      }
      return .remote(
        url: url,
        trust: try parseTrustPolicy(trustObj),
        cache: try parseCachePolicy(object["cachePolicy"] as? String ?? "cache_first_then_refresh")
      )
    default:
      throw bridgeFailure("invalidArgument", "Unsupported NuxSource kind '\(kind)'.")
    }
  }

  private static func parseTrustPolicy(_ object: [String: Any]?) throws -> NuxTrustPolicy {
    guard let object, let kind = object["kind"] as? String else {
      throw bridgeFailure("invalidTrustPolicy", "Missing NuxTrustPolicy kind.")
    }
    switch kind {
    case "app_bundle": return .appBundle
    case "development": return .development
    case "unsigned_remote_unsafe": return .unsignedRemoteUnsafe(allowHostExterns: false)
    case "signed":
      guard let entries = object["publicKeys"] as? [[String: Any]], !entries.isEmpty else {
        throw bridgeFailure("invalidTrustPolicy", "Signed policy requires publicKeys.")
      }
      let keys = try entries.map { entry -> NuxPublicKey in
        guard let keyText = entry["key"] as? String else {
          throw bridgeFailure("invalidPublicKey", "Missing public key text.")
        }
        return try NuxPublicKey(id: entry["id"] as? String, nuxpub: keyText)
      }
      guard let bundleId = object["bundleId"] as? String, !bundleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw bridgeFailure("invalidTrustPolicy", "Signed policy requires a non-empty bundleId.")
      }
      let minimumVersion: UInt64?
      if let rawMin = object["minimumVersion"] as? NSNumber {
        guard CFGetTypeID(rawMin) != CFBooleanGetTypeID() else {
          throw bridgeFailure("invalidTrustPolicy", "minimumVersion must be an integer >= 1.")
        }
        let intVal = rawMin.int64Value
        guard intVal >= 1, Double(intVal) == rawMin.doubleValue else {
          throw bridgeFailure("invalidTrustPolicy", "minimumVersion must be >= 1.")
        }
        minimumVersion = UInt64(intVal)
      } else {
        minimumVersion = nil
      }
      let enforceExpiration = (object["enforceExpiration"] as? Bool) ?? true
      let clockSkewMs = (object["clockSkewToleranceMs"] as? NSNumber)?.doubleValue ?? 300_000.0
      guard clockSkewMs.isFinite, clockSkewMs >= 0.0 else {
        throw bridgeFailure("invalidTrustPolicy", "clockSkewToleranceMs must be finite and >= 0.")
      }
      let enforceMonotonic = (object["enforceMonotonicVersion"] as? Bool) ?? false
      let antiRollback: NuxAntiRollbackConfiguration? = enforceMonotonic
        ? NuxAntiRollbackConfiguration(
            trustDomain: object["antiRollbackTrustDomain"] as? String,
            storageURL: (object["watermarkStoragePath"] as? String).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
          )
        : nil
      return .signed(
        publicKeys: keys,
        bundleId: bundleId,
        minimumVersion: minimumVersion,
        enforceExpiration: enforceExpiration,
        clockSkewTolerance: clockSkewMs / 1000.0,
        antiRollback: antiRollback
      )
    default:
      throw bridgeFailure("invalidTrustPolicy", "Unknown NuxTrustPolicy kind '\(kind)'.")
    }
  }

  private static func parseCachePolicy(_ value: String) throws -> NuxCachePolicy {
    switch value {
    case "cache_first_then_refresh": return .cacheFirstThenRefresh
    case "network_first_with_fallback": return .networkFirstWithFallback
    case "cache_only": return .cacheOnly
    default: throw bridgeFailure("invalidArgument", "Unknown NuxCachePolicy '\(value)'.")
    }
  }

  private static func parsePresentationMode(_ value: String) throws -> NuxPresentationMode {
    switch value {
    case "automatic": return .automatic
    case "inline_only":
      throw bridgeFailure(
        "unsupportedOperation",
        "Godot standalone Nux only supports modal presentation ('automatic' or 'native_modals')."
      )
    case "native_modals": return .nativeModals
    default: throw bridgeFailure("invalidArgument", "Unknown NuxPresentationMode '\(value)'.")
    }
  }

  private static func parseColorScheme(_ value: String) throws -> NuxColorSchemeMode {
    switch value {
    case "system": return .system
    case "light": return .light
    case "dark": return .dark
    default: throw bridgeFailure("invalidArgument", "Unknown NuxColorSchemeMode '\(value)'.")
    }
  }

  private static func parseWireExternKeys(_ raw: [[String: Any]]) throws -> [NuxExternKey] {
    try raw.map { entry in
      guard let name = entry["name"] as? String, !name.isEmpty else {
        throw bridgeFailure("invalidArgument", "Extern key requires a non-empty name.")
      }
      return NuxExternKey(library: entry["library"] as? String, name: name)
    }
  }

  private static func decodeJSONObject(_ text: String, label: String) throws -> [String: Any] {
    guard let data = text.data(using: .utf8),
          let obj = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
      throw bridgeFailure("invalidValue", "Expected JSON object for \(label).")
    }
    return obj
  }

  private static func parseValueMap(_ raw: [String: Any]) throws -> [String: NuxValue] {
    var result: [String: NuxValue] = [:]
    for (k, v) in raw { result[k] = try parseValue(v, depth: 0) }
    return result
  }

  private static func parseValue(_ raw: Any, depth: Int) throws -> NuxValue {
    guard depth <= 64 else { throw bridgeFailure("invalidValue", "NuxValue exceeds maximum nesting depth.") }
    guard let obj = raw as? [String: Any], let tag = obj["t"] as? String else {
      throw bridgeFailure("invalidValue", "Malformed tagged NuxValue.")
    }
    switch tag {
    case "null": return .null
    case "bool":
      guard let num = obj["v"] as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else {
        throw bridgeFailure("invalidValue", "Expected bool in tagged NuxValue.")
      }
      return .bool(num.boolValue)
    case "number":
      guard let num = obj["v"] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID(), num.doubleValue.isFinite else {
        throw bridgeFailure("invalidValue", "Expected finite number in tagged NuxValue.")
      }
      return .number(num.doubleValue)
    case "string":
      guard let text = obj["v"] as? String else { throw bridgeFailure("invalidValue", "Expected string in tagged NuxValue.") }
      return .string(text)
    case "duration_ms":
      return .durationMilliseconds(try parseStrictInt64(obj["v"], field: "duration_ms"))
    case "moment_ms":
      return .momentMilliseconds(try parseStrictInt64(obj["v"], field: "moment_ms"))
    case "list":
      guard let items = obj["v"] as? [Any] else { throw bridgeFailure("invalidValue", "Expected array in NuxValue.list.") }
      return .list(try items.map { try parseValue($0, depth: depth + 1) })
    case "record":
      guard let fields = obj["v"] as? [String: Any] else { throw bridgeFailure("invalidValue", "Expected object in NuxValue.record.") }
      var mapped: [String: NuxValue] = [:]
      for (k, v) in fields { mapped[k] = try parseValue(v, depth: depth + 1) }
      return .record(mapped)
    default:
      throw bridgeFailure("invalidValue", "Unknown tagged NuxValue tag '\(tag)'.")
    }
  }

  private static func encodeValue(_ value: NuxValue) -> [String: Any] {
    switch value {
    case .null: return ["t": "null"]
    case .bool(let flag): return ["t": "bool", "v": flag]
    case .number(let num): return ["t": "number", "v": num.isFinite ? num : 0.0]
    case .string(let text): return ["t": "string", "v": text]
    case .durationMilliseconds(let ms): return ["t": "duration_ms", "v": String(ms)]
    case .momentMilliseconds(let ms): return ["t": "moment_ms", "v": String(ms)]
    case .list(let items): return ["t": "list", "v": items.map(encodeValue)]
    case .record(let fields): return ["t": "record", "v": fields.mapValues(encodeValue)]
    }
  }

  private static func parseStrictInt64(_ raw: Any?, field: String) throws -> Int64 {
    if let text = raw as? String, let parsed = Int64(text) {
      return parsed
    }
    if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
      let d = num.doubleValue
      guard d.isFinite, d.rounded(.towardZero) == d else {
        throw bridgeFailure("invalidValue", "Expected integer milliseconds for \(field).")
      }
      return num.int64Value
    }
    throw bridgeFailure("invalidValue", "Expected integer milliseconds for \(field).")
  }

  private static func parseExternResult(_ resultJson: String) -> NuxExternResult {
    guard let obj = try? decodeJSONObject(resultJson, label: "externResult") else {
      return .failure(code: .shape, reason: "invalid_extern_result", message: "Malformed extern result JSON.")
    }
    switch obj["kind"] as? String {
    case "ok":
      guard let valueObj = obj["value"] else { return .ok(nil) }
      do { return .ok(try parseValue(valueObj, depth: 0)) }
      catch { return .failure(code: .shape, reason: "invalid_extern_value", message: error.localizedDescription) }
    case "fields":
      guard let items = obj["fields"] as? [Any] else {
        return .failure(code: .shape, reason: "invalid_extern_fields", message: "Missing extern fields.")
      }
      do { return .fields(try items.map { try parseValue($0, depth: 0) }) }
      catch { return .failure(code: .shape, reason: "invalid_extern_fields", message: error.localizedDescription) }
    default:
      let code = (obj["code"] as? String).flatMap(NuxFailureCode.init(rawValue:)) ?? .error
      return .failure(
        code: code,
        reason: (obj["reason"] as? String) ?? "extern_failed",
        message: (obj["message"] as? String) ?? "Godot extern handler failed."
      )
    }
  }

  private static func parseStoreProductResponse(_ json: String) -> Result<NuxStoreProduct?, Error> {
    guard let obj = try? decodeJSONObject(json, label: "storeProduct") else {
      return .failure(NuxStoreError.other("Malformed store product response."))
    }
    if let errorCode = obj["errorCode"] as? String {
      return .failure(parseStoreError(code: errorCode, message: obj["errorMessage"] as? String))
    }
    guard (obj["found"] as? Bool) == true, let raw = obj["product"] as? [String: Any],
          let id = raw["id"] as? String, let title = raw["title"] as? String, let price = raw["price"] as? String else {
      return .success(nil)
    }
    let offer: NuxStoreOffer? = (raw["offer"] as? [String: Any]).flatMap { rawOffer in
      guard let kind = (rawOffer["kind"] as? String).flatMap(NuxStoreOfferKind.init(rawValue:)) else { return nil }
      return NuxStoreOffer(
        kind: kind,
        price: rawOffer["price"] as? String,
        period: rawOffer["period"] as? String,
        units: (rawOffer["units"] as? NSNumber)?.doubleValue,
        periods: (rawOffer["periods"] as? NSNumber)?.doubleValue,
        eligible: (rawOffer["eligible"] as? Bool) ?? true
      )
    }
    return .success(NuxStoreProduct(
      id: id,
      title: title,
      price: price,
      period: (raw["period"] as? String) ?? "",
      perMonth: raw["perMonth"] as? String,
      owned: (raw["owned"] as? Bool) ?? false,
      offer: offer
    ))
  }

  private static func parseStoreHasResponse(_ json: String) -> Result<Bool, Error> {
    guard let obj = try? decodeJSONObject(json, label: "storeHas") else {
      return .failure(NuxStoreError.other("Malformed store entitlement response."))
    }
    if let errorCode = obj["errorCode"] as? String {
      return .failure(parseStoreError(code: errorCode, message: obj["errorMessage"] as? String))
    }
    return .success((obj["owned"] as? Bool) ?? false)
  }

  private static func parseStoreError(code: String, message: String?) -> NuxStoreError {
    switch code {
    case "offline": return .offline
    case "timeout": return .timeout
    default: return .other(message ?? "Store lookup failed.")
    }
  }

  private static func encodeOutcomePayload(
    sessionId: String,
    outcome: NuxOutcome,
    fallbackDismissReason: String? = nil
  ) -> [String: Any] {
    switch outcome {
    case .exited: return ["sessionId": sessionId, "kind": "exited"]
    case .dismissed(let reason):
      var payload: [String: Any] = ["sessionId": sessionId, "kind": "dismissed"]
      if let effectiveReason = reason ?? fallbackDismissReason {
        payload["reason"] = effectiveReason
      }
      return payload
    case .failed(let error):
      let (code, message) = errorCodeAndMessage(error)
      return ["sessionId": sessionId, "kind": "failed", "errorCode": code, "errorMessage": message]
    }
  }

  static func bridgeFailure(_ code: String, _ message: String) -> NSError {
    NSError(domain: "ai.nuxie.godot", code: 1, userInfo: ["code": code, NSLocalizedDescriptionKey: message])
  }

  static func errorCodeAndMessage(_ error: Error) -> (String, String) {
    let nsError = error as NSError
    if let code = nsError.userInfo["code"] as? String { return (code, nsError.localizedDescription) }
    if let nuxError = error as? NuxError {
      let code: String = switch nuxError {
      case .invalidPublicKey: "invalidPublicKey"
      case .invalidTrustPolicy: "invalidTrustPolicy"
      case .bundleNotFound: "bundleNotFound"
      case .outsideAppBundle: "outsideAppBundle"
      case .symlinkRejected: "symlinkRejected"
      case .invalidURL: "invalidURL"
      case .redirectBlocked: "redirectBlocked"
      case .offline: "offline"
      case .networkError: "networkError"
      case .httpStatus: "httpStatus"
      case .missingSignature: "missingSignature"
      case .invalidSignature: "invalidSignature"
      case .invalidManifest: "invalidManifest"
      case .unsupportedPlanFormat: "unsupportedPlanFormat"
      case .unsupportedEngineApi: "unsupportedEngineApi"
      case .bundleIdMismatch: "bundleIdMismatch"
      case .versionTooLow: "versionTooLow"
      case .rollbackRejected: "rollbackRejected"
      case .expired: "expired"
      case .invalidArchive: "invalidArchive"
      case .limitExceeded: "limitExceeded"
      case .integrityMismatch: "integrityMismatch"
      case .invalidShaderAsset: "invalidShaderAsset"
      case .untrustedFeature: "untrustedFeature"
      case .cacheCorrupt: "cacheCorrupt"
      case .cacheMiss: "cacheMiss"
      case .invalidValue: "invalidValue"
      case .ioError: "ioError"
      case .startFailed: "startFailed"
      case .machineFault(let faultCode, _): faultCode
      case .unsupportedPlatform: "unsupportedPlatform"
      }
      return (code, nuxError.errorDescription ?? String(describing: nuxError))
    }
    return ("nuxError", error.localizedDescription)
  }

  @MainActor
  private static func activeWindowScene() -> UIWindowScene? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return scenes.first { $0.activationState == .foregroundActive }
      ?? scenes.first { $0.activationState == .foregroundInactive }
      ?? scenes.first
  }
}

private final class GodotNuxStoreDelegate: NuxStoreDelegate, @unchecked Sendable {
  private let sessionId: String
  private weak var bridge: GodotNuxStandaloneBridge?

  init(sessionId: String, bridge: GodotNuxStandaloneBridge) {
    self.sessionId = sessionId
    self.bridge = bridge
  }

  func product(id: String) async throws -> NuxStoreProduct? {
    guard let bridge else { throw NuxStoreError.other("Godot bridge detached.") }
    return try await bridge.requestStoreProduct(sessionId: sessionId, productId: id)
  }

  func has(id: String) async throws -> Bool {
    guard let bridge else { throw NuxStoreError.other("Godot bridge detached.") }
    return try await bridge.requestStoreHas(sessionId: sessionId, productId: id)
  }

  func purchase(productId: String) async -> NuxStorePurchaseStatus {
    guard let bridge else { return .failed }
    return await bridge.requestStoreStatus(sessionId: sessionId, operation: "purchase", productId: productId)
  }

  func restore() async -> NuxStorePurchaseStatus {
    guard let bridge else { return .failed }
    return await bridge.requestStoreStatus(sessionId: sessionId, operation: "restore", productId: nil)
  }
}
