import Foundation
import Security
import LocalAuthentication

@main struct KeychainAccessTests {
    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    // These APIs control legacy login-keychain ACL dialogs, not just LAContext UI.
    // Tests inspect only this process's policy; no real Keychain item is accessed.
    static func interactionAllowed() -> Bool {
        var allowed = DarwinBoolean(false)
        expect(SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess, "Read legacy interaction policy")
        return allowed.boolValue
    }

    static func setInteraction(_ allowed: Bool) {
        expect(SecKeychainSetUserInteractionAllowed(allowed) == errSecSuccess, "Set process-local interaction policy")
    }

    static func main() {
        let original = interactionAllowed()
        defer { setInteraction(original) }
        let fixture = Data("fixture-only".utf8)

        for initial in [true, false] {
            setInteraction(initial)
            for interactive in [false, true] {
                for status in [errSecSuccess, errSecInteractionNotAllowed, errSecItemNotFound, errSecAuthFailed] {
                    var calls = 0
                    let data = UsageAccess.readKeychain(service: "Claude Code-credentials", account: nil, interactive: interactive) { query, result in
                        calls += 1
                        let query = query as NSDictionary
                        expect(query[kSecAttrService] as? String == "Claude Code-credentials", "Read only the requested service")
                        expect(query[kSecAttrAccount] == nil, "Claude does not require an account filter")
                        let context = query[kSecUseAuthenticationContext] as? LAContext
                        expect(context?.interactionNotAllowed == !interactive, "Modern Keychain UI follows explicit authorization")
                        expect(interactionAllowed() == (initial && interactive),
                               "Background reads must disable legacy Keychain password dialogs before SecItemCopyMatching")
                        if status == errSecSuccess { result?.pointee = fixture as CFData }
                        return status
                    }
                    expect(calls == 1 && data == (status == errSecSuccess ? fixture : nil), "Return only successful credential reads")
                    expect(interactionAllowed() == initial, "Restore the prior process policy after success or failure")
                }
            }
        }

        setInteraction(true)
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            let interactive = index.isMultiple(of: 2)
            _ = UsageAccess.readKeychain(service: "fixture", account: "account", interactive: interactive) { query, _ in
                expect((query as NSDictionary)[kSecAttrAccount] as? String == "account", "Preserve Vibe account filters")
                expect(interactionAllowed() == interactive, "Concurrent readers must not inherit another reader's policy")
                Thread.sleep(forTimeInterval: 0.001)
                expect(interactionAllowed() == interactive, "Keep policy stable throughout each credential read")
                return errSecInteractionNotAllowed
            }
        }
        expect(interactionAllowed(), "Concurrent reads restore the original policy")
        print("Keychain access tests passed (no real credentials accessed)")
    }
}
