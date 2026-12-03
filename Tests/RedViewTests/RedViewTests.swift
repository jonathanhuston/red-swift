import Testing
@testable import RedView

@Test func mailboxHandsOverItemsInOrderThenReportsEmpty() {
    let box = LineMailbox()
    #expect(box.take() == nil)
    box.put(.line("a"))
    box.put(.endOfInput)
    #expect(box.take() == .line("a"))
    #expect(box.take() == .endOfInput)
    #expect(box.take() == nil)
}
