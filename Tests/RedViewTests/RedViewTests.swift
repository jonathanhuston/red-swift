import Testing
@testable import RedView

@Test func backendIsNamed() {
    #expect(RedView.backendName == "appkit")
}
