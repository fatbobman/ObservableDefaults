//
//  ExternalChangeEqualityTests.swift
//  ObservableDefaults
//
//  Tests that the external UserDefaults change notification handler
//  only triggers observation mutations when values actually change.
//

import Foundation
import ObservableDefaults
import Observation
import Testing

@Suite("External Change Equality Check", .serialized)
struct ExternalChangeEqualityTests {
    private func makeUserDefaults(testName: String = #function) -> UserDefaults {
        UserDefaults.getTestInstance(
            suiteName: "ExternalChangeEqualityTests.\(testName).\(UUID().uuidString)")
    }

    @Test("Unrelated property not notified when another property changes externally")
    func unrelatedPropertyNotNotified() {
        let userDefaults = makeUserDefaults()
        let model = MockModel(userDefaults: userDefaults)

        // Track age - expect NO mutation when only name changes
        tracking(model, \.age, .userDefaults, false)
        userDefaults.set("NewName", forKey: "name")
    }

    @Test("Same value write does not notify for backed property")
    func sameValueWriteNotNotified() {
        let userDefaults = makeUserDefaults()
        let model = MockModel(userDefaults: userDefaults)

        // Track name - expect NO mutation when writing the same value
        tracking(model, \.name, .userDefaults, false)
        userDefaults.set("Test", forKey: "name")
    }

    @MainActor
    @Test("MainActor unrelated property not notified when another property changes externally")
    func mainActorUnrelatedPropertyNotNotified() async {
        let userDefaults = makeUserDefaults()
        let model = MockModelMainActor(userDefaults: userDefaults)

        // Track count - expect NO mutation when only name changes
        tracking(model, \.count, .userDefaults, false)
        userDefaults.set("ExternalMainActorName", forKey: "name")

        // MainActor observer path uses .main queue
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(model.name == "ExternalMainActorName")
        #expect(model.count == 0)
    }

    @MainActor
    @Test("MainActor same value write does not notify for backed property")
    func mainActorSameValueWriteNotNotified() async {
        let userDefaults = makeUserDefaults()
        let model = MockModelMainActor(userDefaults: userDefaults)

        // Track name - expect NO mutation when writing the same value
        tracking(model, \.name, .userDefaults, false)
        userDefaults.set("Test", forKey: "name")

        // MainActor observer path uses .main queue
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(model.name == "Test")
    }

    // MARK: - Removing key (setting to nil) should trigger mutation

    @Test("Removing key from UserDefaults triggers mutation back to default value")
    func removingKeyTriggersMutation() {
        let userDefaults = makeUserDefaults()
        let model = MockModel(userDefaults: userDefaults)

        // Set a non-default value first
        model.name = "Changed"

        // Removing the key should trigger mutation (value reverts to default "Test")
        tracking(model, \.name, .userDefaults)
        userDefaults.removeObject(forKey: "name")
        #expect(model.name == "Test")
    }

    @Test("Optional property: removing key triggers mutation back to nil")
    func optionalRemovingKeyTriggersMutation() {
        let userDefaults = makeUserDefaults()
        let model = MockModelOptional(userDefaults: userDefaults)

        // Set a non-nil value first
        model.optionalName = "Hello"

        // Removing the key should trigger mutation (value reverts to nil)
        tracking(model, \.optionalName, .userDefaults)
        userDefaults.removeObject(forKey: "optionalName")
        #expect(model.optionalName == nil)
    }

    @Test("Removing key falls back to registered default before model default")
    func removingKeyFallsBackToRegisteredDefault() {
        let userDefaults = makeUserDefaults()
        userDefaults.register(defaults: ["name": "Registered"])
        let model = MockModel(userDefaults: userDefaults)

        model.name = "Changed"

        tracking(model, \.name, .userDefaults)
        userDefaults.removeObject(forKey: "name")
        #expect(model.name == "Registered")
    }

    @Test("Optional property falls back to registered default before nil")
    func optionalRemovingKeyFallsBackToRegisteredDefault() {
        let userDefaults = makeUserDefaults()
        userDefaults.register(defaults: ["optionalName": "RegisteredOptional"])
        let model = MockModelOptional(userDefaults: userDefaults)

        model.optionalName = "Hello"

        tracking(model, \.optionalName, .userDefaults)
        userDefaults.removeObject(forKey: "optionalName")
        #expect(model.optionalName == "RegisteredOptional")
    }

    @MainActor
    @Test("MainActor removing key falls back to registered default")
    func mainActorRemovingKeyFallsBackToRegisteredDefault() async {
        let userDefaults = makeUserDefaults()
        userDefaults.register(defaults: ["name": "MainActorRegistered"])
        let model = MockModelMainActor(userDefaults: userDefaults)

        model.name = "Changed"

        tracking(model, \.name, .userDefaults)
        userDefaults.removeObject(forKey: "name")

        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(model.name == "MainActorRegistered")
    }
}

extension ExternalChangeEqualityTests {
    @Test("A saved value can return to its declaration default", arguments: [false, true])
    func savedValueReset(ignoreExternal: Bool) async {
        let defaults = makeUserDefaults()
        let prefix = UUID().uuidString
        defaults.set(false, forKey: prefix + "custom-optional-key")
        let model = MockModelOptional(userDefaults: defaults, ignoreExternalChanges: ignoreExternal, prefix: prefix)
        #expect(model.optionalWithCustomKey == false)
        await confirmation { changed in
            withObservationTracking {
                _ = model.optionalWithCustomKey
            } onChange: {
                changed()
            }
            model.optionalWithCustomKey = true
        }
        #expect(model.optionalWithCustomKey == true)
        #expect(defaults.bool(forKey: prefix + "custom-optional-key"))
    }

    @Test("The initial comparison uses the saved or registered value", arguments: [false, true])
    func initialComparison(registered: Bool) async {
        let defaults = makeUserDefaults()
        let prefix = UUID().uuidString
        let key = prefix + "name"
        if registered {
            defaults.register(defaults: [key: "Previous"])
        } else {
            defaults.set("Previous", forKey: key)
        }
        let model = MockModel(userDefaults: defaults, prefix: prefix)
        await confirmation(expectedCount: 0) { changed in
            withObservationTracking {
                _ = model.name
            } onChange: {
                changed()
            }
            defaults.set(42, forKey: prefix + "age")
        }
        #expect(model.name == "Previous")
    }

    @MainActor
    @Test("Removing a saved key before any local write notifies observers")
    func savedKeyRemoval() async {
        let defaults = makeUserDefaults()
        let prefix = UUID().uuidString
        let key = prefix + "main-actor-custom-key"
        defaults.set("Saved", forKey: key)
        let model = MockModelMainActor(userDefaults: defaults, prefix: prefix)
        await confirmation { changed in
            withObservationTracking {
                _ = model.customKey
            } onChange: {
                changed()
            }
            defaults.removeObject(forKey: key)
        }
        #expect(model.customKey == "CustomValue")
    }

    @Test("An unobserved removal does not suppress a later write", arguments: [false, true])
    func unobservedRemoval(ignoreAll: Bool) async {
        let defaults = makeUserDefaults()
        let prefix = UUID().uuidString
        let model = MockModel(
            userDefaults: defaults, ignoreExternalChanges: ignoreAll, prefix: prefix,
            ignoredKeyPathsForExternalUpdates: ignoreAll ? [] : [\.name])
        model.name = "Saved"
        await confirmation(expectedCount: 0) { changed in
            withObservationTracking {
                _ = model.name
            } onChange: {
                changed()
            }
            defaults.removeObject(forKey: prefix + "name")
        }
        #expect(model.name == "Test")
        await confirmation { changed in
            withObservationTracking {
                _ = model.name
            } onChange: {
                changed()
            }
            model.name = "Saved"
        }
        #expect(defaults.string(forKey: prefix + "name") == "Saved")
    }

    @Test("A custom initializer without an observer still reports local writes")
    func localWriteWithoutObserver() async {
        let model = MockModelAutoInitFalse(name: "Saved", defaults: makeUserDefaults())
        await confirmation { changed in
            withObservationTracking {
                _ = model.name
            } onChange: {
                changed()
            }
            model.name = "Next"
        }
        #expect(model.name == "Next")
    }
}
