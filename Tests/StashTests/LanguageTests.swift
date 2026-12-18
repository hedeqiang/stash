import Testing
@testable import Stash

@Test func supportedLanguage() {
    #expect(["Shelf", "置物架"].contains(L("Shelf", "置物架")))
}
