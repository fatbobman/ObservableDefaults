import SwiftSyntax
import SwiftSyntaxBuilder

let defaultValuePrefixed = "_default_value_of_"

func makeComparisonStorage(
    binding: PatternBindingSyntax,
    identifier: IdentifierPatternSyntax,
    prefix: String
) -> DeclSyntax {
    let type =
        binding.typeAnnotation.map { annotation in
            if let unwrapped = annotation.type.as(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
                return "<\(unwrapped.wrappedType.trimmedDescription)?>"
            }
            return "<\(annotation.type.trimmedDescription)>"
        } ?? ""
    let expression = binding.initializer?.value
    var value = expression?.trimmedDescription ?? "nil"
    // Swift permits conditional expressions as return values but not
    // directly in the argument list of the observation state initializer.
    if expression?.is(IfExprSyntax.self) == true || expression?.is(SwitchExprSyntax.self) == true {
        value = "{ return \(value) }()"
    }
    let options = prefix == defaultValuePrefixed ? ", cloud: true" : ""
    return "private let \(raw: prefix)\(identifier.trimmed) = _DefaultsObservation\(raw: type)(\(raw: value)\(raw: options))"
}

func isOptionalStoredType(_ binding: PatternBindingSyntax) -> Bool {
    guard let typeAnnotation = binding.typeAnnotation else {
        return false
    }

    let typeSyntax = typeAnnotation.type
    let typeName = typeSyntax.description.trimmingCharacters(in: .whitespacesAndNewlines)
    return typeSyntax.is(OptionalTypeSyntax.self)
        || typeSyntax.is(ImplicitlyUnwrappedOptionalTypeSyntax.self)
        || typeName.contains("Optional")
}
