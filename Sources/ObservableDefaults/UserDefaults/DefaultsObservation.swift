import Foundation

/// Per-property runtime support for the generated defaults accessors.
/// Only bookkeeping runs under the lock. Storage, decoding, equality, value
/// destruction and Observation callbacks can all reenter the model.
@_documentation(visibility: internal)
public final class _DefaultsObservation<Value> {
    private let defaultValue: Value
    private let makeDefault: () -> Value
    private var restoredDefault: Sample?
    private var savedDefault: Sample?
    private var preparingDefault: Set<ObjectIdentifier> = []

    // A stored nil is a sample too. Identity also lets a reader detect that
    // a delivery replaced its comparison value while it was outside the lock.
    private final class Sample {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private let cloud: Bool
    private let needsIndependentSample: Bool
    private let lock = NSLock()
    private var baseline: Sample?
    private var diverged = false
    private var nestedReads: [ObjectIdentifier: [Sample]] = [:]
    private var encodingNested: Set<ObjectIdentifier> = []
    private var revision: UInt = 0
    private var comparing: Set<ObjectIdentifier> = []
    private var refreshing = false
    private var pending = false
    // Keep recursive decoders from monopolizing the posting thread. A
    // saturated pass requests a separate check after the call stack unwinds.
    private let synchronousLimit = 8

    public init(_ makeDefault: @autoclosure @escaping () -> Value, cloud: Bool = false) {
        self.cloud = cloud
        let defaultValue = makeDefault()
        self.defaultValue = defaultValue
        self.makeDefault = makeDefault
        needsIndependentSample =
            Value.self is any Equatable.Type
            && (!(Value.self is any UserDefaultsPropertyListValue.Type)
                || Value.self is any RawRepresentable.Type
                || defaultValue is any RawRepresentable
                || defaultValue is NSMutableString || defaultValue is NSMutableData
                || (Value.self as? DefaultsContainer.Type)?.containsReferences == true)
    }

    /// An identity-only class can mutate without changing its identity. If
    /// storage fell back to the declaration object, an explicit assignment
    /// must still reach the store. Reads and unrelated notifications continue
    /// to compare by identity.
    public func requiresExplicitWrite(_ current: Value) -> Bool {
        Value.self is AnyObject.Type && !(Value.self is any Equatable.Type)
            && (current as AnyObject) === (defaultValue as AnyObject)
    }

    // Derive the comparison sample from the exact read. A representation
    // may omit fields, so never return the copy or use a lossy comparison.
    private func sample(_ value: Value, differs: (Value, Value) -> Bool) -> Sample {
        guard needsIndependentSample else { return Sample(value) }
        func copy<T: Codable>(_ original: T) -> Value? {
            guard let data = try? JSONEncoder().encode(original) else { return nil }
            return (try? JSONDecoder().decode(T.self, from: data)) as? Value
        }
        func fromRaw<T: RawRepresentable>(_ original: T) -> Value? {
            // Match the selected store's dispatch. RawValue can even be
            // Self on types that the wrapper persists through Codable.
            guard
                cloud
                    ? T.RawValue.self is any CloudPropertyListValue.Type
                    : T.RawValue.self is any UserDefaultsPropertyListValue.Type
            else { return nil }
            return T(rawValue: copyLeaf(original.rawValue)) as? Value
        }
        let candidate: Value?
        if let container = value as? DefaultsContainer,
            Value.self is any UserDefaultsPropertyListValue.Type
        {
            candidate = container.copyElements() as? Value
        } else if let raw = value as? any RawRepresentable, let reconstructed = fromRaw(raw) {
            candidate = reconstructed
        } else if let text = value as? NSMutableString {
            candidate = text.mutableCopy() as? Value
        } else if let data = value as? NSMutableData {
            candidate = data.mutableCopy() as? Value
        } else if let codable = value as? any Codable {
            candidate = copy(codable)
        } else {
            candidate = nil
        }
        if let candidate, !differs(value, candidate) { return Sample(candidate) }

        // A declaration can be valid in memory but not encodable (e.g.
        // non-finite numbers). An equivalent fresh declaration still
        // distinguishes a later, encodable edit from the original value.
        let fresh = makeDefault()
        return Sample(differs(value, fresh) ? value : fresh)
    }

    /// Keep a private comparison default independently of external observation.
    /// A value type can also contain shared references, so identity of the
    /// top-level value alone cannot establish that a sample is independent.
    public func readingDefault(differs: (Value, Value) -> Bool) -> Value {
        guard needsIndependentSample else { return defaultValue }
        let thread = ObjectIdentifier(Thread.current)
        guard lock.withLock({ preparingDefault.insert(thread).inserted }) else { return defaultValue }
        defer { _ = lock.withLock { preparingDefault.remove(thread) } }
        if let saved = lock.withLock({ savedDefault }) {
            let prior = lock.withLock { restoredDefault }
            let exposed = prior?.value ?? defaultValue
            guard differs(exposed, saved.value) else { return exposed }

            // A Codable representation can omit fields even when equality
            // succeeds. Prefer a fresh declaration if it still matches the
            // captured default. Do not re-evaluate on ordinary reads.
            let fresh = makeDefault()
            let replacement = differs(fresh, saved.value) ? sample(saved.value, differs: differs) : Sample(fresh)
            let result = lock.withLock {
                if restoredDefault === prior { restoredDefault = replacement }
                return restoredDefault ?? replacement
            }
            withExtendedLifetime(prior) {}
            return result.value
        } else {
            let saved = sample(defaultValue, differs: differs)
            lock.withLock { if savedDefault == nil { savedDefault = saved } }
        }
        return defaultValue
    }

    public var comparisonDefault: Value {
        guard needsIndependentSample else { return defaultValue }
        return lock.withLock { savedDefault?.value ?? defaultValue }
    }

    /// Preserve evidence of a different read even if storage returns to the
    /// original value before the next matching notification.
    public func read(
        _ load: () -> Value,
        recheck: (_ deferred: Bool) -> Void = { _ in },
        differs: (Value, Value) -> Bool
    ) -> Value {
        let thread = ObjectIdentifier(Thread.current)
        var attempts = 0
        while true {
            let (version, first, nested) = lock.withLock { (revision, baseline == nil, comparing.contains(thread)) }
            let value = load()
            if nested {
                // Equality may establish another observation between two
                // writes. Recursing into equality here is unsafe, but a pending
                // change must invalidate that observation even on a round trip.
                lock.withLock {
                    if baseline == nil {
                        baseline = Sample(value)
                    } else if pending || version != revision {
                        diverged = true
                    } else if !encodingNested.contains(thread) {
                        nestedReads[thread, default: []].append(Sample(value))
                    }
                }
                return value
            }
            var initial: Sample?
            if first {
                _ = lock.withLock { comparing.insert(thread) }
                initial = sample(value, differs: differs)
                if nestedDifference(thread, value, differs) {
                    lock.withLock { diverged = true }
                }
            }
            attempts += 1
            var previous: Sample?
            var unsettled = false
            // Check and install under one lock. A delivery crossing the first
            // load must either see the sample or trigger a fresh read.
            let retry = lock.withLock {
                if first { comparing.remove(thread) }
                unsettled = version != revision
                if unsettled && attempts < synchronousLimit { return true }
                if let baseline {
                    if !diverged, comparing.insert(thread).inserted { previous = baseline }
                } else {
                    baseline = initial
                }
                return false
            }
            if retry { continue }
            if let previous {
                let changed = differs(previous.value, value)
                let nestedChange = nestedDifference(thread, value, differs)
                let needsCheck = lock.withLock {
                    comparing.remove(thread)
                    if (changed || nestedChange) && baseline === previous { diverged = true }
                    return pending && !refreshing
                }
                withExtendedLifetime(previous) {}
                if needsCheck { recheck(false) }
                // User-defined equality can itself write to the store.
                if lock.withLock({ revision != version }) {
                    if attempts < synchronousLimit { continue }
                    unsettled = true
                }
            } else if lock.withLock({ pending && !refreshing }) {
                recheck(false)
            }
            if unsettled { recheck(true) }
            return value
        }
    }

    // Compare only reads from this particular call to user equality.
    // Equality used to verify those samples can itself read the property.
    // Do not enqueue those verification reads for the next notification.
    private func nestedDifference(
        _ thread: ObjectIdentifier, _ value: Value, _ differs: (Value, Value) -> Bool
    ) -> Bool {
        guard let reads = lock.withLock({ nestedReads.removeValue(forKey: thread) }) else { return false }
        let changed = reads.contains { differs($0.value, value) }
        guard let verification = lock.withLock({ nestedReads.removeValue(forKey: thread) }), !changed else {
            return changed
        }
        // A second call to equality can establish a subscription of its own.
        // Compare these final reads by representation to avoid calling the
        // same equality recursively. An unknown representation invalidates.
        _ = lock.withLock { encodingNested.insert(thread) }
        defer { _ = lock.withLock { encodingNested.remove(thread) } }
        guard let expected = representation(value) else { return true }
        return verification.contains { representation($0.value) != expected }
    }

    private func representation(_ value: Value) -> Data? {
        func rawValue<T: RawRepresentable>(_ raw: T) -> Any? {
            guard T.RawValue.self is any UserDefaultsPropertyListValue.Type else { return nil }
            return raw.rawValue
        }
        if let raw = value as? any RawRepresentable, let object = rawValue(raw) {
            return try? PropertyListSerialization.data(fromPropertyList: [object], format: .xml, options: 0)
        }
        if let codable = value as? any Codable {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            encoder.nonConformingFloatEncodingStrategy = .convertToString(
                positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
            return try? encoder.encode(codable)
        }
        return try? PropertyListSerialization.data(fromPropertyList: [value], format: .xml, options: 0)
    }

    /// One caller drains deliveries. Overlapping writers request another pass.
    /// A notification raised by equality must wait until that comparison exits.
    public func refresh(
        _ load: () -> Value,
        differs: (Value, Value) -> Bool,
        deferred: Bool = false,
        deferCheck: () -> Void = {},
        notify: () -> Void
    ) {
        let thread = ObjectIdentifier(Thread.current)
        let acquired = lock.withLock {
            revision &+= 1
            guard baseline != nil else { return false }
            if refreshing || comparing.contains(thread) {
                pending = true
                return false
            }
            pending = false
            refreshing = true
            return true
        }
        guard acquired else { return }

        for attempt in 1...synchronousLimit {
            refreshOnce(load, differs: differs, thread: thread, notify: notify)
            var retired: Sample?
            let repeatCheck = lock.withLock {
                defer { pending = false }
                if pending && deferred && attempt == synchronousLimit {
                    // A reentrant subscriber must never inherit the last stale sample.
                    retired = baseline
                    baseline = nil
                    diverged = false
                    revision &+= 1
                }
                if !pending || attempt == synchronousLimit { refreshing = false }
                return pending
            }
            withExtendedLifetime(retired) {}
            if !repeatCheck { return }
        }
        if deferred {
            // A decoder posting on every load must not create an endless queue.
            // Conservatively invalidate once when no stable sample was possible.
            notify()
        } else {
            deferCheck()
        }
    }

    // Limit the old sample's lifetime to this frame. Its deinitializer can
    // write to defaults and must still see the outer refresh in progress.
    private func refreshOnce(
        _ load: () -> Value,
        differs: (Value, Value) -> Bool,
        thread: ObjectIdentifier,
        notify: () -> Void
    ) {
        guard let previous = lock.withLock({ baseline }) else { return }
        let value = load()
        _ = lock.withLock { comparing.insert(thread) }
        let changed = differs(previous.value, value)
        let next =
            needsIndependentSample && (value as AnyObject) === (defaultValue as AnyObject)
            ? sample(value, differs: differs) : Sample(value)
        let nestedChange = nestedDifference(thread, value, differs)
        let invalidate = lock.withLock {
            comparing.remove(thread)
            let result = changed || nestedChange || diverged
            baseline = next
            diverged = false
            revision &+= 1
            return result
        }
        withExtendedLifetime(previous) {}
        if invalidate { notify() }
    }
}

// Property-list collections are value types, but their leaves can be
// mutable Foundation objects or custom raw-representable references.
private protocol DefaultsContainer {
    static var containsReferences: Bool { get }
    func copyElements() -> Any
}

private func containsReference<T>(_ type: T.Type) -> Bool {
    type is AnyObject.Type || (type as? DefaultsContainer.Type)?.containsReferences == true
}

private func copyElement<T>(_ value: T) -> T {
    func fromRaw<R: RawRepresentable>(_ original: R) -> T? {
        guard R.RawValue.self is any UserDefaultsPropertyListValue.Type else { return nil }
        return R(rawValue: copyLeaf(original.rawValue)) as? T
    }
    if let container = value as? DefaultsContainer { return container.copyElements() as? T ?? value }
    if let raw = value as? any RawRepresentable { return fromRaw(raw) ?? value }
    return copyLeaf(value)
}

private func copyLeaf<T>(_ value: T) -> T {
    if let container = value as? DefaultsContainer { return container.copyElements() as? T ?? value }
    if let text = value as? NSMutableString { return text.mutableCopy() as? T ?? value }
    if let data = value as? NSMutableData { return data.mutableCopy() as? T ?? value }
    return value
}

extension Array: DefaultsContainer {
    fileprivate static var containsReferences: Bool { containsReference(Element.self) }
    fileprivate func copyElements() -> Any { map(copyElement) }
}

extension Dictionary: DefaultsContainer {
    fileprivate static var containsReferences: Bool { containsReference(Value.self) }
    fileprivate func copyElements() -> Any { mapValues(copyElement) }
}

extension Optional: DefaultsContainer {
    fileprivate static var containsReferences: Bool { containsReference(Wrapped.self) }
    fileprivate func copyElements() -> Any { map(copyElement) as Any }
}
