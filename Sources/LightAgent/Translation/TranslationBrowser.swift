import SwiftUI

struct TranslationBrowser: View {
    let assistant: Assistant
    @State private var confirmingClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("翻译历史").font(.headline)
                Spacer()
                Text("退出应用后清除").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(assistant.translations) { thread in
                        row(thread)
                    }
                }
            }
            .frame(height: CGFloat(min(assistant.translations.count, 7)) * 38 - 2)
            Divider()
            HStack {
                if confirmingClear {
                    Text("清空当前翻译会话？")
                    Spacer()
                    Button("取消") { confirmingClear = false }
                    Button("清空", role: .destructive, action: assistant.clearTranslation)
                } else {
                    Button {
                        confirmingClear = true
                    } label: {
                        Label("清空当前翻译会话", systemImage: "eraser")
                    }
                    .buttonStyle(.link)
                    .disabled(assistant.translation.isEmpty)
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 23)
        }
        .frame(width: 310)
        .padding(12)
    }

    private func row(_ thread: Translation) -> some View {
        let selected = thread.id == assistant.translation.id
        return Button {
            assistant.openTranslation(thread.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").opacity(selected ? 1 : 0)
                Text(thread.title).lineLimit(1)
                Spacer(minLength: 2)
                if thread.running { ProgressView().controlSize(.mini) }
                Text("\(thread.count) 条").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .frame(height: 36)
        }
        .buttonStyle(QuietButton(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
