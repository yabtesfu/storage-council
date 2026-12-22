import Testing
@testable import StorageCouncilCore

@Test func versionHasThreeNumericComponents() {
    let components = CoreInfo.version.split(separator: ".", omittingEmptySubsequences: false)
    #expect(components.count == 3)
    #expect(components.allSatisfy { UInt($0) != nil })
}
