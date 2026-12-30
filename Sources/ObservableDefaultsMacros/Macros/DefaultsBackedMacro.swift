//
//  ------------------------------------------------
//  Original project: ObservableDefaults
//  Created on 2024/10/7 by Fatbobman(东坡肘子)
//  X: @fatbobman
//  Mastodon: @fatbobman@mastodon.social
//  GitHub: @fatbobman
//  Blog: https://fatbobman.com
//  ------------------------------------------------
//  Copyright © 2024-present Fatbobman. All rights reserved.

import Foundation
import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

/// A macro that automatically synchronizes properties with UserDefaults storage.
///
/// This macro generates getter and setter accessors that:
/// - Automatically store property values in UserDefaults
/// - Support custom UserDefaults keys via `@DefaultsKey` macro
/// - Integrate with SwiftUI's Observation framework for precise view updates
/// - Handle both internal property changes and external UserDefaults modifications
///
/// Usage:
/// ```swift
/// @ObservableDefaults
/// class Settings {
///     var name: String = "Fatbobman"  // Automatically adds @DefaultsBacked
///
///     @DefaultsKey(userDefaultsKey: "firstName")
///     var firstName: String = "John"  // Uses custom key
/// }
/// ```
///
/// - Note: Properties marked with `@DefaultsBacked` must have default values. Optional types are
/// supported and can omit default values (defaulting to nil)
public enum DefaultsBackedMacro {
    /// The name of the macro as used in source code
    static let name: String = "DefaultsBacked"
    /// The parameter name for specifying custom UserDefaults keys
    static let key: String = "userDefaultsKey"
}

extension DefaultsBackedMacro: AccessorMacro {
    /// Generates getter and setter accessors for properties marked with `@DefaultsBacked`.
    ///
    /// The generated accessors provide:
    /// - **Getter**: Retrieves values from UserDefaults using `UserDefaultsWrapper.getValue`
    /// - **Setter**: Stores values to UserDefaults using `UserDefaultsWrapper.setValue`
    /// - **Observation Integration**: Calls `access(keyPath:)` for getter and
    /// `withMutation(keyPath:)` for setter
    /// - **External Change Handling**: Respects `ignoreExternalChanges` and
    /// `ignoredKeyPathsForExternalUpdates` settings
    /// - **Preview Support**: Automatically handles Xcode preview environment
    ///
    /// - Parameters:
    ///   - declaration: The property declaration to generate accessors for
    ///   - context: The macro expansion context for error reporting
    /// - Returns: An array containing the getter and setter accessor declarations
    /// - Throws: Diagnostic errors for invalid property configurations
    public static func expansion(
        of _: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
        guard let property = declaration.as(VariableDeclSyntax.self),
            let binding = property.bindings.first,
            let identifier = binding.pattern.as(IdentifierPatternSyntax.self)?.trimmed
        else { return [] }

        // Check if the containing class has @MainActor attribute
        let hasMainActor = lexicalContextHasExplicitMainActor(context.lexicalContext)

        guard
            let _ = validateBackedProperty(
                property: property,
                binding: binding,
                macroType: .observableDefaults,
                attributeName: "@\(DefaultsBackedMacro.name)",
                in: context)
        else {
            return []
        }

        let keyLookup = lookupBackedStorageKey(
            property: property,
            defaultKey: identifier.trimmedDescription,
            primaryAttribute: DefaultsBackedMacro.name,
            primaryArgument: DefaultsBackedMacro.key,
            fallbackAttribute: DefaultsKeyMacro.name,
            fallbackArgument: DefaultsKeyMacro.key)
        let keyString = keyLookup.keyString

        if let expression = keyLookup.invalidExpression,
            let attributeName = keyLookup.invalidAttributeName
        {
            context.diagnose(
                .stringLiteralRequired(
                    expression: expression,
                    argumentName: DefaultsBackedMacro.key,
                    attributeName: attributeName))
        }

        let getAccessor: AccessorDeclSyntax =
            """
            get {
                access(keyPath: \\.\(identifier))
                let key = _prefix + "\(raw: keyString)"
                guard !_isExternalNotificationDisabled,
                    let property = _defaultsKeyPathMap[\\.\(identifier)],
                    !_ignoredKeyPathsForExternalUpdates.contains(\\.\(identifier))
                else {
                    return UserDefaultsWrapper.getValue(key, _\(identifier).readingDefault(differs: shouldSetValue), _userDefaults)
                }
                return _\(identifier).read({
                    UserDefaultsWrapper.getValue(key, _\(identifier).readingDefault(differs: shouldSetValue), _userDefaults)
                }, recheck: { deferred in
                    if deferred {
                        observer?.scheduleCheck(property)
                    } else {
                        observer?.check(property)
                    }
                }, differs: shouldSetValue)
            }
            """

        let directWrite = """
            withMutation(keyPath: \\.\(identifier)) {
                UserDefaultsWrapper.setValue(key, newValue, _userDefaults)
            }
            """
        let write =
            hasMainActor
            ? "MainActor.assumeIsolated {\n    \(directWrite.replacingOccurrences(of: "\n", with: "\n    "))\n}"
            : directWrite
        let setAccessor: AccessorDeclSyntax =
            """
            set {
                let key = _prefix + "\(raw: keyString)"
                let currentValue = UserDefaultsWrapper.getValue(key, _\(identifier).comparisonDefault, _userDefaults)
                guard shouldSetValue(newValue, currentValue) ||
                    _\(identifier).requiresExplicitWrite(currentValue) else { return }
                if observer == nil || _defaultsKeyPathMap[\\.\(identifier)] == nil ||
                    _ignoredKeyPathsForExternalUpdates.contains(\\.\(identifier)) {
                    \(raw: write.replacingOccurrences(of: "\n", with: "\n        "))
                } else {
                    UserDefaultsWrapper.setValue(key, newValue, _userDefaults)
                }
            }
            """

        return [
            getAccessor,
            setAccessor,
        ]
    }
}

extension DefaultsBackedMacro: PeerMacro {
    /// Capture the declaration default once, independently of the lazy comparison sample.
    public static func expansion(
        of _: SwiftSyntax.AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in _: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        guard let property = declaration.as(VariableDeclSyntax.self),
            let binding = property.bindings.first,
            let identifier = binding.pattern.as(IdentifierPatternSyntax.self)?.trimmed,
            property.isPersistent
        else {
            return []
        }

        return [makeComparisonStorage(binding: binding, identifier: identifier, prefix: "_")]
    }
}
