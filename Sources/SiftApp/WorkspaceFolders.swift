import Foundation
import SiftCore

extension CategoryTree {
    func subtree(_ root: UUID) -> Set<UUID> {
        var included: Set<UUID> = [root]
        for folder in ordered where folder.parentID.map(included.contains) == true { included.insert(folder.id) }
        return included
    }

    func matchingFolders(_ query: String) -> Set<UUID> {
        var matches = Set<UUID>()
        for folder in ordered where folder.parentID.map(matches.contains) == true || folder.name.localizedStandardContains(query) {
            matches.insert(folder.id)
        }
        return matches
    }
}

@MainActor
extension WorkspaceModel {
    func folderPath(_ id: UUID) -> String {
        categoryTree.path(to: id).map(\.name).joined(separator: " / ")
    }

    private func commitCategories(_ update: [RecordingCategory]) -> Bool {
        guard let store else { return false }
        do {
            let normalized = CategoryTree(update).ordered
            try store.saveCategories(normalized, expectedCurrent: categories)
            categories = normalized
            return true
        } catch is LibraryStore.CategoriesChanged {
            // Refresh only the folder list. The document editor can hold unsaved text.
            if let latest = try? store.categories() {
                categories = latest
                errorMessage = preferences.interfaceLanguage.text(
                    "폴더 목록이 변경되어 새로 불러왔습니다. 다시 시도해 주세요.",
                    "Folders changed and have been reloaded. Please try again.")
            } else {
                errorMessage = preferences.interfaceLanguage.text("폴더 목록을 다시 불러올 수 없습니다.", "Could not reload folders.")
            }
            return false
        } catch {
            errorMessage = preferences.interfaceLanguage.text("폴더 변경을 저장하지 못했습니다. ", "Could not save folder changes. ") + error.localizedDescription
            return false
        }
    }

    @discardableResult
    func addCategory(name: String, parentID: UUID? = nil) -> UUID? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        guard parentID == nil || categories.contains(where: { $0.id == parentID }) else {
            errorMessage = preferences.interfaceLanguage.text("상위 폴더가 삭제되었습니다. 다른 폴더를 선택하세요.", "Parent folder removed. Choose another folder.")
            return nil
        }
        let item = RecordingCategory(name: name, parentID: parentID)
        return commitCategories(categories + [item]) ? item.id : nil
    }

    @discardableResult
    func renameCategory(id: UUID, name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        guard let index = categories.firstIndex(where: { $0.id == id }) else {
            errorMessage = preferences.interfaceLanguage.text("폴더가 이미 삭제되었습니다.", "This folder has been removed.")
            return false
        }
        var update = categories
        update[index].name = name
        return commitCategories(update)
    }

    @discardableResult
    func moveCategory(_ id: UUID, to parentID: UUID?, before siblingID: UUID? = nil) -> Bool {
        guard let update = categoryTree.moving(id, to: parentID, before: siblingID) else { return false }
        return update == categories || commitCategories(update)
    }

    @discardableResult
    func reorderCategory(_ id: UUID, offset: Int) -> Bool {
        guard let folder = categories.first(where: { $0.id == id }), offset == 1 || offset == -1 else { return false }
        let siblings = categoryTree.children(of: folder.parentID)
        guard let index = siblings.firstIndex(where: { $0.id == id }), siblings.indices.contains(index + offset) else { return false }
        let target = offset < 0 ? index - 1 : index + 2
        return moveCategory(id, to: folder.parentID, before: siblings.indices.contains(target) ? siblings[target].id : nil)
    }

    /// Removing a folder never deletes its contents. Reassign only direct recordings.
    func removeCategory(_ category: RecordingCategory) {
        guard let current = categories.first(where: { $0.id == category.id }) else { return }
        let ids = documents.filter { $0.categoryID == current.id }.map(\.id)
        guard commitCategories(categoryTree.removing(current.id)) else { return }
        if filter == .category(current.id) { filter = .all }
        for id in ids {
            patch(id: id) { document in
                if document.categoryID == current.id { document.categoryID = current.parentID }
            }
        }
    }

    @discardableResult
    func moveRecording(_ id: UUID, to parentID: UUID?) -> Bool {
        guard let doc = documents.first(where: { $0.id == id }),
              parentID == nil || categories.contains(where: { $0.id == parentID }) else { return false }
        if doc.categoryID == parentID { return true }
        return patch(id: id) { $0.categoryID = parentID }
    }

    @discardableResult
    func setFavorite(_ id: UUID, _ favorite: Bool) -> Bool {
        patch(id: id) { $0.isFavorite = favorite }
    }
}
