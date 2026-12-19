// Signs release checksum lists so Glide's in-app updater can tell a real release from anything else.
//   swift scripts/update-key.swift generate                       new key pair: private key to keep secret, public key for updates.pub
//   UPDATE_SIGNING_KEY=... swift scripts/update-key.swift sign FILE   prints the base64 signature of FILE
//   swift scripts/update-key.swift verify FILE SIGNATURE updates.pub  exits 1 unless the signature holds
// The private key is read from the environment, never from the command line, so it stays out of process lists.
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func base64(file path: String) -> Data {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines))
    else { fail("\(path) is not base64.") }
    return data
}

func contents(_ path: String) -> Data {
    guard let data = FileManager.default.contents(atPath: path) else { fail("Cannot read \(path).") }
    return data
}

let arguments = CommandLine.arguments.dropFirst()
switch (arguments.first, arguments.count) {
case ("generate", 1):
    let key = Curve25519.Signing.PrivateKey()
    print("Private key (secret UPDATE_SIGNING_KEY): \(key.rawRepresentation.base64EncodedString())")
    print("Public key (file updates.pub): \(key.publicKey.rawRepresentation.base64EncodedString())")
case ("sign", 2):
    guard let secret = ProcessInfo.processInfo.environment["UPDATE_SIGNING_KEY"], !secret.isEmpty else {
        fail("UPDATE_SIGNING_KEY is not set.")
    }
    guard let raw = Data(base64Encoded: secret.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    else { fail("UPDATE_SIGNING_KEY is not a base64 Ed25519 private key.") }
    let file = arguments[arguments.startIndex + 1]
    guard let signature = try? key.signature(for: contents(file)) else { fail("Signing failed.") }
    print(signature.base64EncodedString())
case ("verify", 4):
    let file = arguments[arguments.startIndex + 1], signature = arguments[arguments.startIndex + 2], pub = arguments[arguments.startIndex + 3]
    guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: base64(file: pub)) else { fail("\(pub) is not an Ed25519 public key.") }
    guard key.isValidSignature(base64(file: signature), for: contents(file)) else { fail("The signature does not match.") }
    print("Signature OK")
default:
    fail("Usage: update-key.swift generate | sign FILE | verify FILE SIGNATURE PUBLIC_KEY")
}
