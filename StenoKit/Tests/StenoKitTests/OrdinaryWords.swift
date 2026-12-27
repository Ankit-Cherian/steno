import Foundation
import StenoKit

/// Results with ordinary words, for tests that aren't about password fields. The app itself has to
/// say each time whether the words are private.
extension InsertResult {
    init(
        status: InsertionStatus, method: InsertionMethod, insertedText: String, errorMessage: String? = nil,
        cleanupOutcome: CleanupOutcome? = nil, usageAnalyticsWarning: String? = nil, pasteAttempted: Bool? = nil, copyReason: InsertionCopyReason? = nil
    ) {
        self.init(
            status: status, method: method, insertedText: insertedText, errorMessage: errorMessage, cleanupOutcome: cleanupOutcome,
            usageAnalyticsWarning: usageAnalyticsWarning, pasteAttempted: pasteAttempted, copyReason: copyReason, copyIsConcealed: nil)
    }
}
