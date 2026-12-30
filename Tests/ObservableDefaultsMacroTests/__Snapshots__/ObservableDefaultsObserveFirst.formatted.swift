final class DefaultsObserveFirstFixture {
    var transient: String {
        @storageRestrictions(initializes: _transient)
        init(initialValue) {
            _transient = initialValue
        }
        get {
            access(keyPath: \.transient)
            return _transient
        }
        set {
            // Only set the value if it has changed, reduce the view re-evaluation
            guard shouldSetValue(newValue, _transient) else {
                return
            }
            withMutation(keyPath: \.transient) {
                _transient = newValue
            }
        }
        _modify {
            access(keyPath: \.transient)
            _$observationRegistrar.willSet(self, keyPath: \.transient)
            defer {
                _$observationRegistrar.didSet(self, keyPath: \.transient)
            }
            yield &_transient
        }
    }

    private  var _transient: String = "local"
    var persisted: String {
        get {
            access(keyPath: \.persisted)
            let key = _prefix + "stored_name"
            guard !_isExternalNotificationDisabled,
                let property = _defaultsKeyPathMap[\.persisted],
                !_ignoredKeyPathsForExternalUpdates.contains(\.persisted)
            else {
                return UserDefaultsWrapper.getValue(key, _persisted.readingDefault(differs: shouldSetValue), _userDefaults)
            }
            return _persisted.read({
                UserDefaultsWrapper.getValue(key, _persisted.readingDefault(differs: shouldSetValue), _userDefaults)
            }, recheck: { deferred in
                if deferred {
                    observer?.scheduleCheck(property)
                } else {
                    observer?.check(property)
                }
            }, differs: shouldSetValue)
        }
        set {
            let key = _prefix + "stored_name"
            let currentValue = UserDefaultsWrapper.getValue(key, _persisted.comparisonDefault, _userDefaults)
            guard shouldSetValue(newValue, currentValue) ||
                _persisted.requiresExplicitWrite(currentValue) else {
                return
            }
            if observer == nil || _defaultsKeyPathMap[\.persisted] == nil ||
                _ignoredKeyPathsForExternalUpdates.contains(\.persisted) {
                withMutation(keyPath: \.persisted) {
                    UserDefaultsWrapper.setValue(key, newValue, _userDefaults)
                }
            } else {
                UserDefaultsWrapper.setValue(key, newValue, _userDefaults)
            }
        }
    }

    private let _persisted = _DefaultsObservation<String>("fat")
    var derived: String = "ignore"

    internal let _$observationRegistrar = Observation.ObservationRegistrar()

    internal nonisolated func access<Member>(keyPath: KeyPath<DefaultsObserveFirstFixture, Member>) {
      _$observationRegistrar.access(self, keyPath: keyPath)
    }

    /// Performs a mutation on the specified keyPath and notifies observers.
    /// - Parameters:
    ///   - keyPath: The key path to the property being mutated
    ///   - mutation: The mutation closure to execute
    /// - Returns: The result of the mutation closure
    internal nonisolated func withMutation<Member, T>(keyPath: KeyPath<DefaultsObserveFirstFixture, Member>, _ mutation: () throws -> T) rethrows -> T {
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

    private let _defaultsKeyPathMap: [PartialKeyPath<DefaultsObserveFirstFixture>: String] = [\DefaultsObserveFirstFixture.persisted: "persisted"]
    private var _ignoredKeyPathsForExternalUpdates: [PartialKeyPath<DefaultsObserveFirstFixture>] = []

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
        weak var host: DefaultsObserveFirstFixture?
        private let prefix: String
        private var notificationObserver: NSObjectProtocol?

        init(host: DefaultsObserveFirstFixture, userDefaults: Foundation.UserDefaults, prefix: String, observableKeysBlacklist: [String]) {
            self.host = host
            self.prefix = prefix
            let properties: [String] = ["persisted"]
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
            case "persisted":
                let fullKey = prefix + "stored_name"
                host._persisted.refresh({
                    UserDefaultsWrapper.getValue(fullKey, host._persisted.comparisonDefault, host._userDefaults)
                }, differs: host.shouldSetValue, deferred: deferred, deferCheck: {
                    self.scheduleCheck(property)
                }) {
                    host._$observationRegistrar.withMutation(of: host, keyPath: \.persisted) {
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

    private func observerStarter(observableKeysBlacklist: [PartialKeyPath<DefaultsObserveFirstFixture>] = []) {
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
        ignoredKeyPathsForExternalUpdates: [PartialKeyPath<DefaultsObserveFirstFixture>] = []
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

extension DefaultsObserveFirstFixture: Observation.Observable {
}