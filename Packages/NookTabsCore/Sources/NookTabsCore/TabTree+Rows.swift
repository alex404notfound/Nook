// Licensed under GPL-3.0. See LICENSE.
import Foundation

extension TabTree {
    /// Sidebar rows for one space: the pinned section, then the tabs section. The children of a
    /// folder or a parent tab appear only while it is open. Pass nil to include every descendant.
    public func visibleRows(space spaceID: UUID, openFolders: Set<UUID>?) -> [Row] {
        var rows: [Row] = []
        visitRows(space: spaceID, groups: childrenByParent(), openFolders: openFolders, includeHidden: false) { row, _ in
            rows.append(row)
        }
        return rows
    }

    /// When including hidden rows, a collapsed ancestor hides the entire branch from the outline.
    private func visitRows(space spaceID: UUID, groups: [Parent: [Item]], openFolders: Set<UUID>?,
                           includeHidden: Bool, visit: (Row, Bool) -> Void) {
        func walk(_ parent: Parent, depth: Int, section: SidebarSection, visible: Bool) {
            for child in groups[parent] ?? [] {
                let hasChildren = !child.isFolder && groups[.folder(itemID: child.id)] != nil
                visit(Row(item: child, depth: depth, section: section, hasChildren: hasChildren), visible)
                if child.isFolder || hasChildren {
                    let expanded = visible && (openFolders?.contains(child.id) ?? true)
                    if expanded || includeHidden {
                        walk(.folder(itemID: child.id), depth: depth + 1, section: section, visible: expanded)
                    }
                }
            }
        }
        walk(.pinned(spaceID: spaceID), depth: 0, section: .pinned, visible: true)
        walk(.tabs(spaceID: spaceID), depth: 0, section: .tabs, visible: true)
    }

    #if os(macOS)
    /// Derive both sections, open pages outside the outline and Clear's count from one sorted index.
    public func sidebarRows(space spaceID: UUID, openFolders: Set<UUID>, keeping: [UUID],
                            hasOpenPage: (UUID) -> Bool) -> SidebarRows {
        let groups = childrenByParent()
        let kept = trailRoots(of: keeping)
        var result = SidebarRows()
        result.extra = (groups[.favorites(spaceID: spaceID)] ?? []).filter { hasOpenPage($0.id) }
        visitRows(space: spaceID, groups: groups, openFolders: openFolders, includeHidden: true) { row, visible in
            switch row.section {
            case .pinned:
                if visible { result.pinned.append(row) }
                if !row.item.isFolder && hasOpenPage(row.id) { result.extra.append(row.item) }
            case .tabs:
                if visible { result.regular.append(row) }
                guard !row.item.isFolder else { return }
                if visible { result.tabIDs.append(row.id) } else { result.extra.append(row.item) }
                if row.depth == 0 {
                    result.looseTabCount += 1
                    if !kept.contains(row.id) { result.clearCount += 1 }
                }
            }
        }
        result.tabIDs.append(contentsOf: result.extra.map(\.id))
        return result
    }
    #endif

    /// Where a drop lands, given the visible rows of one section.
    ///
    /// `index` is the insertion slot (0...rows.count): the drop goes before `rows[index]`, at the
    /// same level as that row. `intoFolder` means the pointer is over the middle of the folder
    /// row at `index`, and the drop becomes that folder's first child. `dragged` is excluded as
    /// a neighbor so dropping an item next to itself keeps its place.
    public func dropTarget(section: Parent, rows: [Row], index: Int, intoFolder: Bool, dragged: UUID?) -> (parent: Parent, after: UUID?) {
        let slot = max(0, min(index, rows.count))
        // A slot on the dragged item or inside its own subtree keeps the item where it is.
        if let dragged, let moving = item(dragged), slot < rows.count {
            let target = rows[slot].item.id
            if target == dragged || folderChain(of: target)?.folders.contains(dragged) == true {
                let siblings = children(of: moving.parent)
                let position = siblings.firstIndex(where: { $0.id == dragged }) ?? 0
                return (moving.parent, position > 0 ? siblings[position - 1].id : nil)
            }
        }
        if intoFolder, slot < rows.count, rows[slot].item.isFolder, rows[slot].item.id != dragged {
            return (.folder(itemID: rows[slot].item.id), nil)
        }
        let parent = slot < rows.count ? rows[slot].item.parent : section
        let siblings = children(of: parent).filter { $0.id != dragged }
        guard slot < rows.count, let position = siblings.firstIndex(where: { $0.id == rows[slot].item.id }) else {
            return (parent, siblings.last?.id)
        }
        return (parent, position > 0 ? siblings[position - 1].id : nil)
    }
}

#if os(macOS)
/// A single space's sidebar. The pinned section can be folded separately from its folders.
public struct SidebarRows {
    public fileprivate(set) var pinned: [Row] = []
    public fileprivate(set) var regular: [Row] = []
    public fileprivate(set) var extra: [Item] = []
    public fileprivate(set) var tabIDs: [UUID] = []
    public fileprivate(set) var looseTabCount = 0
    public fileprivate(set) var clearCount = 0

    public init() {}

    /// A pinned tab whose open page also has a row at the end counts only at that position.
    public func selectedItems(in selection: Set<UUID>) -> [UUID] {
        guard selection.count > 1 else { return [] }
        let projected = Set(extra.map(\.id))
        var ids = pinned.compactMap { selection.contains($0.id) && !projected.contains($0.id) ? $0.id : nil }
        ids.append(contentsOf: regular.compactMap { selection.contains($0.id) ? $0.id : nil })
        ids.append(contentsOf: extra.compactMap { selection.contains($0.id) ? $0.id : nil })
        return ids.count > 1 ? ids : []
    }
}
#endif
