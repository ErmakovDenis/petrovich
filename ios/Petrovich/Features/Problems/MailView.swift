import SwiftUI
import UIKit

/// «Письмо и отчёт» — черновик + PDF, как Android MailScreen.
struct MailView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    @Environment(\.openURL) private var openURL

    let anomalyId: String
    @State private var bodyText = ""
    @State private var editing = false
    @State private var status: String?
    @State private var pdfURL: URL?
    @State private var sharePDF = false

    private var anomaly: Anomaly? {
        fleet.anomalies.first { $0.id == anomalyId }
    }

    private var contact: StaffContact? {
        settings.contacts.first { !$0.email.isEmpty }
            ?? settings.contacts.first { $0.role.localizedCaseInsensitiveContains("безопас") }
            ?? settings.contacts.first
    }

    private var subject: String {
        guard let anomaly else { return "Петрович" }
        let day = anomaly.eventDate.formatted(.dateTime.day().month(.twoDigits))
        return "\(anomaly.vehicleName): \(anomaly.title), \(day)"
    }

    var body: some View {
        ScrollView {
            if let anomaly {
                content(anomaly)
            } else {
                ContentUnavailableView("Событие не найдено", systemImage: "exclamationmark.triangle")
            }
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Письмо и отчёт")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { prepareDraft() }
        .sheet(isPresented: $sharePDF) {
            if let pdfURL {
                ShareSheet(items: [pdfURL])
            }
        }
    }

    @ViewBuilder
    private func content(_ anomaly: Anomaly) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SurfaceCard {
                HStack {
                    Text("Кому").foregroundStyle(c.muted)
                    Spacer()
                    Text(contact?.label ?? "Служба безопасности")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.ink)
                }
                if contact?.email.isEmpty != false {
                    Text("Адрес почты не указан — добавьте в «Настройках», иначе письмо откроется без адресата.")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                        .padding(.top, 4)
                }
                Divider()
                HStack {
                    Text("Тема").foregroundStyle(c.muted)
                    Spacer()
                    Text(subject)
                        .font(.subheadline)
                        .foregroundStyle(c.ink)
                        .multilineTextAlignment(.trailing)
                }
            }

            if editing {
                TextEditor(text: $bodyText)
                    .frame(minHeight: 140)
                    .padding(8)
                    .background(c.surface2)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Text(bodyText)
                    .font(.body)
                    .foregroundStyle(c.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(c.surface2)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }

            HStack(spacing: 8) {
                Image(systemName: "doc.richtext")
                    .foregroundStyle(c.accent)
                Text("Данные события · PDF")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(c.accent)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(c.accentSoft)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 10) {
                SoftButton(title: editing ? "Готово" : "Изменить") {
                    editing.toggle()
                }
                PrimaryButton(title: "Отправить") {
                    send(anomaly)
                }
            }

            SoftButton(title: "Поделиться PDF") {
                if let url = makePDF() {
                    pdfURL = url
                    sharePDF = true
                }
            }

            if let status {
                Text(status).font(.caption).foregroundStyle(c.muted)
            }
        }
        .padding(16)
        .petrovichTabScrollInset()
    }

    private func prepareDraft() {
        guard let anomaly, bodyText.isEmpty else { return }
        let when = anomaly.eventDate.formatted(date: .long, time: .shortened)
        bodyText = "\(when) у \(anomaly.vehicleName) — \(anomaly.description.isEmpty ? anomaly.title : anomaly.description) Прошу проверить."
    }

    private func send(_ anomaly: Anomaly) {
        _ = makePDF()
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = contact?.email ?? ""
        comps.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: bodyText),
        ]
        if let url = comps.url {
            openURL(url)
        }
        Task {
            if let contact {
                try? await fleet.resolveAnomaly(
                    id: anomaly.id,
                    resolution: .inProgress,
                    reason: contact.label,
                    assignedTo: contact.label
                )
            }
            status = "Письмо открыто в почте"
            if let url = pdfURL {
                sharePDF = true
                self.pdfURL = url
            }
        }
    }

    private func makePDF() -> URL? {
        if let url = ReportPDF.make(subject: subject, body: bodyText) {
            pdfURL = url
            return url
        }
        status = "Не удалось создать PDF"
        return nil
    }
}
