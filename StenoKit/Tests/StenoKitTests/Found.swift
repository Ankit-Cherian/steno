/// Everything a check found wrong, thrown so the failure itself says what it is.
struct Found: Error, CustomStringConvertible {
    let description: String
}
