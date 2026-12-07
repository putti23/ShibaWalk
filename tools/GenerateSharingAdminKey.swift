import CryptoKit
import Darwin
import Foundation

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: swift tools/GenerateSharingAdminKey.swift <new-private-key-file>\n".utf8))
    exit(2)
}
umask(0o077)
let key = Curve25519.KeyAgreement.PrivateKey()
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try Data((key.rawRepresentation.base64EncodedString() + "\n").utf8).write(to: output, options: [.withoutOverwriting])
print(key.publicKey.rawRepresentation.base64EncodedString())
