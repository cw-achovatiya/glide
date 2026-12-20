// Signs release checksum lists so Glide's in-app updater can tell a real release from anything else.
//   swift scripts/update-key.swift generate                       new key pair in ~/.glide-release: updates.key (secret) and updates.pub
//   UPDATE_SIGNING_KEY_FILE=PATH swift scripts/update-key.swift sign FILE   prints the base64 signature of FILE
//   UPDATE_SIGNING_KEY=... swift scripts/update-key.swift sign FILE         the same, with the key itself (the CI secret)
//   swift scripts/update-key.swift verify FILE SIGNATURE updates.pub  exits 1 unless the signature holds
// The private key never comes from the command line, so it stays out of process lists.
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

func signingKey() -> Curve25519.Signing.PrivateKey {
    let environment = ProcessInfo.processInfo.environment
    let secret: String
    if let path = environment["UPDATE_SIGNING_KEY_FILE"], !path.isEmpty {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("Cannot read \(path).") }
        secret = text
    } else if let text = environment["UPDATE_SIGNING_KEY"], !text.isEmpty {
        secret = text
    } else {
        fail("Set UPDATE_SIGNING_KEY_FILE to the private key's path, or UPDATE_SIGNING_KEY to the key.")
    }
    guard let raw = Data(base64Encoded: secret.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    else { fail("The signing key is not a base64 Ed25519 private key.") }
    return key
}

let arguments = CommandLine.arguments.dropFirst()
switch (arguments.first, arguments.count) {
case ("generate", 1):
    let home = ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
    let folder = home.appendingPathComponent(".glide-release")
    let secret = folder.appendingPathComponent("updates.key"), pub = folder.appendingPathComponent("updates.pub")
    // A second key would make every copy already installed refuse the next release.
    guard !FileManager.default.fileExists(atPath: secret.path) else { fail("\(secret.path) already exists. Keep using it.") }
    let key = Curve25519.Signing.PrivateKey()
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // The public half first: if the secret cannot be written, running this again starts over cleanly.
        try Data((key.publicKey.rawRepresentation.base64EncodedString() + "\n").utf8).write(to: pub)
        guard FileManager.default.createFile(atPath: secret.path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
                                             attributes: [.posixPermissions: 0o600])
        else { fail("Cannot write \(secret.path).") }
    } catch {
        fail("Cannot write the key pair: \(error.localizedDescription)")
    }
    print("Private key: \(secret.path). Keep it secret and back it up; it cannot be recovered.")
    print("Public key: \(pub.path). Copy it to updates.pub in the project, then rebuild.")
case ("sign", 2):
    let file = arguments[arguments.startIndex + 1]
    guard let signature = try? signingKey().signature(for: contents(file)) else { fail("Signing failed.") }
    print(signature.base64EncodedString())
case ("verify", 4):
    let file = arguments[arguments.startIndex + 1], signature = arguments[arguments.startIndex + 2], pub = arguments[arguments.startIndex + 3]
    guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: base64(file: pub)) else { fail("\(pub) is not an Ed25519 public key.") }
    guard key.isValidSignature(base64(file: signature), for: contents(file)) else { fail("The signature does not match.") }
    print("Signature OK")
default:
    fail("Usage: update-key.swift generate | sign FILE | verify FILE SIGNATURE PUBLIC_KEY")
}
