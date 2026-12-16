import Foundation
import Combine
#if DEBUG
@_spi(Testing) import Nuxie
#else
import Nuxie
#endif

@objc(NuxieGodotRuntime)
public final class NuxieGodotRuntime: NSObject {
  @objc public var emit: ((String) -> Void)?
  private var session: String?
  private var snapshotSubscription: AnyCancellable?
  private static weak var owner: NuxieGodotRuntime?
  private static var configurationKey: String?
  private static var shutdownOperation: Task<Void, Never>?
  private lazy var purchases = NuxiePurchaseDelegateBridge { [weak self] name, payload in
    Task { @MainActor [weak self] in self?.send(name, payload) }
  }
  @MainActor private lazy var delegate = NuxieDelegateBridge { [weak self] name, payload in self?.send(name, payload) }

  @objc public func invalidate() {
    Task { @MainActor in
      self.snapshotSubscription?.cancel()
      self.purchases.cancelPending()
      self.session = nil
      self.emit = nil
      if Self.owner === self {
        NuxieSDK.shared.delegate = nil
        Self.owner = nil
      }
    }
  }

  @MainActor private func send(_ name: String, _ payload: [String: Any]) {
    guard let session else { return }
    if let json = try? encode(["session": session, "name": name, "payload": payload]) { emit?(json) }
  }

  @MainActor private func snapshot(_ value: FeatureInfo.Snapshot) -> [String: Any] {
    ["identityGeneration": String(value.identityGeneration), "revision": String(value.revision),
     "state": String(describing: value.state), "all": value.all.mapValues(featureAccessDictionary)]
  }

  @objc public func invoke(_ method: String, arguments: [String: Any],
    resolve: @escaping (Any?) -> Void, reject: @escaping (String, String, NSError?) -> Void) {
    Task { @MainActor in
      do {
        if method != "configure" && method != "shutdown" {
          guard Self.owner === self, let session = self.session, arguments["session"] as? String == session else {
            throw failure("sessionExpired", "Configure Nuxie in this Godot runtime before calling its API")
          }
        }
        let sdk = NuxieSDK.shared
        switch method {
        case "configure":
          guard Self.shutdownOperation == nil else { throw failure("lifecycleBusy", "Await native shutdown before configuring") }
          let input = try object(arguments["configuration"])
          guard input["contract"] as? Int == 1 else { throw failure("incompatibleBridge", "Rebuild the app with the matching Nuxie native module") }
          let session = try required(input, "session")
          let apiKey = try required(input, "apiKey")
          var keyInput = input; keyInput.removeValue(forKey: "session")
          let key = try encode(keyInput)
          if let owner = Self.owner, owner !== self { throw failure("engineAlreadyAttached", "Another runtime owns Nuxie") }
          if !sdk.isSetup { Self.configurationKey = nil }
          if let previous = Self.configurationKey, previous != key { throw failure("alreadyConfigured", "Shutdown before changing Nuxie configuration") }
          if sdk.isSetup && Self.configurationKey == nil { throw failure("alreadyConfigured", "Nuxie was configured outside Godot") }
          Self.owner = self
          self.session = session
          self.purchases.cancelPending()
          self.snapshotSubscription?.cancel()
          let config = NuxieConfiguration(apiKey: apiKey)
          config.environment = input["environment"] as? String == "development" ? .development : .production
          switch input["logLevel"] as? String {
          case "verbose": config.logLevel = .verbose
          case "debug": config.logLevel = .debug
          case "info": config.logLevel = .info
          case "error": config.logLevel = .error
          case "none": config.logLevel = .none
          default: config.logLevel = .warning
          }
          config.experiencesEnabled = input["experiencesEnabled"] as? Bool ?? true
          config.purchaseHandlingMode = input["purchaseHandlingMode"] as? String == "observer" ? .observer : .full
          config.purchaseDelegate = input["externalBilling"] as? Bool == true ? self.purchases : nil
#if DEBUG
          if let endpoint = ProcessInfo.processInfo.environment["NUXIE_GODOT_API_ENDPOINT"], let url = URL(string: endpoint) {
            config.testingOverrides.apiEndpoint = url
          }
#endif
          sdk.delegate = self.delegate
          if sdk.isSetup { sdk.setPurchaseDelegate(config.purchaseDelegate) }
          else { try sdk.setup(with: config) }
          Self.configurationKey = key
          self.snapshotSubscription = sdk.features.$snapshot.sink { [weak self] value in
            guard let self else { return }
            self.send("features", self.snapshot(value))
          }
          resolve(try encode(["contract": 1, "session": session, "nativeVersion": sdk.version,
            "snapshot": self.snapshot(sdk.features.snapshot)]))
        case "shutdown":
          let requestedSession = try required(arguments, "session")
          if let operation = Self.shutdownOperation {
            await operation.value
            resolve(nil)
            break
          }
          if Self.owner == nil && Self.configurationKey == nil && !sdk.isSetup {
            self.session = nil
            resolve(nil)
            break
          }
          // A destroyed engine leaves Godot's native setup alive without an owner.
          // Its replacement may claim teardown, but never another live engine's setup.
          if Self.owner == nil && Self.configurationKey != nil {
            Self.owner = self
            self.session = requestedSession
          }
          guard Self.owner === self, self.session == requestedSession else {
            throw failure("sessionExpired", "This runtime does not own the native setup")
          }
          self.snapshotSubscription?.cancel()
          self.purchases.cancelPending()
          let operation = Task { @MainActor in
            await sdk.shutdown()
            sdk.delegate = nil
            self.session = nil; Self.owner = nil; Self.configurationKey = nil
            Self.shutdownOperation = nil
          }
          Self.shutdownOperation = operation
          await operation.value
          resolve(nil)
        case "identify":
          let options = try object(arguments["properties"])
          sdk.identify(try required(arguments, "customerId"), userProperties: options["properties"] as? [String: Any],
            userPropertiesSetOnce: options["propertiesSetOnce"] as? [String: Any])
          resolve(try encode(self.snapshot(sdk.features.snapshot)))
        case "reset": await sdk.reset(); resolve(try encode(self.snapshot(sdk.features.snapshot)))
        case "getIdentity": resolve(try encode(["distinctId": sdk.getDistinctId(), "anonymousId": sdk.getAnonymousId(), "isIdentified": sdk.isIdentified]))
        case "trigger": sdk.trigger(try required(arguments, "event"), properties: try object(arguments["properties"])); resolve(nil)
        case "dismiss": await sdk.dismiss(); resolve(nil)
        case "navigate":
          guard let url = URL(string: try required(arguments, "url")) else {
            throw failure("invalidArgument", "Invalid navigation URL")
          }
          resolve(try encode(["handled": sdk.navigate(to: url)]))
        case "hasFeature":
          let options = try object(arguments["options"])
          let requiredBalance = try positiveInt(options["requiredBalance"], defaultValue: 1, name: "requiredBalance")
          let refresh = options["refresh"] as? Bool ?? false
          let access = try await sdk.hasFeature(
            try required(arguments, "featureId"),
            requiredBalance: requiredBalance,
            refresh: refresh
          )
          resolve(try encode(featureAccessDictionary(access)))
        case "spendFeature":
          let options = try object(arguments["options"])
          let amount = try positiveInt(options["amount"], defaultValue: 1, name: "amount")
          let operation = try required(options, "operation")
          let result = try await sdk.spendFeature(
            try required(arguments, "featureId"),
            amount: amount,
            operation: operation
          )
          resolve(try encode(spendResultDictionary(result)))
        case "refreshFeatures":
          let features = try await sdk.refreshFeatures()
          resolve(try encode(["all": features.mapValues(featureAccessDictionary)]))
        case "completePurchase": self.purchases.completePurchase(requestId: try required(arguments, "requestId"), payload: try object(arguments["result"])); resolve(nil)
        case "completeRestore": self.purchases.completeRestore(requestId: try required(arguments, "requestId"), payload: try object(arguments["result"])); resolve(nil)
        default: throw failure("invalidMethod", "Unsupported bridge method")
        }
      } catch {
        if method == "configure", !NuxieSDK.shared.isSetup {
          self.snapshotSubscription?.cancel(); self.purchases.cancelPending()
          self.session = nil
          if Self.owner === self { Self.owner = nil; NuxieSDK.shared.delegate = nil }
        }
        let error = error as NSError
        reject(error.userInfo["code"] as? String ?? "nativeError", error.localizedDescription, error)
      }
    }
  }
}

private func failure(_ code: String, _ message: String) -> NSError {
  NSError(domain: "ai.nuxie.godot", code: 1, userInfo: ["code": code, NSLocalizedDescriptionKey: message])
}
private func required(_ object: [String: Any], _ key: String) throws -> String {
  guard let value = object[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
    throw failure("invalidArgument", "Missing or empty \(key)")
  }
  return value
}
private func object(_ raw: Any?) throws -> [String: Any] {
  guard let raw = raw as? String, let data = raw.data(using: .utf8),
    let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
    throw failure("invalidArgument", "Expected a JSON object")
  }
  return value
}
private func positiveInt(_ raw: Any?, defaultValue: Int, name: String) throws -> Int {
  guard let raw, !(raw is NSNull) else { return defaultValue }
  if let number = raw as? NSNumber {
    if CFGetTypeID(number) == CFBooleanGetTypeID() {
      throw failure("invalidArgument", "Expected an integer for \(name)")
    }
    let doubleValue = number.doubleValue
    guard doubleValue.isFinite, doubleValue.rounded(.towardZero) == doubleValue,
          doubleValue >= 1, doubleValue <= Double(Int32.max) else {
      throw failure("invalidArgument", "Expected a positive 32-bit integer for \(name)")
    }
    return Int(doubleValue)
  }
  throw failure("invalidArgument", "Expected a positive 32-bit integer for \(name)")
}
private func encode(_ value: [String: Any]) throws -> String {
  String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
}
