import SwiftSyntax

package extension TokenSyntax {
    /// Identifier text without backticks.
    var bareName: String {
        trimmed.text.trimmingBackticks
    }
}

package extension String {
    /// Strips surrounding backticks from an escaped identifier (such as `default` from `` `default` ``).
    var trimmingBackticks: String {
        hasPrefix("`") && hasSuffix("`") && count >= 2 ? String(dropFirst().dropLast()) : self
    }
}

package extension AttributeSyntax {
    /// Attribute name stripped of any module qualifier (such as `Tell` for `@SwiftDuet.Tell`).
    var simpleName: String {
        let name = attributeName.trimmedDescription
        return name.split(separator: ".").last.map(String.init) ?? name
    }

    /// The argument with the given label, if the attribute has it.
    func argument(labelled label: String) -> LabeledExprSyntax? {
        switch arguments {
        case let .argumentList(arguments):
            arguments.first { $0.label?.text == label }
        default:
            nil
        }
    }
}

package extension AttributeListSyntax {
    /// First attribute matching `name`, ignoring any module qualifier.
    func first(named name: String) -> AttributeSyntax? {
        for element in self {
            if case let .attribute(attribute) = element, attribute.simpleName == name {
                return attribute
            }
        }
        return nil
    }
}

package extension DeclModifierListSyntax {
    /// Whether the modifier list contains `keyword`.
    func contains(_ keyword: Keyword) -> Bool {
        contains { $0.name.tokenKind == .keyword(keyword) }
    }
}
