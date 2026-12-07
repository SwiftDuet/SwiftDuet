import SwiftCompilerPlugin
import SwiftSyntaxMacros

@main
struct SwiftDuetMacrosPlugin: CompilerPlugin {
    let providingMacros: [Macro.Type] = [
        ExposedMacro.self,
        TellMacro.self,
        InvocableMacro.self,
        AskMacro.self,
    ]
}
