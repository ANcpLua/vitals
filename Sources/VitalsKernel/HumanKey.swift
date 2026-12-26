import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Security
import VitalsCore

public enum HumanKeyError: LocalizedError, Equatable {
    case noEnclave, noKey, cancelled, failed(String)

    public var errorDescription: String? {
        switch self {
        case .noEnclave: "This Mac has no Secure Enclave, so Vitals can't prove who sends."
        case .noKey: "There is no signing key yet. Run `vitals human-key` once."
        case .cancelled: "Not sent: you didn't confirm it."
        case .failed(let detail): "Not sent: \(detail)"
        }
    }
}

/// The key that proves Alexander sent a message. It is made in the Secure Enclave and never leaves it; the file
/// holds only a handle this Mac's enclave can open. The enclave signs after Touch ID or the login password and
/// refuses without, so a process that reads the file, or presses the button, gets no signature by itself.
public struct HumanKey: Sendable {
    private let url: URL

    public init(url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Vitals/human-key")) {
        self.url = url
    }

    /// The public key for agent-mail's `human_key.pem`; makes the key on the first call. Asks for nothing.
    public func publicKey() throws -> String {
        guard SecureEnclave.isAvailable else { throw HumanKeyError.noEnclave }
        if !FileManager.default.fileExists(atPath: url.path) { try create() }
        return try load(LAContext()).publicKey.pemRepresentation
    }

    /// Shows macOS' own prompt with `reason` and waits for the answer, off the main thread. Without `asking` the
    /// enclave has to refuse, which the selftest holds it to.
    public func sign(_ statement: HumanStatement, reason: String, asking: Bool = true) async throws -> String {
        try await Task.detached {
            let context = LAContext()
            context.interactionNotAllowed = !asking
            context.localizedReason = reason
            do {
                return try statement.proof(signature: load(context).signature(for: statement.bytes).derRepresentation)
            } catch let error as HumanKeyError {
                throw error
            } catch {
                throw Self.readable(error as NSError)
            }
        }.value
    }

    static func readable(_ error: NSError) -> HumanKeyError {
        let cancelled: [LAError.Code] = [.userCancel, .appCancel, .systemCancel, .authenticationFailed]
        if error.domain == LAError.errorDomain, cancelled.map(\.rawValue).contains(error.code) { return .cancelled }
        return .failed(error.localizedDescription)
    }

    private func load(_ context: LAContext) throws -> SecureEnclave.P256.Signing.PrivateKey {
        guard let handle = try? Data(contentsOf: url) else { throw HumanKeyError.noKey }
        return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: handle, authenticationContext: context)
    }

    private func create() throws {
        var failure: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .userPresence], &failure) else {
            throw HumanKeyError.failed(failure?.takeRetainedValue().localizedDescription ?? "no access control")
        }
        let handle = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access).dataRepresentation
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // O_EXCL: an existing key is never replaced, because agent-mail knows only its public half.
        let descriptor = Darwin.open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw HumanKeyError.failed(String(cString: strerror(errno))) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try file.write(contentsOf: handle)
            try file.synchronize()
        } catch {
            try? file.close()
            _ = Darwin.unlink(url.path)
            throw error
        }
    }
}
