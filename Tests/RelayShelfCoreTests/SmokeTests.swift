import Testing
@testable import RelayShelfCore

struct CoreNamespaceTests {
    @Test
    func coreNamespaceIsAvailable() {
        #expect(RelayShelfCore.version == "1.0.0")
    }
}
