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
        #expect(url("") == nil)
        #expect(url("file:///etc/hosts") == nil)
        #expect(SavedAddress(link: "my-mac.ts.net:7443").displayName == "my-mac.ts.net")
    }

    @Test func keepsAddressesAcrossLaunches() throws {
        let suite = "SavedAddressTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func makeModule() -> RemoteModule {
            RemoteModule(context: ModuleContext(
                settings: ModuleSettings(defaults: defaults, moduleID: "remote"),
                log: ModuleLog(category: "test"), popover: PopoverControl()
            ))
        }

        let module = makeModule()
        var office = SavedAddress(name: "Office", link: "https://office.ts.net:7443")
        module.save(office)
        module.save(SavedAddress(name: "Home", link: "https://home.ts.net:7443"))
        office.name = "Desk"
        module.save(office)
        #expect(makeModule().savedAddresses.map(\.name) == ["Desk", "Home"])

        module.savedAddresses.removeAll { $0.id == office.id }
        #expect(makeModule().savedAddresses.map(\.name) == ["Home"])
    }
}
