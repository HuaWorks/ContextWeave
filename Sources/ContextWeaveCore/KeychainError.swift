import Foundation
import Security

public struct KeychainError: LocalizedError {
    let status: OSStatus

    init(_ status: OSStatus) { self.status = status }

    public var errorDescription: String? { "Keychain operation failed (\(status))." }
}
