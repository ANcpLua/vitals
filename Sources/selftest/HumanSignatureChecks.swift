import CryptoKit
import Foundation
import VitalsCore
import VitalsKernel

/// What Alexander's signature covers, and that the Secure Enclave gives none without them.
func runHumanSignatureChecks() async {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("human signature: \(message)") }
    }
    let date = Date(timeIntervalSince1970: 1_797_999_005)
    let recipients = ["@claude-app-1234567890", "neon-nami-de9cf9b1c2"]
    guard let statement = HumanStatement(text: "Bitte pushen.\nDanke 💛", recipients: recipients, at: date) else {
        fail("human signature: two plain addresses made no statement")
    }
    // The same bytes stand in the dotfiles' tests/test_agent_mail_signed_human.py; agent-mail has to build them too.
    expect(String(decoding: statement.bytes, as: UTF8.self) == """
        vitals-human-v1
        2026-12-23T04:10:05Z
        9b1f27bce790b4fa28a788ad6fbeb515d87b602e364e30f59ad8e4a03468f257
        claude-app-1234567890
        neon-nami-de9cf9b1c2
        """, "the statement changed, so agent-mail would refuse every message")
    expect((try? statement.proof(signature: Data([1, 2, 3])))
        == #"{"at":"2026-12-23T04:10:05Z","sig":"AQID","to":["claude-app-1234567890","neon-nami-de9cf9b1c2"]}"#, "the proof has another form")
    for odd in [[], [""], ["@"], ["a\nb"], ["a", "b c"]] {
        expect(HumanStatement(text: "x", recipients: odd, at: date) == nil, "\(odd) made a statement")
    }
    guard SecureEnclave.isAvailable else { print("ok    human signature: statement and proof (no Secure Enclave here)"); return }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("human-key")
    let key = HumanKey(url: file)
    do {
        do { _ = try await key.sign(statement, reason: "test", asking: false); fail("human signature: a missing key signed") }
        catch { expect(error as? HumanKeyError == .noKey, "a missing key gave \(error)") }
        let pem = try key.publicKey()
        expect(try P256.Signing.PublicKey(pemRepresentation: pem).pemRepresentation == pem, "the public key is unreadable")
        expect(try key.publicKey() == pem, "a second call made another key")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        expect(mode == 0o600, "the key's file is open to others")
    } catch { fail("human signature: \(error)") }
    do {
        _ = try await key.sign(statement, reason: "test", asking: false)
        fail("human signature: the enclave signed without Alexander")
    } catch { expect(error is HumanKeyError, "the refusal reads \(error)") }
    do {
        _ = try await key.confirm(reason: "test", asking: false)
        fail("human signature: the enclave took a confirmation without Alexander")
    } catch { expect(error is HumanKeyError, "the refused confirmation reads \(error)") }
    let ended = HumanConfirmation()
    ended.end()
    for (confirmation, what) in [(HumanConfirmation(), "one that nobody gave"), (ended, "one that has ended")] {
        do {
            _ = try await key.sign(statement, reason: "test", asking: false, with: confirmation)
            fail("human signature: the enclave signed with \(what)")
        } catch { expect(error is HumanKeyError, "the refusal of \(what) reads \(error)") }
    }
    print("ok    human signature: statement, proof, and no signature without the person")
}
