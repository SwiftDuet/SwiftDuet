// MARK: - OptionSet + Set

extension OptionSet where Element == Self {
    /// Adds `member` if `isIncluded` is `true`, and removes it otherwise.
    mutating func set(_ member: Self, _ isIncluded: Bool) {
        if isIncluded {
            insert(member)
        }
        else {
            remove(member)
        }
    }
}
