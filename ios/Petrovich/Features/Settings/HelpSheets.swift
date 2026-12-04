import SwiftUI

struct NotificationExampleSheet: View {
    @Environment(\.petrovichColors) private var c
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("На экране блокировки")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(c.muted)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("вторник, 29 сентября")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                        Spacer()
                    }
                    Text("03:52")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.white)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("П")
                                .font(.caption.bold())
                                .foregroundStyle(c.onAccent)
                                .frame(width: 22, height: 22)
                                .background(c.accent)
                                .clipShape(Circle())
                            Text("ПЕТРОВИЧ")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(c.ink)
                            Spacer()
                            Text("сейчас")
                                .font(.caption2)
                                .foregroundStyle(c.muted)
                        }
                        Text("Срочно · А101МР66: ушло 140 л топлива")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(c.high)
                        Text("Уровень падал, пока машина стояла. Разберитесь или отметьте ложную тревогу.")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                    }
                    .padding(14)
                    .background(c.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(hex: 0x12213A))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                Text("Срочные приходят даже в тихие часы. Предупреждения можно ограничить до 3 в день.")
                    .font(.subheadline)
                    .foregroundStyle(c.muted)
                Spacer()
            }
            .padding(20)
            .background(c.bg.ignoresSafeArea())
            .navigationTitle("Пример уведомления")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct ConnectionHelpSheet: View {
    @Environment(\.petrovichColors) private var c
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Если не удаётся подключиться")
                        .font(.title3.bold())
                        .foregroundStyle(c.ink)

                    SurfaceCard {
                        Text("Частая причина")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(c.ink)
                        Text("Похоже, у вашего дилера старая версия сервера. Это не ваша ошибка, и данные в безопасности.")
                            .font(.subheadline)
                            .foregroundStyle(c.muted)
                            .padding(.top, 4)
                    }

                    SurfaceCard {
                        Text("Что сказать дилеру")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(c.ink)
                        Text("Нужен сервер АвтоГРАФ.WEB версии 2023.2.3.28 или новее.")
                            .font(.subheadline)
                            .foregroundStyle(c.muted)
                            .padding(.top, 4)
                        Text("Код для поддержки: 404 · сервер дилера")
                            .font(.caption)
                            .foregroundStyle(c.faint)
                            .padding(.top, 8)
                    }

                    SurfaceCard {
                        Text("Ещё проверьте")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(c.ink)
                        Text("Логин и пароль AutoGRAPH, выбранную схему и адрес стенда в «Подключение и данные».")
                            .font(.subheadline)
                            .foregroundStyle(c.muted)
                            .padding(.top, 4)
                    }
                }
                .padding(16)
            }
            .background(c.bg.ignoresSafeArea())
            .navigationTitle("Помощь")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Понятно") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
