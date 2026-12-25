import Crypto
import Foundation

public enum OpenSSHPublicKey {
    public static func line(for publicKey: P256.Signing.PublicKey, comment: String) -> String {
        var blob = Data()
        appendString(Data("ecdsa-sha2-nistp256".utf8), to: &blob)
        appendString(Data("nistp256".utf8), to: &blob)
        appendString(publicKey.x963Representation, to: &blob)
        return "ecdsa-sha2-nistp256 \(blob.base64EncodedString()) \(comment)"
    }

    public static func line(forEd25519 publicKey: Curve25519.Signing.PublicKey, comment: String) -> String {
        var blob = Data()
        appendString(Data("ssh-ed25519".utf8), to: &blob)
        appendString(publicKey.rawRepresentation, to: &blob)
        return "ssh-ed25519 \(blob.base64EncodedString()) \(comment)"
    }

    public static func installCommand(for line: String) -> String {
        let file = "authorized_keys"
        return "(umask 077; mkdir -p ~/.ssh && cd ~/.ssh && "
            + "{ [ -z \"$(tail -c 1 \(file) 2>/dev/null)\" ] || echo >> \(file); } && "
            + "echo '\(line)' >> \(file) && chmod 600 \(file))"
    }

    private static func appendString(_ value: Data, to blob: inout Data) {
        var length = UInt32(value.count).bigEndian
        blob.append(Data(bytes: &length, count: 4))
        blob.append(value)
    }
}
