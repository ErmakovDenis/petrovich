import SwiftUI

struct ContactsView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.petrovichColors) private var c
    @State private var editing: StaffContact?
    @State private var showEditor = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SurfaceCard {
                    Text("Кому звонить и писать при разборе проблем. Контакты с email уходят в чат, если включены «Письма из чата».")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                }

                SettingsSwitchRow(
                    title: "Письма из чата",
                    subtitle: "Петрович может готовить черновики на стенде; отправка только после вашего «Отправить»",
                    isOn: $settings.emailsFromChat
                )
                .padding(.horizontal, 4)

                ForEach(settings.contacts) { contact in
                    SurfaceCard {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(contact.name).font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                                Text(contact.role).font(.caption).foregroundStyle(c.muted)
                                if !contact.phone.isEmpty {
                                    Text(contact.phone).font(.caption2).foregroundStyle(c.faint)
                                }
                                if !contact.email.isEmpty {
                                    Text(contact.email).font(.caption2).foregroundStyle(c.faint)
                                }
                            }
                            Spacer()
                            Button("Изменить") {
                                editing = contact
                                showEditor = true
                            }
                        }
                    }
                }

                SoftButton(title: "Добавить контакт") {
                    editing = StaffContact(name: "", role: "")
                    showEditor = true
                }
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Контакты")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showEditor) {
            ContactEditorSheet(
                contact: editing ?? StaffContact(name: "", role: ""),
                onSave: { saved in
                    if let i = settings.contacts.firstIndex(where: { $0.id == saved.id }) {
                        settings.contacts[i] = saved
                    } else if !saved.name.trimmingCharacters(in: .whitespaces).isEmpty {
                        settings.contacts.append(saved)
                    }
                    showEditor = false
                },
                onDelete: { id in
                    settings.contacts.removeAll { $0.id == id }
                    showEditor = false
                }
            )
        }
    }
}

private struct ContactEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.petrovichColors) private var c
    @State var contact: StaffContact
    var onSave: (StaffContact) -> Void
    var onDelete: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Имя", text: $contact.name)
                TextField("Роль", text: $contact.role)
                Section {
                    HStack {
                        ForEach(["Механик", "СБ", "Бухгалтер", "Диспетчер"], id: \.self) { role in
                            Button(role) { contact.role = role }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(contact.role == role ? c.accent : c.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(contact.role == role ? c.accentSoft : c.surface2)
                                .clipShape(Capsule())
                        }
                    }
                } header: {
                    Text("Быстрый выбор роли")
                }
                TextField("Телефон", text: $contact.phone)
                    .keyboardType(.phonePad)
                TextField("Email", text: $contact.email)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
            }
            .navigationTitle("Контакт")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { onSave(contact) }
                        .disabled(contact.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Удалить", role: .destructive) { onDelete(contact.id) }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
