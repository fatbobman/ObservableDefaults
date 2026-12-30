final class DefaultsBasicFixture {
    var name: String {
        get {
            access(keyPath: \.name)
            let key = _prefix + "name"
            guard !_isExternalNotificationDisabled,
                let property = _defaultsKeyPathMap[\.name],
                !_ignoredKeyPathsForExternalUpdates.contains(\.name)
            else {
                return UserDefaultsWrapper.getValue(key, _name.readingDefault(differs: shouldSetValue), _userDefaults)
            }
            return _name.read({
                UserDefaultsWrapper.getValue(key, _name.readingDefault(differs: shouldSetValue), _userDefaults)
            }, recheck: { deferred in
                if deferred {
                    observer?.scheduleCheck(property)
                } else {
                    observer?.check(property)
                }
            }, differs: shouldSetValue)
        }
        set {
            let key = _prefix + "name"
            let currentValue = UserDefaultsWrapper.getValue(key, _name.comparisonDefault, _userDefaults)
            guard shouldSetValue(newValue, currentValue) ||
                _name.requiresExplicitWrite(currentValue) else {
                return
            }
            if observer == nil || _defaultsKeyPathMap[\.name] == nil ||
                _ignoredKeyPathsForExternalUpdates.contains(\.name) {
                withMutation(keyPath: \.name) {
                    UserDefaultsWrapper.setValue(key, newValue, _userDefaults)
                }
            } else {
                UserDefaultsWrapper.setValue(key, newValue, _userDefaults)
            }
        }
    }

    private let _name = _DefaultsObservation<String>("fat")
    var age: Int {
        get {
            access(keyPath: \.age)
            let key = _prefix + "age"
            guard !_isExternalNotificationDisabled,
                let property = _defaultsKeyPathMap[\.age],
                !_ignoredKeyPathsForExternalUpdates.contains(\.age)
            else {
                return UserDefaultsWrapper.getValue(key, _age.readingDefault(differs: shouldSetValue), _userDefaults)
            }
            return _age.read({
                UserDefaultsWrapper.getValue(key, _age.readingDefault(differs: shouldSetValue), _userDefaults)
            }, recheck: { deferred in
                if deferred {
                    observer?.scheduleCheck(property)
                } else {
                    observer?.check(property)
                }
            }, differs: shouldSetValue)
        }
        set {
            let key = _prefix + "age"
            let currentValue = UserDefaultsWrapper.getValue(key, _age.comparisonDefault, _userDefaults)
            guard shouldSetValue(newValue, currentValue) ||
                _age.requiresExplicitWrite(currentValue) else {
                return
            }
            if observer == nil || _defaultsKeyPathMap[\.age] == nil ||
                _ignoredKeyPathsForExternalUpdates.contains(\.age) {
                withMutation(keyPath: \.age) {
                    UserDefaultsWrapper.setValue(key, newValue, _userDefaults)
                }
            } else {
                UserDefaultsWrapper.setValue(key, newValue, _userDefaults)
            }
        }
    }

    private let _age = _DefaultsObservation<Int>(20)

    internal let _$observationRegistrar = Observation.ObservationRegistrar()

    internal nonisolated func access<Member>(keyPath: KeyPath<DefaultsBasicFixture, Member>) {
      _$observationRegistrar.access(self, keyPath: keyPath)
    }

    /// Performs a mutation on the specified keyPath and notifies observers.
    /// - Parameters:
    ///   - keyPath: The key path to the property being mutated
    ///   - mutation: The mutation closure to execute
    /// - Returns: The result of the mutation closure
    internal nonisolated func withMutation<Member, T>(keyPath: KeyPath<DefaultsBasicFixture, Member>, _ mutation: () throws -> T) rethrows -> T {
      try _$observationRegistrar.withMutation(of: self, keyPath: keyPath, mutation)
    }

    private var _userDefaults: Foundation.UserDefaults = Foundation.UserDefaults.standard

    /// Determines whether the instance responds to UserDefaults modifications made externally.
    /// When set to `true`, the instance ignores notifications from changes made to UserDefaults
    /// by other parts of the application or other processes.
    /// When set to `false`, the instance will respond to all UserDefaults changes, regardless of their origin.
    ///
    /// - Note: This flag is particularly useful in scenarios where you want to avoid
    ///   recursive or unnecessary updates when the instance itself is modifying UserDefaults.
    ///
    /// - Important: Default value is `false`.
    private var _isExternalNotificationDisabled: Bool = false

    /// Prefix for the UserDefaults key. The default value is an empty string.
    /// Note: The prefix must not contain '.' characters.
    private var _prefix: String = ""

    private let _defaultsKeyPathMap: [PartialKeyPath<DefaultsBasicFixture>: String] = [\DefaultsBasicFixture.name: "name", \DefaultsBasicFixture.age: "age"]
    private var _ignoredKeyPathsForExternalUpdates: [PartialKeyPath<DefaultsBasicFixture>] = []

    private nonisolated func shouldSetValue<T>(_ lhs: T, _ rhs: T) -> Bool {
       true
    }

    private nonisolated func shouldSetValue<T: Equatable>(_ lhs: T, _ rhs: T) -> Bool {
       lhs != rhs
    }

    private nonisolated func shouldSetValue<T: AnyObject>(_ lhs: T, _ rhs: T) -> Bool {
       lhs !== rhs
    }

    private nonisolated func shouldSetValue<T: Equatable & AnyObject>(_ lhs: T, _ rhs: T) -> Bool {
        lhs != rhs
    }

    private var observer: DefaultsObservation?

    private final class DefaultsObservation: @unchecked Sendable {
        weak var host: DefaultsBasicFixture?
        private let prefix: String
        private var notificationObserver: NSObjectProtocol?

        init(host: DefaultsBasicFixture, userDefaults: Foundation.UserDefaults, prefix: String, observableKeysBlacklist: [String]) {
            self.host = host
            self.prefix = prefix
            let properties: [String] = ["name", "age"]
            let keys = properties.filter {
                !observableKeysBlacklist.contains($0)
            }
            notificationObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: userDefaults,
                queue: nil
            ) { [weak self] _ in
                guard let self else {
                    return
                }
                for key in keys {
                    self.check(key)
                }
            }
        }

        func scheduleCheck(_ key: String) {
            OperationQueue.main.addOperation { [weak self] in
                guard let self else {
                    return
                }
                MainActor.assumeIsolated {
                    self.check(key, deferred: true)
                }
            }
        }

        func check(_ property: String, deferred: Bool = false) {
            guard let host else {
                return
            }
            switch property {
            case "name":
                let fullKey = prefix + "name"
                host._name.refresh({
                    UserDefaultsWrapper.getValue(fullKey, host._name.comparisonDefault, host._userDefaults)
                }, differs: host.shouldSetValue, deferred: deferred, deferCheck: {
                    self.scheduleCheck(property)
                }) {
                    host._$observationRegistrar.withMutation(of: host, keyPath: \.name) {
                    }
                }
            case "age":
                let fullKey = prefix + "age"
                host._age.refresh({
                    UserDefaultsWrapper.getValue(fullKey, host._age.comparisonDefault, host._userDefaults)
                }, differs: host.shouldSetValue, deferred: deferred, deferCheck: {
                    self.scheduleCheck(property)
                }) {
                    host._$observationRegistrar.withMutation(of: host, keyPath: \.age) {
                    }
                }
            default:
                break
            }
        }

        deinit {
            if let observer = notificationObserver {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    private func observerStarter(observableKeysBlacklist: [PartialKeyPath<DefaultsBasicFixture>] = []) {
        guard !_isExternalNotificationDisabled,
            ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1"
        else {
            return
        }
        _ignoredKeyPathsForExternalUpdates = observableKeysBlacklist
        let keyList = observableKeysBlacklist.compactMap {
            _defaultsKeyPathMap[$0]
        }
        observer = DefaultsObservation(host: self, userDefaults: _userDefaults, prefix: _prefix, observableKeysBlacklist: keyList)
    }

    public init(
        userDefaults: Foundation.UserDefaults? = nil,
        ignoreExternalChanges: Bool? = nil,
        prefix: String? = nil,
        ignoredKeyPathsForExternalUpdates: [PartialKeyPath<DefaultsBasicFixture>] = []
    ) {
        if let userDefaults {
            _userDefaults = userDefaults
        }
        if let ignoreExternalChanges {
            _isExternalNotificationDisabled = ignoreExternalChanges
        }
        if let prefix {
            _prefix = prefix
        }
        assert(!_prefix.contains("."), "Prefix '\(_prefix)' should not contain '.' to avoid KVO issues!")
        if !_isExternalNotificationDisabled {
            observerStarter(observableKeysBlacklist: ignoredKeyPathsForExternalUpdates)
        }
    }
}

extension DefaultsBasicFixture: Observation.Observable {
}