/// Editing a sent message temporarily replaces the composer. Cancelling or
/// successfully submitting an edit restores the unsent text it displaced.
struct MessageDraft {
    var text = ""
    private(set) var editingID: String?
    private var previousText = ""

    mutating func edit(_ id: String, text: String) {
        guard editingID == nil else { return }
        editingID = id
        previousText = self.text
        self.text = text
    }

    mutating func cancelEdit() {
        guard editingID != nil else { return }
        text = previousText
        previousText = ""
        editingID = nil
    }

    mutating func consume() {
        if editingID != nil { cancelEdit() } else { text = "" }
    }
}
