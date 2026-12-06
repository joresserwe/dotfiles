import Foundation
import LocalAuthentication
import Security

let item: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "dotfiles.bwc",
    kSecAttrAccount as String: "master-password",
]

func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data("bw-touchid: \(message)\n".utf8))
    exit(code)
}

func stored() -> Bool {
    var query = item
    query[kSecReturnAttributes as String] = true
    return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
}

func authenticate() -> Bool {
    let context = LAContext()
    let done = DispatchSemaphore(value: 0)
    var granted = false
    context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "unlock the Bitwarden vault") { success, _ in
        granted = success
        done.signal()
    }
    done.wait()
    return granted
}

switch CommandLine.arguments.dropFirst().first {
case "get":
    guard stored() else { exit(1) }
    guard authenticate() else { fail("authentication failed", 2) }
    var query = item
    query[kSecReturnData as String] = true
    var data: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &data) == errSecSuccess, let password = data as? Data else {
        fail("cannot read the keychain item", 3)
    }
    FileHandle.standardOutput.write(password)
case "set":
    let password = FileHandle.standardInput.readDataToEndOfFile()
    guard !password.isEmpty else { fail("empty password", 3) }
    SecItemDelete(item as CFDictionary)
    var attributes = item
    attributes[kSecAttrLabel as String] = "bwc master password"
    attributes[kSecValueData as String] = password
    let status = SecItemAdd(attributes as CFDictionary, nil)
    guard status == errSecSuccess else { fail("cannot save to the keychain (\(status))", 3) }
case "delete":
    let status = SecItemDelete(item as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { fail("cannot delete (\(status))", 3) }
default:
    fail("usage: bw-touchid get|set|delete", 64)
}
