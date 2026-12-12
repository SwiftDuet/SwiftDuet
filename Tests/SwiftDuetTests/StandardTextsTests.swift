@testable import SwiftDuet
import Testing

/// Runs `body` with other standard texts in use, and then puts back those that were.
@MainActor
private func using<Result>(_ texts: StandardTexts, _ body: () throws -> Result) rethrows -> Result {
    let original = StandardTexts.inUse
    StandardTexts.inUse = texts
    defer { StandardTexts.inUse = original }
    return try body()
}

/// Texts in Portuguese, none of which is a platform's.
private let portuguese: StandardTexts = {
    var texts = StandardTexts()
    texts.about = "&Acerca do Clicker"
    texts.settings = "&Definições…"
    texts.services = "&Serviços"
    texts.hide = "&Ocultar o Clicker"
    texts.hideOthers = "Ocultar &outras"
    texts.showAll = "&Mostrar todas"
    texts.quit = "&Sair"
    texts.undo = "&Desfazer"
    texts.redo = "&Refazer"
    texts.cut = "Cor&tar"
    texts.copy = "&Copiar"
    texts.paste = "C&olar"
    texts.delete = "&Apagar"
    texts.selectAll = "&Selecionar tudo"
    texts.close = "&Fechar"
    texts.minimize = "&Minimizar"
    texts.zoom = "&Ampliar"
    texts.toggleFullScreen = "&Ecrã completo"
    texts.bringAllToFront = "Passar tudo para a &frente"
    texts.fileMenu = "&Ficheiro"
    texts.editMenu = "&Editar"
    texts.windowMenu = "&Janela"
    texts.helpMenu = "Aj&uda"
    texts.dialogTitle = "Clicker"
    texts.okButton = "Está bem"
    texts.cancelButton = "Cancelar"
    return texts
}()

/// The titles of some items, with "—" for separators.
private func titles(_ items: [MenuItem]) -> [String] {
    items.map { $0.isSeparator ? "—" : $0.title }
}

/// The texts that SwiftDuet shows by itself, and the items, menus and dialogs that take them.
@MainActor
struct StandardTextsTests {
    @Test func theyStartAsThePlatformsInEnglish() {
        let texts = StandardTexts()
        #expect([texts.about, texts.copy, texts.selectAll, texts.toggleFullScreen] == [
            "&About \(PlatformApplication.name)",
            "&Copy",
            "Select &All",
            "Enter &Full Screen",
        ])
        #if os(macOS)
            #expect(texts.quit == "&Quit \(PlatformApplication.name)")
            if #available(macOS 13, *) {
                #expect(texts.settings == "&Settings…")
            }
            else {
                #expect(texts.settings == "&Preferences…")
            }
        #elseif os(Windows)
            #expect([texts.quit, texts.settings] == ["E&xit", "&Settings…"])
        #else
            #expect([texts.quit, texts.settings] == ["&Quit", "Pr&eferences"])
        #endif
        #expect([texts.fileMenu, texts.editMenu, texts.windowMenu, texts.helpMenu] == [
            "&File",
            "&Edit",
            "&Window",
            "&Help",
        ])
        #expect([texts.dialogTitle, texts.okButton, texts.cancelButton] == ["Dialog", "OK", "Cancel"])
        #expect(StandardTexts.inUse == texts)
    }

    @Test func theStandardItemsTakeTheirTitlesFromTheTextsInUse() {
        using(portuguese) {
            for item in StandardMenuItem.allCases {
                #expect(MenuItem(standard: item).title == portuguese.title(of: item))
            }
            #expect(MenuItem.copy.title == "&Copiar")
            #expect(MenuItem.settings {
            }.title == "&Definições…")
        }
        #expect(MenuItem.copy.title == StandardTexts().copy)
    }

    @Test func theStandardMenusTakeTheirTitlesFromTheTextsInUse() {
        using(portuguese) {
            #expect(Menu.edit.title == "&Editar")
            #expect(titles(Menu.edit.items) == [
                "&Desfazer",
                "&Refazer",
                "—",
                "Cor&tar",
                "&Copiar",
                "C&olar",
                "&Apagar",
                "&Selecionar tudo",
            ])
            #expect(Menu.window.title == "&Janela")
            #expect(Menu.window {
            }.title == "&Janela")
            #expect(Menu.help {
            }.title == "Aj&uda")
            #expect(Menu.application.title == PlatformApplication.name)
            #expect(MenuBar.standard.menus.map(\.title) == [
                PlatformApplication.name,
                "&Ficheiro",
                "&Editar",
                "&Janela",
            ])
        }
    }

    @Test func theResolvedMenuBarShowsTheTextsInUse() {
        let bar = using(portuguese) {
            ResolvedMenuBar(MenuBar { Menu.edit }, identities: MenuItemIdentities(), owner: "TestWindow")
        }
        #expect(bar.menus.map(\.title.wmm) == ["Editar"])
        #expect(bar.menus[0].items.map { $0.isSeparator ? "—" : $0.title.wmm } == [
            "Desfazer",
            "Refazer",
            "—",
            "Cortar",
            "Copiar",
            "Colar",
            "Apagar",
            "Selecionar tudo",
        ])
    }

    @Test func aTitleOfItsOwnTakesThePlaceOfTheTexts() {
        using(portuguese) {
            #expect(MenuItem.copy.title("&Duplicar").title == "&Duplicar")
            #expect(MenuItem.settings {
            }.title("&Opções").title == "&Opções")
            #expect(Menu.help("&Manual") {
            }.title == "&Manual")
            #expect(ModalDialog.acknowledgement(message: "Saved.", okButtonTitle: "Fine").actions
                .map(\.title) == ["Fine"])
            #expect(ModalDialog.binaryOption(message: "Leave?", secondaryTitle: "Stay", primaryTitle: "Leave").actions
                .map(\.title) == ["Stay", "Leave"])
        }
    }

    @Test func theDialogsTakeTheirButtonsFromTheTextsInUse() {
        using(portuguese) {
            #expect(ModalDialog.acknowledgement(message: "Guardado.").actions.map(\.title) == ["Está bem"])
            #expect(ModalDialog.binaryOption(message: "Sair?").actions.map(\.title) == ["Cancelar", "Está bem"])
            #expect(ModalDialog.binaryOption(message: "Sair?", primaryTitle: "Sair").actions.map(\.title) == [
                "Cancelar",
                "Sair",
            ])
        }
        #expect(ModalDialog.binaryOption(message: "Leave?").actions.map(\.title) == ["Cancel", "OK"])
    }

    @Test func itemsMadeBeforeAChangeKeepTheirTitles() {
        let copy = MenuItem.copy
        let edit = Menu.edit
        using(portuguese) {
            #expect(copy.title == StandardTexts().copy)
            #expect(edit.title == "&Edit")
            #expect(MenuItem.copy.title == "&Copiar")
        }
    }
}
