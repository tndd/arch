import Testing
@testable import ArchCore

@Suite("CommandBarModeState")
struct CommandBarModeStateTests {
    private func type(_ old: String, _ new: String, in state: CommandBarModeState) -> String? {
        state.consumingSpaces(oldQuery: old, newQuery: new).map { "\($0.state)|\($0.query)" }
    }

    @Test func spacesSwitchModesWithoutRemainingInField() {
        #expect(type("", " ", in: .search) == "\(CommandBarModeState.mode(.history))|")
        #expect(type("", " ", in: .mode(.history)) == "picker|")
        #expect(type("", "　", in: .search) == "\(CommandBarModeState.mode(.history))|")
        #expect(type("", "  ta", in: .search) == "picker|ta")
        #expect(type("", " ", in: .picker) == "picker|")
    }

    @Test func ordinaryInputIsLeftAlone() {
        #expect(type("", "a", in: .search) == nil)
        #expect(type("a", "a ", in: .search) == nil)
        // 検索語を入力した後に先頭へ打ったスペースでは、モード選択へ移らない。
        #expect(type("foo", " foo", in: .mode(.history)) == nil)
        #expect(type("", " ", in: .mode(.tabs)) == nil)
    }

    @Test func oneKeyReturnsToSearch() {
        #expect(CommandBarModeState.picker.deletingBackward(query: "") == .search)
        #expect(CommandBarModeState.picker.escaping() == .search)
        #expect(CommandBarModeState.mode(.history).deletingBackward(query: "") == .search)
        #expect(CommandBarModeState.picker.deletingBackward(query: "ta") == nil)
        #expect(CommandBarModeState.search.deletingBackward(query: "") == nil)
        #expect(CommandBarModeState.search.escaping() == nil)
        #expect(CommandBarModeState.mode(.history).escaping() == nil)
    }
}
