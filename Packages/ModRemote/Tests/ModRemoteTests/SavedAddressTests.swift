import Foundation
import Testing
import TUCore
@testable import ModRemote

@MainActor
struct SavedAddressTests {
    @Test func parsesLinks() {
        func url(_ link: String) -> String? { SavedAddress(link: link).url?.absoluteString }
        #expect(url(" https://my-mac.ts.net:7443\n") == "https://my-mac.ts.net:7443")
        #expect(url("my-mac.ts.net:7443") == "https://my-mac.ts.net:7443")
        #expect(url("http://192.168.0.5:7444/t/code") == "http://192.168.0.5:7444/t/code")
        #expect(url("http://192.168.0.5:7444/t/") == "http://192.168.0.5:7444/")
        #expect(url("") == nil)
        #expect(url("file:///etc/hosts") == nil)
        #expect(SavedAddress(link: "my-mac.ts.net:7443").displayName == "my-mac.ts.net")
    }

    @Test func splitsCodeFromLink() {
        func split(_ link: String) -> [String]? { SavedAddress(link: link).splitCode.map { [$0.link, $0.code] } }
        #expect(split("http://192.168.0.5:7444/t/ABC123 ") == ["http://192.168.0.5:7444/t/", "ABC123"])
        #expect(split("HTTP://192.168.0.5:7444/T/ABC123") == ["HTTP://192.168.0.5:7444/T/", "ABC123"])
        #expect(split("192.168.0.5:7444/t/ABC123") == ["192.168.0.5:7444/t/", "ABC123"])
        #expect(split("http://192.168.0.5:7444/?token=secret&codec=h264") == ["http://192.168.0.5:7444/?token=", "secret&codec=h264"])
        #expect(split("http://192.168.0.5:7444/?codec=h264&token=secret") == ["http://192.168.0.5:7444/?codec=h264&token=", "secret"])
        #expect(split("https://my-mac.ts.net:7443") == nil)
        #expect(split("http://192.168.0.5:7444/t/") == nil)
    }

    private func makeModule(_ defaults: UserDefaults) -> RemoteModule {
        RemoteModule(context: ModuleContext(
            settings: ModuleSettings(defaults: defaults, moduleID: "remote"),
            log: ModuleLog(category: "test"), popover: PopoverControl()
        ))
    }

    private func savedText(_ defaults: UserDefaults) -> String {
        String(decoding: defaults.data(forKey: "module.remote.savedAddresses") ?? Data(), as: UTF8.self)
    }

    @Test func keepsCodeOnlyInKeychain() throws {
        let suite = "SavedAddressTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let module = makeModule(defaults)
        let link = "http://192.168.0.5:7444/t/ABC123"
        var address = SavedAddress(name: "LAN", link: link)
        defer { module.delete(address) }

        #expect(module.save(address))
        #expect(savedText(defaults).contains("LAN") && !savedText(defaults).contains("ABC123"))
        let stored = try #require(makeModule(defaults).savedAddresses.first)
        #expect(module.withCode(stored).url?.absoluteString == link)

        // Renaming without the code (Keychain unreadable) keeps it; a link without one drops it.
        address = stored
        address.name = "Office"
        #expect(module.save(address))
        #expect(module.withCode(address).link == link)
        address.link = "https://office.ts.net:7443"
        #expect(module.save(address))
        #expect(module.withCode(address).link == "https://office.ts.net:7443")

        // Deleting removes the code too.
        address.link = link
        #expect(module.save(address))
        module.delete(address)
        #expect(module.savedAddresses.isEmpty)
        #expect(module.withCode(stored).link == stored.link)
    }

    @Test func movesOldCodesToKeychain() throws {
        let suite = "SavedAddressTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = SavedAddress(name: "LAN", link: "http://192.168.0.5:7444/t/ABC123")
        defaults.set(try JSONEncoder().encode([old]), forKey: "module.remote.savedAddresses")

        let module = makeModule(defaults)
        defer { module.delete(old) }
        module.moveCodesToKeychain()
        #expect(!savedText(defaults).contains("ABC123"))
        #expect(module.withCode(try #require(module.savedAddresses.first)).link == old.link)
    }

    @Test func keepsAddressesAcrossLaunches() throws {
        let suite = "SavedAddressTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func makeModule() -> RemoteModule { self.makeModule(defaults) }

        let module = makeModule()
        var office = SavedAddress(name: "Office", link: "https://office.ts.net:7443")
        module.save(office)
        module.save(SavedAddress(name: "Home", link: "https://home.ts.net:7443"))
        office.name = "Desk"
        module.save(office)
        #expect(makeModule().savedAddresses.map(\.name) == ["Desk", "Home"])

        module.delete(office)
        #expect(makeModule().savedAddresses.map(\.name) == ["Home"])
    }
}
