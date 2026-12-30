import Foundation
import Testing
@testable import TUCore

struct KeychainTests {
    @Test func storesReplacesAndRemoves() {
        let keychain = Keychain(service: "com.taegyu.tutilities.tests.\(UUID().uuidString)")
        defer { keychain.set(nil, for: "a") }
        #expect(keychain.value(for: "a") == nil)
        #expect(keychain.set("one", for: "a"))
        #expect(keychain.set("two", for: "a"))
        #expect(keychain.value(for: "a") == "two")
        #expect(keychain.value(for: "b") == nil)
        #expect(keychain.set("", for: "a"))
        #expect(keychain.value(for: "a") == nil)
    }
}
