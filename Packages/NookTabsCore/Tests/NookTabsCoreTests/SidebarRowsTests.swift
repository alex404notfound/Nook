// Licensed under GPL-3.0. See LICENSE.
#if os(macOS)
import Foundation
import Testing
@testable import NookTabsCore

struct SidebarRowsTests {
    @Test func openBookmarksAndCollapsedBranchesFollowVisibleTabs() {
        var f = Fixture()
        let space = f.spaceA
        let favorite = f.tab("open favorite", in: .favorites(spaceID: space))
        let inactive = f.tab("closed favorite", in: .favorites(spaceID: space))
        let pin = f.tab("open pin", in: .pinned(spaceID: space))
        let unopened = f.tab("closed pin", in: .pinned(spaceID: space))
        let pinnedFolder = f.folder("pins", in: .pinned(spaceID: space))
        let nestedPin = f.tab("nested pin", in: .folder(itemID: pinnedFolder))
        let folder = f.folder("folder", in: .tabs(spaceID: space))
        let parent = f.tab("parent", in: .folder(itemID: folder))
        let child = f.tab("child", in: .folder(itemID: parent))
        let last = f.tab("last", in: .tabs(spaceID: space))
        let foreign = f.tab("other", in: .tabs(spaceID: f.spaceB))
        let open: Set<UUID> = [favorite, pin, nestedPin]
        let rows = f.tree.sidebarRows(space: space, openFolders: [parent], keeping: [], hasOpenPage: open.contains)
        #expect(rows.pinned.map(\.id) == [pin, unopened, pinnedFolder])
        #expect(rows.regular.map(\.id) == [folder, last])
        #expect(rows.extra.map(\.id) == [favorite, pin, nestedPin, parent, child])
        #expect(rows.tabIDs == [last, favorite, pin, nestedPin, parent, child])
        #expect(rows.selectedItems(in: [pin, unopened, favorite, child, last, foreign]) == [unopened, last, favorite, pin, child])
        #expect(rows.selectedItems(in: [pin, inactive, foreign]).isEmpty)
        #expect(rows.selectedItems(in: [unopened]).isEmpty)

        let expanded: Set<UUID> = [folder, parent, pinnedFolder]
        let all = f.tree.sidebarRows(space: space, openFolders: expanded, keeping: [], hasOpenPage: open.contains)
        #expect(all.pinned + all.regular == f.tree.visibleRows(space: space, openFolders: expanded))
        #expect(all.tabIDs == [parent, child, last, favorite, pin, nestedPin])
        #expect(all.selectedItems(in: [parent, child, pin, nestedPin]) == [parent, child, pin, nestedPin])
    }

    @Test func clearCountKeepsCollapsedTrailAndSplit() {
        var f = Fixture()
        let tabs = Parent.tabs(spaceID: f.spaceA)
        let root = f.tab("root", in: tabs)
        let selected = f.tab("selected", in: .folder(itemID: root))
        let left = f.tab("left", in: tabs)
        let right = f.tab("right", in: tabs)
        let loose = f.tab("loose", in: tabs)
        let folder = f.folder("folder", in: tabs)
        f.tab("nested", in: .folder(itemID: folder))
        let keeping = [selected, left, right]
        let rows = f.tree.sidebarRows(space: f.spaceA, openFolders: [], keeping: keeping) { _ in false }
        #expect(rows.looseTabCount == 4)
        #expect(rows.clearCount == 1)
        #expect(f.tree.tabsToClear(in: f.spaceA, keeping: keeping) == [loose])
        #expect(rows.tabIDs.contains(selected))
        #expect(rows.pinned.isEmpty)
    }

    @Test func closingTrailsMatchesIndividualRemovalsAndPreservesGuards() throws {
        var f = Fixture()
        let tabs = Parent.tabs(spaceID: f.spaceA)
        let root = f.tab("root", in: tabs)
        let child = f.tab("child", in: .folder(itemID: root))
        let grandchild = f.tab("grandchild", in: .folder(itemID: child))
        let sibling = f.tab("sibling", in: .folder(itemID: root))
        let other = f.tab("other", in: .tabs(spaceID: f.spaceB))
        let folder = f.folder("folder", in: tabs)
        let nested = f.tab("nested", in: .folder(itemID: folder))
        let pinned = f.tab("pinned", in: .pinned(spaceID: f.spaceA))
        let guarded: Set<UUID> = [child, other, pinned]
        let original = f.tree
        let plan = original.planClosingTrails([folder, child, root, root, nested, UUID(), pinned, other],
                                              guarded: guarded, now: fixedNow)
        #expect(plan.entries.map { $0.items.map(\.id) } == [[root, child, grandchild, sibling], [other]])
        #expect(plan.entries.first?.guarded == [child])
        #expect(plan.entries.last?.guarded == [other])
        var expected = original
        var undo = [Change]()
        for (id, entry) in zip([root, other], plan.entries) {
            var result = try expected.close(id, now: fixedNow)
            result.closed.carry(guarded)
            #expect(result.closed == entry)
            undo.append(result.change)
        }
        f.tree.apply(plan.removal)
        #expect(f.tree == expected)
        checkInvariants(f.tree)
        f.tree.apply(undo[1])
        #expect(f.tree.item(other) != nil && f.tree.item(root) == nil)
        f.tree.apply(undo[0])
        #expect(f.tree == original)
    }

    @Test func automaticArchiveSkipsProtectedTrailsAndReplacesPriorEntries() {
        var f = Fixture()
        let tabs = Parent.tabs(spaceID: f.spaceA)
        let kept = f.tab("kept", in: tabs)
        let protected = f.tab("protected", in: .folder(itemID: kept))
        let idle = f.tab("idle", in: tabs)
        let child = f.tab("child", in: .folder(itemID: idle))
        let second = f.tab("second", in: .tabs(spaceID: f.spaceB))
        var device = DeviceState()
        for id in f.tree.items.keys { device.stampActive(id, at: fixedNow.addingTimeInterval(-7200)) }
        device.guarded = [child, protected]
        let roots = device.idleArchiveRoots(in: f.tree, olderThan: 3600, keeping: [protected], now: fixedNow)
        let plan = f.tree.planClosingTrails(roots, guarded: device.guarded ?? [], now: fixedNow)
        f.tree.apply(plan.removal)
        device.prune(against: f.tree)
        #expect(device.guarded == [protected])
        #expect(f.tree.item(kept) != nil && f.tree.item(protected) != nil)
        let entries = plan.entries.compactMap { ArchiveEntry(closed: $0, reason: .auto, now: fixedNow) }
        var archive = Archive(entries: entries)
        archive.addTrails(entries)
        #expect(archive.entries.map(\.id) == [idle, second])
        #expect(archive.entries.first?.guarded == [child])
        #expect(archive.entries.first?.items.map(\.id) == [idle, child])
    }
}
#endif
