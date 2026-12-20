import Foundation
import SwiftDuet

// MARK: - VendingMachine

/// A soda vending machine, whose page shows the credit and sells sodas, which SwiftDuetTestingTests tests from another
/// target, with `@testable import`, as an application's tests do.
@Exposed
class VendingMachine: Window {
    /// A soda.
    enum Soda: String, Codable {
        case cola
        case lemonade
    }

    /// Why a purchase failed.
    enum PurchaseError: Error {
        case notEnoughMoney
        case soldOut
    }

    /// What the display says.
    struct Display: Codable, Equatable {
        var text: String
        var isBlinking = false
    }

    /// The credit, in cents.
    @Tell var credit = 0
    /// The sodas sold, in order.
    @Tell("sold") var dispensed: [Soda] = []
    /// What the display says.
    @Tell var display = Display(text: "Insert coins")
    /// The time of the last sale.
    @Tell var lastSale: Date?
    /// Whether the receipt printer has paper.
    @Tell private(set) var hasPaper = true
    /// The receipts printed.
    @Tell var receipts = 0
    /// The price of each soda, in cents.
    @Tell var prices = ["cola": 150, "lemonade": 120]
    /// A value that can't be represented in JSON, while it's not a number.
    @Tell var temperature = 4.5

    /// The sodas left, by soda.
    private var stock: [Soda: Int] = [.cola: 2, .lemonade: 1]

    override var page: any Page {
        LiteralPage(html: "")
    }

    /// Adds `coin` to the credit.
    @Invocable func insert(coin: Int) {
        credit += coin
    }

    /// Sells `soda`, and asks whether the customer wants a receipt.
    @Invocable func buy(_ soda: Soda) throws(PurchaseError) {
        let price = prices[soda.rawValue] ?? 0
        guard credit >= price else {
            throw .notEnoughMoney
        }
        guard let left = stock[soda], left > 0 else {
            throw .soldOut
        }
        stock[soda] = left - 1
        credit -= price
        dispensed.append(soda)
        lastSale = Date(timeIntervalSince1970: 1_800_000_000)
        display = Display(text: "Receipt?", isBlinking: true)
        Task {
            if await (try? wantsReceipt(for: soda)) == true {
                receipts += 1
                display = Display(text: "Printing")
            }
            else {
                display = Display(text: "Thank you")
            }
        }
    }

    /// Returns the change, and sets the credit to zero.
    @Invocable func returnChange() -> Int {
        defer { credit = 0 }
        return credit
    }

    /// Returns the price of `soda` for `quantity` of them, or `nil` if there aren't so many.
    @Invocable("quote") func price(of soda: Soda, quantity: Int?) -> Int? {
        let quantity = quantity ?? 1
        guard (stock[soda] ?? 0) >= quantity else {
            return nil
        }
        return (prices[soda.rawValue] ?? 0) * quantity
    }

    /// Makes the temperature something that can't be represented in JSON.
    @Invocable func breakThermometer() {
        temperature = .nan
    }

    /// Whether the customer wants a receipt for `soda`.
    @Ask(timeout: 30) func wantsReceipt(for soda: Soda) async throws(AskError) -> Bool

    /// The customer's choice among `sodas`, at most `limit` of them, which the page asks without a time limit.
    @Ask(timeout: nil) func choose(from sodas: [Soda], limit: Int) async throws(AskError) -> [Soda]

    /// Whether the page is ready, asked with no arguments.
    @Ask func isReady() async throws(AskError) -> Bool

    /// Asks the page whether it's ready, and shows the answer, or why there's none, on the display.
    func checkReadiness() {
        Task {
            do {
                display = try await Display(text: isReady() ? "Ready" : "Not ready")
            }
            catch {
                display = Display(text: describe(error))
            }
        }
    }

    /// Asks the customer to choose up to two sodas, and sells the first that they choose.
    func offerChoice() {
        Task {
            if let soda = try? await choose(from: [.cola, .lemonade], limit: 2).first {
                display = Display(text: "Chose \(soda.rawValue)")
            }
        }
    }
}

// MARK: - DeluxeVendingMachine

/// A vending machine that also sells snacks, which inherits the members of `VendingMachine`.
@Exposed
final class DeluxeVendingMachine: VendingMachine {
    /// The snacks sold.
    @Tell var snacks = 0

    /// Sells a snack.
    @Invocable func buySnack() {
        snacks += 1
    }
}

/// Returns what the display says when a question has no answer because of `error`.
private func describe(_ error: any Error) -> String {
    let error = error as? AskError
    switch error {
    case .noAnswer: return "No answer"
    case .timeout: return "Timeout"
    case .cancelled: return "Cancelled"
    case let .failed(type, message): return "Failed: \(type): \(message)"
    case .protocolError, nil: return "Protocol error"
    }
}
