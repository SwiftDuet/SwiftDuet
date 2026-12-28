@testable import TestPageWindows
import Foundation
import SwiftDuet
import SwiftDuetTesting
import Testing

// MARK: - State and invocations

@MainActor
struct TestPageStateTests {
    @Test func theStateArrivesWithHello() throws {
        let page = try TestPage(for: VendingMachine())
        #expect(try page.state.credit == 0)
        #expect(try page.state.dispensed == [])
        #expect(try page.state.display == VendingMachine.Display(text: "Insert coins"))
        #expect(try page.state.lastSale == nil)
        #expect(try page.state.hasPaper)
        #expect(try page.state.prices == ["cola": 150, "lemonade": 120])
        #expect(page.messages.count == 1)
        #expect(page.messages.first?.hasPrefix(#"{"t":"tell","values":{"#) == true)
    }

    @Test func invocationsChangeTheState() throws {
        let page = try TestPage(for: VendingMachine())
        try page.invoke.insert(coin: 100)
        try page.invoke.insert(coin: 100)
        #expect(try page.state.credit == 200)
        #expect(try page.history.credit == [0, 100, 200])
    }

    @Test func theStateArrivesBeforeTheReply() throws {
        let page = try TestPage(for: VendingMachine())
        try page.invoke.insert(coin: 50)
        #expect(page.messages.suffix(2) == [#"{"t":"tell","values":{"credit":50}}"#, #"{"id":1,"ok":null}"#])
    }

    @Test func methodsReturnTheirValues() throws {
        let page = try TestPage(for: VendingMachine())
        try page.invoke.insert(coin: 70)
        #expect(try page.invoke.price(of: .cola, quantity: nil) == 150)
        #expect(try page.invoke.price(of: .lemonade, quantity: 2) == nil)
        #expect(try page.invoke.returnChange() == 70)
        #expect(try page.state.credit == 0)
    }

    @Test func errorsThatMethodsThrowAreBeErrors() throws {
        let page = try TestPage(for: VendingMachine())
        #expect(throws: BeError(type: "PurchaseError", message: "notEnoughMoney")) {
            try page.invoke.buy(.cola)
        }
        #expect(try page.state.dispensed == [])
    }

    @Test func datesAndStructuresKeepTheirTypes() throws {
        let page = try TestPage(for: VendingMachine())
        page.answer.wantsReceipt { _ in false }
        try page.invoke.insert(coin: 150)
        try page.invoke.buy(.cola)
        #expect(try page.state.lastSale == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(try page.state.dispensed == [.cola])
        #expect(try page.state.display == VendingMachine.Display(text: "Receipt?", isBlinking: true))
    }

    @Test func subclassesHaveTheirSuperclassesMembers() throws {
        let page = try TestPage(for: DeluxeVendingMachine())
        try page.invoke.buySnack()
        try page.invoke.insert(coin: 20)
        #expect(try page.state.snacks == 1)
        #expect(try page.state.credit == 20)
    }

    @Test func windowsOfTheTestTargetHaveMembersToo() throws {
        let page = try TestPage(for: NoteWindow())
        try page.invoke.write("buy more cola")
        #expect(try page.state.note == "buy more cola")
        #expect(try page.state.words == [0: "buy", 1: "more", 2: "cola"])
    }
}

// MARK: - Questions

@MainActor
struct TestPageQuestionTests {
    @Test func handlersAnswerQuestions() async throws {
        let page = try TestPage(for: VendingMachine())
        page.answer.wantsReceipt { soda in soda == .cola }
        try page.invoke.insert(coin: 150)
        try page.invoke.buy(.cola)
        try await page.wait { try $0.receipts == 1 }
        #expect(try page.state.display == VendingMachine.Display(text: "Printing"))
    }

    @Test func questionsWithoutAHandlerGetNoAnswer() async throws {
        let machine = VendingMachine()
        let page = try TestPage(for: machine)
        machine.checkReadiness()
        try await page.wait { try $0.display.text == "No answer" }
    }

    @Test func handlersThatThrowFailTheQuestion() async throws {
        let machine = VendingMachine()
        let page = try TestPage(for: machine)
        page.answer.isReady { throw BeError(type: "Busy", message: "later") }
        machine.checkReadiness()
        try await page.wait { try $0.display.text == "Failed: Busy: later" }
    }

    @Test func aHandlerCanBeRemoved() async throws {
        let machine = VendingMachine()
        let page = try TestPage(for: machine)
        page.answer.isReady { true }
        page.answer.isReady(nil)
        machine.checkReadiness()
        try await page.wait { try $0.display.text == "No answer" }
    }

    @Test func heldQuestionsWaitForTheTest() async throws {
        let page = try TestPage(for: VendingMachine())
        let question = page.question.wantsReceipt()
        #expect(!question.isAsked)
        try page.invoke.insert(coin: 150)
        try page.invoke.buy(.lemonade)
        let soda = try await question.asked()
        #expect(soda == .lemonade)
        #expect(question.isPending)
        #expect(page.pendingQuestions == [.init(name: "wantsReceipt", arguments: #"{"for":"lemonade"}"#)])
        #expect(try page.state.display.text == "Receipt?")
        question.answer(true)
        try await page.wait { try $0.receipts == 1 }
        #expect(!question.isPending)
        #expect(page.pendingQuestions.isEmpty)
    }

    @Test func heldQuestionsCanFail() async throws {
        let machine = VendingMachine()
        let page = try TestPage(for: machine)
        let question = page.question.isReady()
        machine.checkReadiness()
        try await question.asked()
        question.fail(type: "Offline", message: "no network")
        try await page.wait { try $0.display.text == "Failed: Offline: no network" }
    }

    @Test func questionsWithSeveralArgumentsGiveATuple() async throws {
        let machine = VendingMachine()
        let page = try TestPage(for: machine)
        let question = page.question.choose()
        machine.offerChoice()
        let arguments = try await question.asked()
        #expect(arguments.from == [.cola, .lemonade])
        #expect(arguments.limit == 2)
        question.answer([.lemonade])
        try await page.wait { try $0.display.text == "Chose lemonade" }
    }

    @Test func handlersOfSeveralArgumentsReceiveThemAll() async throws {
        let machine = VendingMachine()
        let page = try TestPage(for: machine)
        page.answer.choose { sodas, limit in Array(sodas.reversed().prefix(limit)) }
        machine.offerChoice()
        try await page.wait { try $0.display.text == "Chose lemonade" }
    }

    @Test func questionsExpireWithoutWaiting() async throws {
        let page = try TestPage(for: VendingMachine())
        let question = page.question.wantsReceipt()
        try page.invoke.insert(coin: 150)
        try page.invoke.buy(.cola)
        try await question.asked()
        question.expire()
        #expect(!question.isPending)
        try await page.wait { try $0.display.text == "Thank you" }
        #expect(try page.state.receipts == 0)
    }

    @Test func expireAllEndsThePendingQuestions() async throws {
        let page = try TestPage(for: VendingMachine())
        let question = page.question.wantsReceipt()
        try page.invoke.insert(coin: 150)
        try page.invoke.buy(.cola)
        try await question.asked()
        page.expireAll()
        try await page.wait { try $0.display.text == "Thank you" }
    }

    @Test func questionsWithoutATimeLimitDontExpire() async throws {
        let machine = VendingMachine()
        let page = try TestPage(for: machine)
        let question = page.question.choose()
        machine.offerChoice()
        try await question.asked()
        withKnownIssue {
            question.expire()
        }
        #expect(question.isPending)
        question.answer([.cola])
        try await page.wait { try $0.display.text == "Chose cola" }
    }

    @Test func answeringBeforeTheQuestionIsAnIssue() throws {
        let page = try TestPage(for: VendingMachine())
        let question = page.question.wantsReceipt()
        withKnownIssue {
            question.answer(true)
        }
    }

    @Test func aReloadCancelsTheQuestionsAndSendsTheStateAgain() async throws {
        let page = try TestPage(for: VendingMachine())
        let question = page.question.wantsReceipt()
        try page.invoke.insert(coin: 200)
        try page.invoke.buy(.cola)
        try await question.asked()
        page.reload()
        #expect(!question.isPending)
        try await page.wait { try $0.display.text == "Thank you" }
        #expect(try page.history.credit == [0, 200, 50, 50])
    }

    @Test func aFailedNavigationSendsTheStateAgain() throws {
        let page = try TestPage(for: VendingMachine())
        try page.invoke.insert(coin: 10)
        page.failNavigation()
        #expect(try page.history.credit == [0, 10, 10])
    }
}

// MARK: - Connection and errors

@MainActor
struct TestPageConnectionTests {
    @Test func aDisconnectedPageCantInvoke() throws {
        let page = try TestPage(for: VendingMachine())
        page.disconnect()
        #expect(!page.isConnected)
        #expect(throws: TestPageError.self) {
            try page.invoke.insert(coin: 1)
        }
        #expect(try page.state.credit == 0)
    }

    @Test func aNewPageDisconnectsThePreviousOne() throws {
        let machine = VendingMachine()
        let first = try TestPage(for: machine)
        let second = try TestPage(for: machine)
        #expect(!first.isConnected)
        #expect(second.isConnected)
        try second.invoke.insert(coin: 5)
        #expect(try first.state.credit == 0)
    }

    @Test func aWebSitesPageIsRefused() {
        #expect(throws: TestPageError.self) {
            try TestPage(for: BrowserWindow())
        }
    }

    @Test func programmingErrorsAreIssues() throws {
        let page = try TestPage(for: VendingMachine())
        withKnownIssue {
            try page.invoke.breakThermometer()
        }
        #expect(try page.state.temperature == 4.5)
    }

    @Test func integersThatARealPageMayChangeAreIssues() throws {
        let page = try TestPage(for: VendingMachine())
        withKnownIssue {
            try page.invoke.insert(coin: 9_007_199_254_740_993)
        }
        #expect(try page.state.credit == 0)
    }

    @Test func waitingTooLongThrows() async throws {
        let page = try TestPage(for: VendingMachine())
        await #expect(throws: TestPageError("the condition wasn't met within 0.2 seconds")) {
            try await page.wait(timeout: 0.2) { try $0.credit == 1 }
        }
    }

    @Test func questionsThatArentAskedThrow() async throws {
        let page = try TestPage(for: VendingMachine())
        let question = page.question.isReady()
        await #expect(throws: TestPageError.self) {
            try await question.asked(timeout: 0.1)
        }
    }
}
