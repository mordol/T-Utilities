import Testing
import TUCore
@testable import ModKeymap

/// Required for every module (Docs/MODULES.md). Checked by Scripts/check-modules.sh.
/// Starting uses the real HID backend; with no saved keymap it reads services but sets nothing.
@MainActor
struct ModuleContractTests {
    @Test func followsModuleContract() async {
        #expect(await ModuleContract.violations(of: KeymapModule.self, starting: true) == [])
    }
}
