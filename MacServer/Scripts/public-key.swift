// Reads a Sparkle private key and prints the public key that goes with it.
import CryptoKit
import Foundation
let s = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
guard let d = Data(base64Encoded: s), let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: d) else { exit(2) }
print(k.publicKey.rawRepresentation.base64EncodedString())
