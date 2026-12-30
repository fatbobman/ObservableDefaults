import SwiftSyntax
import SwiftSyntaxBuilder

// Defaults observation needs both the generated observer class and the starter that
// translates ignored key paths into property names, so the helper returns both members.
func makeDefaultsObserverMembers(
    className: IdentifierPatternSyntax,
    caseCode: String,
    monitoredKeysLiteral: String,
    hasMainActor: Bool,
    limitToInstance: Bool,
    defaultIsolationIsMainActor: Bool,
    metas: [PersistedPropertyMeta]
) -> [DeclSyntax] {
    let deliver =
        hasMainActor
        ? "MainActor.assumeIsolated { for key in keys { self.check(key) } }"
        : "for key in keys { self.check(key) }"
    let observerSyntax: DeclSyntax =
        if metas.isEmpty {
            """
            private var observer: DefaultsObservation?

            private final class DefaultsObservation {
                func check(_ property: String) {}
                func scheduleCheck(_ property: String) {}
            }
            """
        } else {
            """
            private var observer: DefaultsObservation?

            private final class DefaultsObservation: @unchecked Sendable {
                weak var host: \(className)?
                private let prefix: String
                private var notificationObserver: NSObjectProtocol?

                init(host: \(className), userDefaults: Foundation.UserDefaults, prefix: String, observableKeysBlacklist: [String]) {
                    self.host = host
                    self.prefix = prefix
                    let properties: [String] = [\(raw: monitoredKeysLiteral)]
                    let keys = properties.filter { !observableKeysBlacklist.contains($0) }
                    notificationObserver = NotificationCenter.default.addObserver(
                        forName: UserDefaults.didChangeNotification,
                        object: \(raw: limitToInstance ? "userDefaults" : "nil"),
                        queue: \(raw: hasMainActor ? ".main" : "nil")
                    ) { [weak self] _ in
                        guard let self else { return }
                        \(raw: deliver)
                    }
                }

                func scheduleCheck(_ key: String) {
                    OperationQueue.main.addOperation { [weak self] in
                        guard let self else { return }
                        MainActor.assumeIsolated { self.check(key, deferred: true) }
                    }
                }

                func check(_ property: String, deferred: Bool = false) {
                    guard let host else { return }
                    switch property {
                    \(raw: caseCode)
                    default:
                        break
                    }
                }

                \(raw: defaultIsolationIsMainActor ? "@MainActor " : "")deinit {
                    if let observer = notificationObserver {
                        NotificationCenter.default.removeObserver(observer)
                    }
                }
            }
            """
        }

    let observerStarterSyntax: DeclSyntax =
        if metas.isEmpty {
            """
            private func observerStarter(observableKeysBlacklist: [PartialKeyPath<\(raw: className)>] = []) {
                // No statically mapped properties to observe.
            }
            """
        } else {
            """
            private func observerStarter(observableKeysBlacklist: [PartialKeyPath<\(raw: className)>] = []) {
                guard !_isExternalNotificationDisabled,
                    ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1"
                else { return }
                _ignoredKeyPathsForExternalUpdates = observableKeysBlacklist
                let keyList = observableKeysBlacklist.compactMap { _defaultsKeyPathMap[$0] }
                observer = DefaultsObservation(host: self, userDefaults: _userDefaults, prefix: _prefix, observableKeysBlacklist: keyList)
            }
            """
        }

    return [observerSyntax, observerStarterSyntax]
}

// Cloud observation only needs the observer class itself because initialization is
// handled directly by the generated init in ObservableCloudMacro.
func makeCloudObserverSyntax(
    className: IdentifierPatternSyntax,
    caseCode: String,
    hasMainActor: Bool,
    defaultIsolationIsMainActor: Bool
) -> DeclSyntax {
    if hasMainActor {
        return
            """
            private var _cloudObserver: CloudObservation?

            /// Manages NSUbiquitousKeyValueStore change observation for external cloud updates.
            ///
            /// It ensures that the observer is properly registered and deregistered when the instance is created and destroyed.
            private final class CloudObservation: @unchecked Sendable {
                weak var host: \(className)?
                let prefix: String
                private var notificationObserver: NSObjectProtocol?

                /// Initializes the observation with the specified parameters.
                /// - Parameters:
                ///   - host: The host instance to observe
                ///   - prefix: The prefix for the NSUbiquitousKeyValueStore keys
                init(host: \(className), prefix: String) {
                    self.host = host
                    self.prefix = prefix

                    notificationObserver = NotificationCenter.default
                        .addObserver(
                            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                            object: nil,
                            queue: .main
                        ) { [weak host, prefix] notification in
                            guard let host else { return }
                            
                            guard let userInfo = notification.userInfo,
                                let changedKeys = userInfo[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
                            else {
                                return
                            }

                            for key in changedKeys {
                                switch key {
                                \(raw: caseCode)
                                default:
                                    break
                                }
                            }
                        }
                }

                \(raw: defaultIsolationIsMainActor ? "@MainActor" : "")
                deinit {
                    if let observer = notificationObserver {
                        NotificationCenter.default.removeObserver(observer)
                    }
                }
            }
            """
    } else {
        return
            """
            private var _cloudObserver: CloudObservation?

            /// Manages NSUbiquitousKeyValueStore change observation for external cloud updates.
            ///
            /// It ensures that the observer is properly registered and deregistered when the instance is created and destroyed.
            private final class CloudObservation: @unchecked Sendable {
                weak var host: \(className)?
                let prefix: String
                private var notificationObserver: NSObjectProtocol?

                /// Initializes the observation with the specified parameters.
                /// - Parameters:
                ///   - host: The host instance to observe
                ///   - prefix: The prefix for the NSUbiquitousKeyValueStore keys
                init(host: \(className), prefix: String) {
                    self.host = host
                    self.prefix = prefix
                    notificationObserver = NotificationCenter.default
                        .addObserver(
                            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                            object: nil,
                            queue: nil,
                            using: { [weak self] notification in
                                self?.cloudStoreDidChange(notification)
                            })
                }

                /// Handles cloud store changes from external sources.
                /// - Parameter notification: The notification containing changed keys information
                @Sendable
                private func cloudStoreDidChange(_ notification: Foundation.Notification) {
                    guard let host else { return }

                    guard let userInfo = notification.userInfo,
                        let changedKeys = userInfo[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
                    else {
                        return
                    }

                    for key in changedKeys {
                        switch key {
                            \(raw: caseCode)
                            default:
                                break
                        }
                    }
                }

                deinit {
                    if let observer = notificationObserver {
                        NotificationCenter.default.removeObserver(observer)
                    }
                }
            }
            """
    }
}
