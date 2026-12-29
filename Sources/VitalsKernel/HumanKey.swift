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

/// One answer of Alexander's to macOS' prompt that covers the signatures after it too. Only the memory of this program
/// holds it: it ends with the program, or with `end`. The key itself is not changed and asks again without it.
public final class HumanConfirmation: @unchecked Sendable {
    fileprivate let context = LAContext()

    public init() {}

    public func end() { context.invalidate() }
}

/// The key that proves Alexander sent a message. It is made in the Secure Enclave and never leaves it; the file
/// holds only a handle this Mac's enclave can open. The enclave signs after Touch ID or the login password and
/// refuses without, so a process that reads the file, or presses the button, gets no signature by itself.
/// While a program holds a `HumanConfirmation`, its button is enough.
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

    /// Shows macOS' own prompt with `reason` and waits for the answer, off the main thread. With a `confirmation` that
    /// `confirm` gave, macOS has its answer already and shows none. Without `asking` the enclave has to refuse, which
    /// the selftest holds it to.
    public func sign(_ statement: HumanStatement, reason: String, asking: Bool = true,
                     with confirmation: HumanConfirmation = HumanConfirmation()) async throws -> String {
        try await statement.proof(signature: signature(for: statement.bytes, reason: reason, asking: asking, with: confirmation))
    }

    /// Asks once for all signatures that follow. The context counts as confirmed from its first signature on, so this
    /// makes one, over bytes that are no `HumanStatement` and prove nothing.
    public func confirm(reason: String, asking: Bool = true) async throws -> HumanConfirmation {
        let confirmation = HumanConfirmation()
        _ = try await signature(for: Data("vitals-human-confirmation".utf8), reason: reason, asking: asking, with: confirmation)
        return confirmation
    }

    private func signature(for bytes: Data, reason: String, asking: Bool, with confirmation: HumanConfirmation) async throws -> Data {
        try await Task.detached {
            let context = confirmation.context
            context.interactionNotAllowed = !asking
            context.localizedReason = reason
            do {
                return try load(context).signature(for: bytes).derRepresentation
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
