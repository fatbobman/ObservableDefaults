import Foundation
import SwiftSyntax
import SwiftSyntaxBuilder

// Distinct properties may alias a storage key. Filter and route by property
// identity, resolving the storage key only when loading the effective value.
func makeDefaultsKeyPathMapSyntax(
    className: IdentifierPatternSyntax,
    metas: [PersistedPropertyMeta]
) -> DeclSyntax {
    let keyPathMapLiteral =
        metas.isEmpty
        ? "[:]"
        : "["
            + metas
            .map { "\\\(className).\($0.propertyID): \"\($0.propertyID)\"" }
            .joined(separator: ", ") + "]"

    return
        """
        private let _defaultsKeyPathMap: [PartialKeyPath<\(raw: className)>: String] = \(
            raw: keyPathMapLiteral)
        private var _ignoredKeyPathsForExternalUpdates: [PartialKeyPath<\(raw: className)>] = []
        """
}

func makeMonitoredKeysArrayLiteral(_ metas: [PersistedPropertyMeta]) -> String {
    metas.map { "\"\($0.propertyID)\"" }.joined(separator: ", ")
}

func makeDefaultsObservationCaseCode(
    metas: [PersistedPropertyMeta],
    hasMainActor: Bool
) -> String {
    let indent = String(repeating: " ", count: 8)
    return metas.map { meta in
        let id = meta.propertyID
        let refresh = """
            host._\(id).refresh({
                UserDefaultsWrapper.getValue(fullKey, host._\(id).comparisonDefault, host._userDefaults)
            }, differs: host.shouldSetValue, deferred: deferred, deferCheck: {
                self.scheduleCheck(property)
            }) {
                host._$observationRegistrar.withMutation(of: host, keyPath: \\.\(id)) {}
            }
            """
        let body =
            hasMainActor
            ? "MainActor.assumeIsolated {\n    \(refresh.replacingOccurrences(of: "\n", with: "\n    "))\n}"
            : refresh
        return "case \"\(id)\":\n    let fullKey = prefix + \"\(meta.storageKey)\"\n    \(body.replacingOccurrences(of: "\n", with: "\n    "))"
    }.joined(separator: "\n").replacingOccurrences(of: "\n", with: "\n" + indent)
}

func makeCloudObservationCaseCode(
    metas: [PersistedPropertyMeta],
    hasMainActor: Bool
) -> String {
    metas.enumerated().map { index, meta in
        let caseIndent = index == 0 ? "" : "                "
        if hasMainActor {
            return """
                \(caseIndent)case prefix + "\(meta.storageKey)":
                \(caseIndent)    MainActor.assumeIsolated {
                \(caseIndent)        host._$observationRegistrar.withMutation(of: host, keyPath: \\.\(meta.propertyID)) {}
                \(caseIndent)    }
                """
        } else {
            return """
                \(caseIndent)case prefix + "\(meta.storageKey)": host._$observationRegistrar.withMutation(of: host, keyPath: \\.\(meta.propertyID)) {}
                """
        }
    }.joined(separator: "\n")
}
