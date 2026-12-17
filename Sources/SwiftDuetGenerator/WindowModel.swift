import Foundation
import SwiftDuetSyntax
import SwiftSyntax

// MARK: - WindowModel

/// Resolved exposure model for an `@Exposed` window class, including inherited members.
struct WindowModel {
    /// An exposed `@Tell` property.
    struct Tell {
        let name: String
        let type: ScriptType
        let documentation: String?
    }

    /// Parameter of an `@Invocable` method or `@Ask` question.
    struct Parameter {
        /// JSON object argument key.
        let key: String
        let type: ScriptType
    }

    /// An exposed `@Invocable` method.
    struct Invocable {
        let name: String
        let parameters: [Parameter]
        let style: JavaScriptArgumentsStyle
        /// Return type, or `nil` for `Void` methods.
        let result: ScriptType?
        let documentation: String?
    }

    /// An exposed `@Ask` question.
    struct Question {
        let name: String
        let parameters: [Parameter]
        let style: JavaScriptArgumentsStyle
        let answer: ScriptType
        let documentation: String?
    }

    /// Class name, reused as the generated JavaScript object name.
    let name: String
    let documentation: String?
    /// Source file declaring the class.
    let file: SourceFile
    /// Class identifier syntax node for class-level diagnostics.
    let node: Syntax
    /// Destination file URL for generated bindings.
    let output: URL
    let tells: [Tell]
    let invocables: [Invocable]
    let questions: [Question]

    /// Names of all generated type declarations referenced by this window model, in encounter order.
    var references: [String] {
        tells.flatMap(\.type.references)
            + invocables.flatMap { $0.parameters.flatMap(\.type.references) + ($0.result?.references ?? []) }
            + questions.flatMap { $0.parameters.flatMap(\.type.references) + $0.answer.references }
    }
}

// MARK: - WindowModelBuilder

/// Builds ``WindowModel`` values (including inherited members) for `@Exposed` classes that specify an output path.
struct WindowModelBuilder {
    let index: SourceIndex
    let resolver: TypeResolver
    let language: OutputLanguage
    let emitRoot: URL
    /// Optional flat output directory overriding path directory components, or `nil`.
    let outputDirectory: URL?

    /// Builds models and collects any validation or resolution diagnostics.
    func build() -> (models: [WindowModel], diagnostics: [GeneratorDiagnostic]) {
        var models: [WindowModel] = []
        var diagnostics: [GeneratorDiagnostic] = []
        let exposedByName = Dictionary(
            index.exposedClasses.map { ($0.qualifiedName, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for exposed in index.exposedClasses {
            guard let path = exposed.declaration.path else {
                continue
            }
            var errors: [GeneratorDiagnostic] = []
            let chain = ancestry(of: exposed, exposedByName: exposedByName, diagnostics: &errors)
            let model = model(
                of: exposed,
                chain: chain,
                output: Paths.output(
                    for: path,
                    declaredIn: exposed.file.url,
                    emitRoot: emitRoot,
                    outputDirectory: outputDirectory,
                    language: language
                ),
                diagnostics: &errors
            )
            if errors.isEmpty {
                models.append(model)
            }
            diagnostics += errors
        }
        return (models, diagnostics)
    }

    /// Collects the `@Exposed` class hierarchy from the top ancestor down to `exposed`.
    private func ancestry(
        of exposed: ExposedClass,
        exposedByName: [[String]: ExposedClass],
        diagnostics: inout [GeneratorDiagnostic]
    ) -> [ExposedClass] {
        var chain = [exposed]
        var superclass = exposed.declaration.superclass
        var scope = Array(exposed.qualifiedName.dropLast())
        var file = exposed.file
        var visited: Set<[String]> = [exposed.qualifiedName]
        while true {
            let name = index.typeNameComponents(superclass)
            if name == ["Window"] || name == ["SwiftDuet", "Window"] {
                break
            }
            let found = index.lookup(name, in: scope).filter { $0.kind == .classType }
            guard found.count == 1, let info = found.first else {
                let written = name.joined(separator: ".")
                let message = found.isEmpty
                    ? "the superclass '\(written)' of '\(exposed.declaration.name)' isn't in the files read; add the "
                    + "file or directory that declares it"
                    : "the superclass '\(written)' of '\(exposed.declaration.name)' is ambiguous"
                diagnostics.append(file.diagnostic(at: superclass, message))
                break
            }
            guard visited.insert(info.qualifiedName).inserted, let next = info.inheritedTypes.first else {
                break
            }
            if let ancestor = exposedByName[info.qualifiedName] {
                chain.insert(ancestor, at: 0)
            }
            superclass = next
            scope = Array(info.qualifiedName.dropLast())
            file = info.file
        }
        return chain
    }

    /// Builds the combined ``WindowModel`` for `exposed` from all classes in `chain`.
    private func model(
        of exposed: ExposedClass,
        chain: [ExposedClass],
        output: URL,
        diagnostics: inout [GeneratorDiagnostic]
    ) -> WindowModel {
        var tells: [WindowModel.Tell] = []
        var invocables: [WindowModel.Invocable] = []
        var questions: [WindowModel.Question] = []
        var tellOwners: [String: String] = [:]
        var invocableOwners: [String: String] = [:]
        var questionOwners: [String: String] = [:]

        /// Appends a type resolution diagnostic.
        func report(_ error: ResolutionError) {
            diagnostics.append(error.diagnostic)
        }

        /// Claims `name` for `owner`, reporting a collision if an ancestor already defined it.
        func claim(
            _ name: String,
            kind: String,
            owner: ExposedClass,
            at node: some SyntaxProtocol,
            in owners: inout [String: String]
        ) -> Bool {
            if let other = owners[name] {
                diagnostics.append(owner.file.diagnostic(
                    at: node,
                    "the JavaScript name '\(name)' of this \(kind) is already used by \(other)"
                ))
                return false
            }
            owners[name] = owner.declaration.name
            return true
        }

        for owner in chain {
            let scope = Scope(path: owner.qualifiedName)
            let file = owner.file
            for tell in owner.declaration.tells {
                guard claim(
                    tell.javaScriptName,
                    kind: "@Tell property",
                    owner: owner,
                    at: tell.attribute,
                    in: &tellOwners
                ) else {
                    continue
                }
                do {
                    let type: ScriptType
                    if let annotation = tell.binding.typeAnnotation?.type {
                        type = try resolver.resolve(annotation, in: scope, file: file)
                    }
                    else if let initializer = tell.binding.initializer?.value {
                        type = try resolver.inferType(
                            of: initializer,
                            in: scope,
                            file: file,
                            subject: "the @Tell property '\(tell.bareProperty)'"
                        )
                    }
                    else {
                        continue
                    }
                    tells.append(WindowModel.Tell(
                        name: tell.javaScriptName,
                        type: type,
                        documentation: Documentation.of(tell.variable)
                    ))
                }
                catch {
                    report(error)
                }
            }
            for invocable in owner.declaration.invocables {
                guard claim(
                    invocable.javaScriptName,
                    kind: "@Invocable method",
                    owner: owner,
                    at: invocable.attribute,
                    in: &invocableOwners
                ) else {
                    continue
                }
                do {
                    let parameters = try resolve(invocable.parameters, in: scope, file: file)
                    var result: ScriptType?
                    if let returnType = invocable.returnType {
                        result = try resolver.resolve(returnType, in: scope, file: file)
                    }
                    invocables.append(WindowModel.Invocable(
                        name: invocable.javaScriptName,
                        parameters: parameters,
                        style: invocable.style,
                        result: result,
                        documentation: Documentation.of(invocable.function)
                    ))
                }
                catch {
                    report(error)
                }
            }
            for ask in owner.declaration.asks {
                guard claim(
                    ask.javaScriptName,
                    kind: "@Ask method",
                    owner: owner,
                    at: ask.attribute,
                    in: &questionOwners
                ) else {
                    continue
                }
                do {
                    let parameters = try resolve(ask.parameters, in: scope, file: file)
                    let answer = try resolver.resolve(ask.answerType, in: scope, file: file)
                    questions.append(WindowModel.Question(
                        name: ask.javaScriptName,
                        parameters: parameters,
                        style: ask.style,
                        answer: answer,
                        documentation: Documentation.of(ask.function)
                    ))
                }
                catch {
                    report(error)
                }
            }
        }

        return .init(
            name: exposed.declaration.name,
            documentation: Documentation.of(exposed.declaration.classDecl),
            file: exposed.file,
            node: Syntax(exposed.declaration.classDecl.name),
            output: output,
            tells: tells,
            invocables: invocables,
            questions: questions
        )
    }

    /// Resolves parameter types for a method or question.
    private func resolve(
        _ parameters: [ParameterDeclaration],
        in scope: Scope,
        file: SourceFile
    ) throws(ResolutionError) -> [WindowModel.Parameter] {
        var resolved: [WindowModel.Parameter] = []
        for parameter in parameters {
            try resolved.append(WindowModel.Parameter(
                key: parameter.key,
                type: resolver.resolve(parameter.type, in: scope, file: file)
            ))
        }
        return resolved
    }
}
