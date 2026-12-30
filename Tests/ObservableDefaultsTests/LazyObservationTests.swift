import Foundation
import ObservableDefaults
import Observation
import Testing

@ObservableDefaults
private final class Preferences {
    var flag = true
    var detail: String?
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

// Control delivery independently of the read and write paths.
private final class DeferredDefaults: UserDefaults {
    var reads: [String: Int] = [:]
    var values: [String: Any] = ["flag": false]
    var afterRead: (() -> Void)?

    override func object(forKey key: String) -> Any? {
        reads[key, default: 0] += 1
        let value = values[key]
        let hook = afterRead
        afterRead = nil
        hook?()
        return value
    }

    func deliver() {
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
    }
}

@Suite(.serialized)
struct LazyObservationTests {
    @Test func readOnlyAccessedProperties() {
        let store = DeferredDefaults(suiteName: UUID().uuidString)!
        let model = Preferences(userDefaults: store)
        #expect(store.reads.isEmpty)
        store.deliver()
        #expect(store.reads.isEmpty)
        #expect(!model.flag)
        #expect(store.reads == ["flag": 1])
        store.deliver()
        #expect(store.reads == ["flag": 2])
        #expect(model.detail == nil)
    }

    @Test(arguments: [true, false])
    func returnToSavedValue(local: Bool) {
        let suite = UUID().uuidString
        let first = UserDefaults.getTestInstance(suiteName: suite)
        defer { first.removePersistentDomain(forName: suite) }
        let other = UserDefaults(suiteName: suite)!
        first.set(false, forKey: "flag")
        let model = Preferences(userDefaults: first)
        #expect(!model.flag)
        other.removeObject(forKey: "flag")
        let count = Counter()
        withObservationTracking {
            #expect(model.flag)
        } onChange: {
            count.increment()
        }
        if local { model.flag = false } else { first.set(false, forKey: "flag") }
        #expect(count.value == 1)
        #expect(!model.flag)
        withObservationTracking {
            _ = model.flag
        } onChange: {
            count.increment()
        }
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: first)
        #expect(count.value == 1)
    }

    @Test func delayedNotification() {
        let store = DeferredDefaults(suiteName: UUID().uuidString)!
        let model = Preferences(userDefaults: store)
        let count = Counter()
        withObservationTracking {
            _ = model.flag
        } onChange: {
            count.increment()
        }
        store.values["flag"] = true
        #expect(model.flag)
        #expect(count.value == 0)
        store.deliver()
        #expect(count.value == 1)
        withObservationTracking {
            _ = model.flag
        } onChange: {
            count.increment()
        }
        store.deliver()
        #expect(count.value == 1)
    }

    @Test func notificationDuringFirstRead() {
        let store = DeferredDefaults(suiteName: UUID().uuidString)!
        let model = Preferences(userDefaults: store)
        store.afterRead = {
            store.values["flag"] = true
            store.deliver()
        }
        #expect(model.flag)
    }

    @Test func reentrantNotification() {
        let store = DeferredDefaults(suiteName: UUID().uuidString)!
        let model = Preferences(userDefaults: store)
        let count = Counter()
        withObservationTracking {
            _ = model.flag
        } onChange: {
            count.increment()
        }
        store.values["flag"] = true
        store.afterRead = {
            store.values["flag"] = false
            store.deliver()
        }
        store.deliver()
        withObservationTracking {
            _ = model.flag
        } onChange: {
            count.increment()
        }
        let previous = count.value
        store.deliver()
        #expect(count.value == previous)
    }
}

// Only immutable configuration and UserDefaults are shared between workers.
private final class SharedPreferences: @unchecked Sendable {
    let model: Preferences
    init(_ store: UserDefaults) { model = Preferences(userDefaults: store) }
}

extension LazyObservationTests {
    @Test func concurrentAccess() {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let shared = SharedPreferences(store)
        DispatchQueue.concurrentPerform(iterations: 100) { index in
            if index.isMultiple(of: 3) { shared.model.flag = index.isMultiple(of: 2) }
            _ = shared.model.flag
        }
        let count = Counter()
        withObservationTracking {
            _ = shared.model.flag
        } onChange: {
            count.increment()
        }
        shared.model.flag.toggle()
        #expect(count.value == 1)
        #expect(shared.model.flag == store.bool(forKey: "flag"))
    }

    @Test func callbackCanReadAndWriteAgain() {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let shared = SharedPreferences(store)
        let count = Counter()
        withObservationTracking {
            _ = shared.model.flag
        } onChange: {
            count.increment()
            withObservationTracking {
                _ = shared.model.flag
            } onChange: {
                count.increment()
            }
            shared.model.flag = true
        }
        shared.model.flag = false
        #expect(shared.model.flag)
        #expect(count.value == 2)
    }

    @Test func comparisonCanReadAgain() {
        let state = _DefaultsObservation(false)
        func compare(_ first: Bool, _ second: Bool) -> Bool {
            _ = state.read({ second }, differs: compare)
            return first != second
        }
        _ = state.read({ false }, differs: compare)
        _ = state.read({ true }, differs: compare)
        var changes = 0
        state.refresh({ false }, differs: compare) { changes += 1 }
        #expect(changes == 1)
    }

    @Test func recursiveDeliveryDuringLoad() {
        let state = _DefaultsObservation(false)
        var changes = 0
        var loads = 0
        func load() -> Bool {
            loads += 1
            state.refresh(load, differs: !=) { changes += 1 }
            return false
        }
        #expect(!state.read(load, differs: !=))
        state.refresh(load, differs: !=) { changes += 1 }
        #expect(changes == 0)
        #expect(loads <= 16)
    }
}

@ObservableDefaults(autoInit: false)
private final class ManualPreferences {
    var flag = true

    init(store: UserDefaults, count: Counter) {
        _userDefaults = store
        withObservationTracking {
            _ = flag
        } onChange: {
            count.increment()
        }
        observerStarter()
    }
}

extension LazyObservationTests {
    @Test func startAfterTracking() {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let count = Counter()
        let model = ManualPreferences(store: store, count: count)
        model.flag = false
        #expect(count.value == 1)
    }

    @Test(arguments: [true, false])
    func nestedDelivery(firstRead: Bool) {
        let store = DeferredDefaults(suiteName: UUID().uuidString)!
        let model = Preferences(userDefaults: store)
        let count = Counter()
        if !firstRead {
            withObservationTracking {
                _ = model.flag
            } onChange: {
                count.increment()
            }
        }
        store.afterRead = {
            store.afterRead = {
                store.values["flag"] = true
                store.deliver()
            }
            store.deliver()
        }
        if firstRead {
            #expect(model.flag)
        } else {
            store.deliver()
            #expect(count.value == 1)
        }
    }

    @Test func notificationDuringEquality() {
        let state = _DefaultsObservation(false)
        var changes = 0
        _ = state.read({ false }, differs: !=)
        _ = state.read(
            { false },
            recheck: { _ in
                state.refresh({ false }, differs: !=) { changes += 1 }
            }
        ) { first, second in
            state.refresh({ false }, differs: !=) { changes += 1 }
            return first != second
        }
        #expect(changes == 0)
    }
}

extension LazyObservationTests {
    @MainActor
    @Test(arguments: [8, 15, 16]) func saturatedDeliverySchedulesFinalCheck(echoes: Int) async {
        let store = DeferredDefaults(suiteName: UUID().uuidString)!
        let model = Preferences(userDefaults: store)
        let count = Counter()
        withObservationTracking {
            _ = model.flag
        } onChange: {
            count.increment()
        }
        func changeAfterEchoes(_ remaining: Int) {
            store.afterRead = {
                if remaining == 1 {
                    store.values["flag"] = true
                } else {
                    changeAfterEchoes(remaining - 1)
                }
                store.deliver()
            }
        }
        changeAfterEchoes(echoes)
        store.deliver()
        await withCheckedContinuation { continuation in
            OperationQueue.main.addOperation { continuation.resume() }
        }
        #expect(count.value == 1)
        withObservationTracking {
            #expect(model.flag)
        } onChange: {
            count.increment()
        }
        store.deliver()
        #expect(count.value == 1)
    }
}

@ObservableDefaults
private final class ConditionalDefaults {
    var text: String = if Bool.random() { "a" } else { "b" }
    var number: Int =
        switch Bool.random() {
        case true: 1
        case false: 2
        }
}

extension LazyObservationTests {
    @Test func conditionalInitializers() {
        let model = ConditionalDefaults(userDefaults: .getTestInstance(suiteName: UUID().uuidString))
        #expect(["a", "b"].contains(model.text))
        #expect([1, 2].contains(model.number))
        let original = model.text
        #expect(model.text == original)
    }

    @Test func changedDuringComparison() {
        let state = _DefaultsObservation(false)
        var stored = false
        _ = state.read({ stored }, differs: !=)
        func refresh() {
            state.refresh({ stored }, differs: !=) {}
        }
        let result = state.read({ stored }, recheck: { _ in refresh() }) { first, second in
            if !stored {
                stored = true
                refresh()
            }
            return first != second
        }
        #expect(result == stored)
    }
}

@ObservableDefaults
private final class Aliases {
    var flag = false
    @DefaultsKey(userDefaultsKey: "flag") var other = false
}

private final class LifetimeValue {
    let release: () -> Void
    init(_ release: @escaping () -> Void = {}) { self.release = release }
    deinit { release() }
}

extension LazyObservationTests {
    @Test(arguments: [true, false])
    func independentAliases(ignoreOther: Bool) {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let model = Aliases(userDefaults: store, prefix: "alias_", ignoredKeyPathsForExternalUpdates: ignoreOther ? [\.other] : [])
        let flag = Counter()
        let other = Counter()
        withObservationTracking {
            _ = model.flag
        } onChange: {
            flag.increment()
        }
        withObservationTracking {
            _ = model.other
        } onChange: {
            other.increment()
        }
        model.flag = true
        #expect(flag.value == 1)
        #expect(other.value == (ignoreOther ? 0 : 1))
        #expect(model.other)
    }

    @Test func boundedDeinitReentry() {
        let state = _DefaultsObservation(LifetimeValue())
        var calls = 0
        var depth = 0
        var maxDepth = 0
        var callback: (() -> Void)?
        defer { callback = nil }
        func make() -> LifetimeValue {
            LifetimeValue { if calls < 100 { callback?() } }
        }
        func deliver() {
            calls += 1
            depth += 1
            maxDepth = max(maxDepth, depth)
            state.refresh(make, differs: { _, _ in false }) {}
            depth -= 1
        }
        callback = deliver
        _ = state.read(make, differs: { _, _ in false })
        deliver()
        #expect(calls > 1)
        #expect(maxDepth <= 2)
    }
}

private final class ConcurrentComparison: @unchecked Sendable {
    let state = _DefaultsObservation(false)
    let stored = Counter()
}

extension LazyObservationTests {
    @Test func refreshOverlappingComparison() {
        let probe = ConcurrentComparison()
        _ = probe.state.read({ false }, differs: !=)
        let value = probe.state.read({ probe.stored.value == 0 }) { first, second in
            if first != second {
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    probe.stored.increment()
                    probe.state.refresh({ false }, differs: !=) {}
                    done.signal()
                }
                #expect(done.wait(timeout: .now() + 2) == .success)
            }
            return first != second
        }
        #expect(!value)
    }
}

private final class Payload: Codable, Equatable {
    var flag = false
    static func == (lhs: Payload, rhs: Payload) -> Bool { lhs.flag == rhs.flag }
}

@ObservableDefaults
private final class ReferencePreferences {
    var payload = Payload()
}

@ObservableDefaults
private final class ConditionalMembers {
    #if canImport(Foundation)
        var label /* "quoted" */: String = "previous"
    #endif
}

extension LazyObservationTests {
    @Test(arguments: [true, false], [true, false])
    func mutablePayload(local: Bool, saved: Bool) throws {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        if saved { store.set(try JSONEncoder().encode(Payload()), forKey: "payload") }
        let model = ReferencePreferences(userDefaults: store)
        let count = Counter()
        let payload = withObservationTracking {
            model.payload
        } onChange: {
            count.increment()
        }
        payload.flag = true
        if local {
            model.payload = payload
        } else {
            store.set(try JSONEncoder().encode(payload), forKey: "payload")
        }
        #expect(model.payload.flag)
        #expect(count.value == 1)
    }

    @Test func conditionalMembersStillObserveLocalWrites() {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let model = ConditionalMembers(userDefaults: store)
        let count = Counter()
        withObservationTracking {
            _ = model.label
        } onChange: {
            count.increment()
        }
        model.label = "new"
        #expect(count.value == 1)
        #expect(store.string(forKey: "label") == "new")
    }
}

private final class PartialPayload: Codable, Equatable {
    enum CodingKeys: CodingKey { case flag }
    var label = "unset"
    var flag = false
    init(_ label: String) { self.label = label }
    static func == (lhs: PartialPayload, rhs: PartialPayload) -> Bool {
        lhs.label == rhs.label && lhs.flag == rhs.flag
    }
}

private struct RawFlag: RawRepresentable, Equatable {
    let rawValue: Bool
}

@ObservableDefaults
private final class SamplePreferences {
    var payload = PartialPayload("declared")
    var flag = RawFlag(rawValue: true)
}

extension LazyObservationTests {
    @Test func preserveDeclaredReference() {
        let store = UserDefaults.getTestInstance(suiteName: UUID().uuidString)
        let model = SamplePreferences(userDefaults: store)
        let first = model.payload
        #expect(first.label == "declared")
        #expect(model.payload === first)
        let count = Counter()
        withObservationTracking {
            _ = model.payload
        } onChange: {
            count.increment()
        }
        store.set(1, forKey: "unrelated")
        #expect(count.value == 0)
    }

    @Test func firstCustomReadUsesOneSnapshot() {
        let store = DeferredDefaults(suiteName: UUID().uuidString)!
        let model = SamplePreferences(userDefaults: store)
        store.afterRead = { store.values["flag"] = true }
        let count = Counter()
        let flag = withObservationTracking {
            model.flag
        } onChange: {
            count.increment()
        }
        #expect(!flag.rawValue)
        #expect(store.reads["flag"] == 1)
        store.deliver()
        #expect(count.value == 1)
    }
}

private struct Box: Codable, Equatable { var payload = Payload() }

@ObservableDefaults
private final class LocalReferences {
    var payload = Payload()
    var optional: Payload? = Payload()
    var box = Box()
}

@ObservableCloud
private final class CloudReferences {
    var payload = Payload()
    var optional: Payload? = Payload()
    var box = Box()
}

extension LazyObservationTests {
    private func checkWrite<Model: AnyObject, Value: Codable>(
        _ model: Model, _ path: ReferenceWritableKeyPath<Model, Value>, _ key: String, _ store: UserDefaults,
        _ payload: (Value) -> Payload?
    ) throws {
        let count = Counter()
        let value = withObservationTracking {
            model[keyPath: path]
        } onChange: {
            count.increment()
        }
        payload(value)?.flag = true
        model[keyPath: path] = value
        #expect(count.value == 1)
        let data = try #require(store.data(forKey: key))
        let saved = try JSONDecoder().decode(Value.self, from: data)
        #expect(payload(saved)?.flag == true)
    }

    @Test(arguments: [0, 1, 2])
    func missingReferenceWrite(mode: Int) throws {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let model = LocalReferences(
            userDefaults: store, ignoreExternalChanges: mode == 1,
            ignoredKeyPathsForExternalUpdates: mode == 2 ? [\.payload, \.optional, \.box] : [])
        try checkWrite(model, \.payload, "payload", store) { $0 }
        try checkWrite(model, \.optional, "optional", store) { $0 }
        try checkWrite(model, \.box, "box", store) { $0.payload }
        let restored = LocalReferences(userDefaults: store)
        #expect(restored.payload.flag && restored.optional?.flag == true && restored.box.payload.flag)
        store.removeObject(forKey: "box")
        #expect(!model.box.payload.flag)
    }

    #if swift(>=6.1)
        @Test(.testMode)
        func cloudReferenceWrite() throws {
            let store = UserDefaults.mock
            defer { UserDefaults.clearMock() }
            let model = CloudReferences(developmentMode: false)
            try checkWrite(model, \.payload, "payload", store) { $0 }
            try checkWrite(model, \.optional, "optional", store) { $0 }
            try checkWrite(model, \.box, "box", store) { $0.payload }
            let restored = CloudReferences(developmentMode: false)
            #expect(restored.payload.flag && restored.optional?.flag == true && restored.box.payload.flag)
            store.removeObject(forKey: "box")
            #expect(!model.box.payload.flag)
        }
    #endif
}

private final class IdentityPayload: Codable { var flag = false }

private final class HybridFlag: RawRepresentable, UserDefaultsPropertyListValue, CloudPropertyListValue {
    var rawValue: Bool
    init(rawValue: Bool) { self.rawValue = rawValue }
    static func == (lhs: HybridFlag, rhs: HybridFlag) -> Bool { lhs.rawValue == rhs.rawValue }
}

@ObservableDefaults
private final class MoreLocalReferences {
    var identity = IdentityPayload()
    var label: NSString = NSMutableString(string: "A")
    var hybrid = HybridFlag(rawValue: false)
}

@ObservableCloud
private final class MoreCloudReferences {
    var identity = IdentityPayload()
    var hybrid = HybridFlag(rawValue: false)
}

extension LazyObservationTests {
    @Test(arguments: [0, 1, 2])
    func referenceAssignments(mode: Int) throws {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let model = MoreLocalReferences(
            userDefaults: store, ignoreExternalChanges: mode == 1,
            ignoredKeyPathsForExternalUpdates: mode == 2 ? [\.identity, \.label, \.hybrid] : [])
        let count = Counter()
        let identity = withObservationTracking {
            model.identity
        } onChange: {
            count.increment()
        }
        #expect(model.identity === identity)
        store.set(1, forKey: "other")
        #expect(count.value == 0)
        identity.flag = true
        model.identity = identity
        let label = withObservationTracking {
            model.label
        } onChange: {
            count.increment()
        }
        try #require(label as? NSMutableString).append("B")
        model.label = label
        let hybrid = withObservationTracking {
            model.hybrid
        } onChange: {
            count.increment()
        }
        hybrid.rawValue = true
        model.hybrid = hybrid
        #expect(count.value == 3)
        #expect(store.string(forKey: "label") == "AB")
        #expect(store.bool(forKey: "hybrid"))
        #expect(MoreLocalReferences(userDefaults: store).identity.flag)
    }

    #if swift(>=6.1)
        @Test(.testMode)
        func cloudReferenceAssignments() {
            defer { UserDefaults.clearMock() }
            let model = MoreCloudReferences(developmentMode: false)
            let count = Counter()
            let identity = withObservationTracking {
                model.identity
            } onChange: {
                count.increment()
            }
            identity.flag = true
            model.identity = identity
            let hybrid = withObservationTracking {
                model.hybrid
            } onChange: {
                count.increment()
            }
            hybrid.rawValue = true
            model.hybrid = hybrid
            #expect(count.value == 2)
            let restored = MoreCloudReferences(developmentMode: false)
            #expect(restored.identity.flag)
            #expect(restored.hybrid.rawValue)
        }
    #endif
}

private final class LabelledPayload: Codable, Equatable {
    enum CodingKeys: CodingKey { case flag }
    var label = "unset"
    var flag = false
    init(_ label: String) { self.label = label }
    static func == (lhs: LabelledPayload, rhs: LabelledPayload) -> Bool { lhs.flag == rhs.flag }
}

@ObservableDefaults
private final class CollectionPreferences {
    var labels: [NSString] = [NSMutableString(string: "a")]
    var bytes: [String: NSData] = ["a": NSMutableData()]
    var payload = LabelledPayload("declared")
}

extension LazyObservationTests {
    @Test func collectionLeaves() throws {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let model = CollectionPreferences(userDefaults: store)
        let count = Counter()
        let labels = withObservationTracking {
            model.labels
        } onChange: {
            count.increment()
        }
        try #require(labels.first as? NSMutableString).append("b")
        model.labels = labels
        let bytes = withObservationTracking {
            model.bytes
        } onChange: {
            count.increment()
        }
        try #require(bytes["a"] as? NSMutableData).append(Data([1]))
        model.bytes = bytes
        #expect(count.value == 2)
        let restored = CollectionPreferences(userDefaults: store)
        #expect(restored.labels == ["ab"])
        #expect(restored.bytes["a"] == Data([1]) as NSData)
    }

    @Test func removalPreservesUnencodedFields() {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let model = CollectionPreferences(userDefaults: store)
        for _ in 0..<2 {
            let payload = model.payload
            payload.flag = true
            model.payload = payload
            store.removeObject(forKey: "payload")
            #expect(!model.payload.flag)
            #expect(model.payload.label == "declared")
        }
    }
}

private final class NonFinite: Codable, Equatable {
    var value = Double.infinity
    static func == (lhs: NonFinite, rhs: NonFinite) -> Bool { lhs.value == rhs.value }
}

private struct LabelToken: RawRepresentable, Equatable {
    var rawValue: NSString
}

@ObservableDefaults
private final class ExceptionalDefaults {
    var value = NonFinite()
    var label = LabelToken(rawValue: NSMutableString(string: "A"))
}

@ObservableCloud
private final class ExceptionalCloud {
    var value = NonFinite()
}

extension LazyObservationTests {
    @Test(arguments: [0, 1, 2])
    func editableDefaults(mode: Int) throws {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let model = ExceptionalDefaults(
            userDefaults: store, ignoreExternalChanges: mode == 1,
            ignoredKeyPathsForExternalUpdates: mode == 2 ? [\.value, \.label] : [])
        let count = Counter()
        let value = withObservationTracking {
            model.value
        } onChange: {
            count.increment()
        }
        value.value = 5
        model.value = value
        let label = withObservationTracking {
            model.label
        } onChange: {
            count.increment()
        }
        try #require(label.rawValue as? NSMutableString).append("B")
        model.label = label
        #expect(count.value == 2)
        let restored = ExceptionalDefaults(userDefaults: store)
        #expect(restored.label.rawValue == "AB")
        #expect(restored.value.value == 5)
    }

    #if swift(>=6.1)
        @Test(.testMode)
        func cloudNonFiniteDefault() {
            defer { UserDefaults.clearMock() }
            let model = ExceptionalCloud(developmentMode: false)
            let count = Counter()
            let value = withObservationTracking {
                model.value
            } onChange: {
                count.increment()
            }
            value.value = 5
            model.value = value
            #expect(count.value == 1)
            #expect(ExceptionalCloud(developmentMode: false).value.value == 5)
        }
    #endif

    @Test func nestedReadDuringRoundTrip() {
        let state = _DefaultsObservation(false)
        var changes = 0
        var stored = false
        func deliver() {
            state.refresh({ stored }, differs: !=) { changes += 1 }
        }
        _ = state.read({ stored }, differs: !=)
        var entered = false
        _ = state.read({ stored }, recheck: { _ in deliver() }) { first, second in
            if !entered {
                entered = true
                stored = true
                deliver()
                #expect(state.read({ stored }, differs: !=))
                stored = false
                deliver()
            }
            return first != second
        }
        #expect(changes == 1)
    }
}

private struct CodableToken: RawRepresentable, Equatable, Codable {
    var id: Int
    init(id: Int) { self.id = id }
    init(rawValue: Self) { self = rawValue }
    var rawValue: Self { self }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

private struct IndirectToken: RawRepresentable, Equatable, Codable {
    let rawValue: Payload
}

@ObservableDefaults
private final class TokenPreferences {
    var token = CodableToken(id: 3)
    var indirect = IndirectToken(rawValue: Payload())
}

extension LazyObservationTests {
    @Test func codableWhenRawValueIsNotPropertyList() {
        let suite = UUID().uuidString
        let store = UserDefaults.getTestInstance(suiteName: suite)
        defer { store.removePersistentDomain(forName: suite) }
        let model = TokenPreferences(userDefaults: store)
        #expect(model.token.id == 3)
        model.token = CodableToken(id: 9)
        let count = Counter()
        let token = withObservationTracking {
            model.indirect
        } onChange: {
            count.increment()
        }
        token.rawValue.flag = true
        model.indirect = token
        #expect(count.value == 1)
        let restored = TokenPreferences(userDefaults: store)
        #expect(restored.token.id == 9)
        #expect(restored.indirect.rawValue.flag)
    }

    @Test(arguments: [true, false], [true, false])
    func nestedSample(first: Bool, delayed: Bool) {
        let state = _DefaultsObservation(RawFlag(rawValue: false))
        var changes = 0
        var stored = RawFlag(rawValue: false)
        func deliver() { state.refresh({ stored }, differs: !=) { changes += 1 } }
        if !first { _ = state.read({ stored }, differs: !=) }
        var entered = false
        _ = state.read({ stored }, recheck: { _ in deliver() }) { lhs, rhs in
            if !entered {
                entered = true
                stored = RawFlag(rawValue: true)
                if !delayed { deliver() }
                #expect(state.read({ stored }, differs: !=).rawValue)
                stored = RawFlag(rawValue: false)
                if !delayed { deliver() }
            }
            return lhs != rhs
        }
        if delayed { deliver() }
        #expect(changes == 1)
    }
}

extension LazyObservationTests {
    @Test func repeatedReadsDuringEquality() {
        let state = _DefaultsObservation(false)
        var changes = 0
        func compare(_ first: Bool, _ second: Bool) -> Bool {
            _ = state.read({ false }, differs: compare)
            return first != second
        }
        for _ in 0..<20 {
            _ = state.read({ false }, differs: compare)
        }
        for _ in 0..<20 {
            state.refresh({ false }, differs: compare) { changes += 1 }
        }
        #expect(changes == 0)
    }
}

extension LazyObservationTests {
    @Test func subscriptionDuringNestedVerification() {
        let state = _DefaultsObservation(RawFlag(rawValue: false))
        var stored = RawFlag(rawValue: false)
        _ = state.read({ stored }, differs: !=)
        var calls = 0
        var changes = 0
        func compare(_ lhs: RawFlag, _ rhs: RawFlag) -> Bool {
            calls += 1
            if calls == 1 {
                _ = state.read({ stored }, differs: compare)
            } else if calls == 2 {
                stored = RawFlag(rawValue: true)
                #expect(state.read({ stored }, differs: compare).rawValue)
                stored = RawFlag(rawValue: false)
            }
            return lhs != rhs
        }
        _ = state.read({ stored }, differs: compare)
        state.refresh({ stored }, differs: !=) { changes += 1 }
        #expect(changes == 1)
    }
}
