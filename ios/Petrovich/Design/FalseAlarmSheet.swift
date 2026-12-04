import SwiftUI

/// Общий список причин ложной тревоги — как Android FalseAlarmSheet.
struct FalseAlarmSheet: View {
    @Environment(\.petrovichColors) private var c
    @Environment(\.dismiss) private var dismiss
    @State private var other = ""
    var onPick: (String) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("Почему ложная тревога") {
                    ForEach(FalseAlarmReasons.all, id: \.self) { reason in
                        if reason == "Другое" {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(reason).foregroundStyle(c.ink)
                                TextField("Уточните", text: $other, axis: .vertical)
                                    .lineLimit(2...3)
                                Button("Закрыть как ложную") {
                                    let text = other.trimmingCharacters(in: .whitespacesAndNewlines)
                                    onPick(text.isEmpty ? reason : text)
                                    dismiss()
                                }
                            }
                        } else {
                            Button(reason) {
                                onPick(reason)
                                dismiss()
                            }
                            .foregroundStyle(c.ink)
                        }
                    }
                }
            }
            .navigationTitle("Ложная тревога")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
