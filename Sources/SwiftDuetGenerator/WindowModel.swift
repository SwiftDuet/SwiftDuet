import Foundation
import SwiftDuetSyntax
import SwiftSyntax

// MARK: - WindowModel

/// What the generated code for one `@Exposed` window holds, including what it inherits.
struct WindowModel {
    /// A `@Tell` property.
    struct Tell {
        let name: String
        let type: ScriptType
        let documentation: String?
    }

    /// A parameter of an `@Invocable` method or of an `@Ask` question.
    struct Parameter {
        /// The argument's name in JSON.
        let key: String
        let type: ScriptType
    }

    /// An `@Invocable` method.
    struct Invocable {
        let name: String
        let parameters: [Parameter]
        let style: JavaScriptArgumentsStyle
        /// The type of the result, or `nil` when the method returns nothing.
        let result: ScriptType?
        let documentation: String?
    }

    /// An `@Ask` question.
    struct Question {
        let name: String
        let parameters: [Parameter]
        let style: JavaScriptArgumentsStyle
        let answer: ScriptType
        let documentation: String?
    }

    /// The class's name, which is the name of the generated object.
    let name: String
    let documentation: String?
    /// The file that declares the class.
    let file: SourceFile
    /// The class's name in its declaration, for errors about the class.
    let node: Syntax
    /// The file the generated code goes to.
    let output: URL
    let tells: [Tell]
    let invocables: [Invocable]
    let questions: [Question]

    /// The names of the generated declarations the window's types refer to, in order.
    var references: [String] {
        tells.flatMap(\.type.references)
            + invocables.flatMap { $0.parameters.flatMap(\.type.references) + ($0.result?.references ?? []) }
            + questions.flatMap { $0.parameters.flatMap(\.type.references) + $0.answer.references }
    }
}

// MARK: - WindowModelBuilder

/// Builds the models of the `@Exposed` classes that name a file, with what they inherit.
struct WindowModelBuilder {
    let index: SourceIndex
    let resolver: TypeResolver
    let language: OutputLanguage
    let emitRoot: URL
    /// The directory that every file goes to, ignoring the directories of the paths, or `nil`.
    let outputDirectory: URL?

    /// The models of the classes that name a file, and the errors found.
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

    /// The `@Exposed` classes from the top of `exposed`'s hierarchy down to `exposed` itself.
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

    /// The model of `exposed`, with the members of every class in `chain`.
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

        /// Records an error from the resolver.
        func report(_ error: ResolutionError) {
            diagnostics.append(error.diagnostic)
        }

        /// Notes that `owner` uses `name`, and reports a name that a superclass already uses.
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

    /// The types of a method's parameters.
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
