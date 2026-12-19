import LightCore

/// Editing a sent message temporarily replaces the composer. Cancelling or
/// successfully submitting an edit restores the unsent text it displaced.
struct MessageDraft {
    var text = ""
    var files: [PromptFile] = []
    private(set) var editingID: String?
    private(set) var affected: [String] = []
    private var previousText = ""
    private var previousFiles: [PromptFile] = []

    mutating func edit(_ id: String, text: String, affected: [String] = [], files: [PromptFile] = []) {
        guard editingID == nil else { return }
        editingID = id
        self.affected = affected
        previousText = self.text
        previousFiles = self.files
        self.files = files
        self.text = text
    }

    mutating func cancelEdit() {
        guard editingID != nil else { return }
        text = previousText
        files = previousFiles
        previousFiles = []
        previousText = ""
        editingID = nil
        affected = []
    }

    mutating func consume() {
        if editingID != nil { cancelEdit() } else { text = ""; files = [] }
    }
}
