import XCTest
@testable import CodefolioData

final class FolderOutlineTests: XCTestCase {
  func testCollapseAndFilteredAncestorPath() {
    let parent = Entry(title: "技术日记", kind: "folder")
    let child = Entry(title: "Docker", kind: "folder", folder: parent.id)
    let leaf = Entry(title: "多阶段构建", kind: "folder", folder: child.id)
    let peer = Entry(title: "工作", kind: "folder")
    let folders = [leaf, peer, child, parent]
    func rows(_ expanded: Set<String>, _ filter: String = "") -> [FolderOutline.Row] {
      FolderOutline.rows(in: folders, expanded: expanded, filter: filter, sortedByTitle: false)
    }
    XCTAssertEqual(rows([]).map(\.id), [peer.id, parent.id])
    XCTAssertEqual(rows([parent.id]).map(\.id), [peer.id, parent.id, child.id])
    XCTAssertEqual(rows([parent.id, child.id]).map(\.depth), [0, 0, 1, 2])
    XCTAssertEqual(rows([], "构建").map(\.id), [parent.id, child.id, leaf.id])
  }

  func testOrphansAndCyclesRemainReachable() {
    var a = Entry(title: "A", kind: "folder")
    let b = Entry(title: "B", kind: "folder", folder: a.id)
    a.folder = b.id
    let c = Entry(title: "C", kind: "folder", folder: "missing")
    let items = [a,b,c]
    XCTAssertEqual(FolderOutline.rows(in: items, expanded: Set(items.map(\.id)), filter: "",
                                      sortedByTitle: true).map(\.id), items.map(\.id))
  }
}
