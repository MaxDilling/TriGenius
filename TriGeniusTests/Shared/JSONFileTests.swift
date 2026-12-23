import Testing
import Foundation
@testable import TriGenius

@Test func jsonFile_savesLoadsAndDeletesInOrder() {
    let file = JSONFile("test-\(UUID().uuidString).json")
    file.save(["a": 1])
    #expect((file.load() as? [String: Int]) == ["a": 1])
    // The delete is issued last, so no earlier write may survive it.
    file.save(["a": 2])
    file.delete()
    #expect(file.load() == nil)
}
