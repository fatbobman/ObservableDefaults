import Foundation
import ObservableDefaults
import Observation
import Testing

private enum Color: String {
    case red
    case green
    case blue
}

@ObservableDefaults
private class RawValueDefaultsStore {
    var color: Color = .red
}

@ObservableCloud(developmentMode: true)
private class RawValueCloudStore {
    var color: Color = .red
}

@Suite("Enum RawRepresentable Tests")
struct EnumRawRepresentableTests {
    @Test("An external change back to the default raw value is observed")
    func externalEnumReset() async {
        let defaults = UserDefaults.getTestInstance(suiteName: UUID().uuidString)
        defaults.set("green", forKey: "color")
        let store = RawValueDefaultsStore(userDefaults: defaults)
        #expect(store.color == .green)
        await confirmation { changed in
            withObservationTracking {
                _ = store.color
            } onChange: {
                changed()
            }
            defaults.set("red", forKey: "color")
        }
        #expect(store.color == .red)
    }

    @Test
    func defaultsEnumSupport() {
        let store = RawValueDefaultsStore()
        store.color = .green
        #expect(store.color == .green)
    }

    @Test
    func cloudEnumSupport() {
        let store = RawValueCloudStore()
        store.color = .blue
        #expect(store.color == .blue)
    }
}
