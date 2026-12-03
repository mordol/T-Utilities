import Testing
import TUCore
@testable import ModAudio

/// Required for every module (Docs/MODULES.md). Checked by Scripts/check-modules.sh.
@MainActor
struct ModuleContractTests {
    @Test func followsModuleContract() async {
        #expect(await ModuleContract.violations(of: AudioModule.self, starting: true) == [])
    }
}
