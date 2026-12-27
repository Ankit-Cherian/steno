/// What a table or a random walk found. Recorded as an error, so the first line of the failure
/// says what went wrong and in which case.
struct GuardProblem: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
