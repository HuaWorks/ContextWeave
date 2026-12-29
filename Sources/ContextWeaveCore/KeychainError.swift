import Foundation
import Security

struct KeychainError: LocalizedError {
    let status: OSStatus

    init(_ status: OSStatus) { self.status = status }

    var errorDescription: String? { "Keychain operation failed (\(status))." }
}
