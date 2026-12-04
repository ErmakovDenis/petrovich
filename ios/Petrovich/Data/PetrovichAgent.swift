import Foundation

/// Локальный «Петрович» без LLM — как Android `PetrovichAgent`: правила + данные парка.
enum PetrovichAgent {
    static func reply(
        history: [ChatMessage],
        anomalies: [Anomaly],
        vehicles: [Vehicle],
        contacts: [StaffContact],
        mutedKinds: Set<String>,
        contextAnomalyId: String?
    ) -> ChatReply {
        let question = history.last(where: { $0.role == .user })?.text ?? ""
        let q = question.lowercased()
        let visible = anomalies.filter { !mutedKinds.contains($0.kind) || $0.id == contextAnomalyId }
        let context = contextAnomalyId.flatMap { id in anomalies.first { $0.id == id } }

        if let ctx = context {
            if let recall = recallReply(q: q, ctx: ctx, anomalies: visible) { return recall }
            if matches(q, #"доказ"#) { return ChatReply(text: ctx.advice) }
            if matches(q, #"что случилось|почему|что произошло"#) {
                return ChatReply(text: ctx.description)
            }
            if matches(q, #"передай|назначь|механик"#) {
                return assignReply(ctx: ctx, contacts: contacts)
            }
        }

        if matches(q, #"напиши|отправь|составь"#), matches(q, #"отчёт|письм|сб\b|безопасн|бухгалтер"#) {
            return emailReply(q: q, context: context, anomalies: visible, contacts: contacts)
        }

        if let vehicle = vehicleMentioned(q: q, vehicles: vehicles) {
            let silent = visible.first {
                $0.vehicleId == vehicle.id
                    && ($0.kind == "nodata" || $0.kind == "data_gap_channel_unavailable")
                    && $0.resolution != .falseAlarm
            }
            if silent != nil, matches(q, #"сколько.*(сожг|расход|топлив|жж[её])"#) {
                let since = silent!.eventDate.formatted(date: .abbreviated, time: .omitted)
                let mechanicNote = silent!.assignedTo != nil ? " Механик уже в курсе." : ""
                return ChatReply(
                    text: "Не могу сказать: датчик на \(vehicle.listName) молчит с \(since).\(mechanicNote)",
                    openAnomalyId: silent!.id,
                    actionLabel: "Разобраться с \(VehiclePlate.shortName(from: vehicle.listName))"
                )
            }
            let target = visible
                .filter { $0.vehicleId == vehicle.id && $0.isNew }
                .sorted(by: AnomalyOrder.compare)
                .first
            if let target {
                return ChatReply(
                    text: "\(vehicle.listName): \(target.title.lowercased()). Открываю карточку.",
                    openAnomalyId: target.id,
                    actionLabel: "Разобраться с \(VehiclePlate.shortName(from: vehicle.listName))"
                )
            }
            return ChatReply(text: "У «\(vehicle.listName)» сейчас нет неразобранных случаев.")
        }

        if matches(q, #"в порядке|всё ли|как дела|не так"#) {
            let pending = visible.filter(\.isNew).sorted(by: AnomalyOrder.compare)
            if pending.isEmpty { return ChatReply(text: "Всё в порядке, замечаний нет.") }
            let top = Array(pending.prefix(2))
            let summary = top.map { a in
                let d = a.description
                let lowered = d.isEmpty ? d : d.prefix(1).lowercased() + d.dropFirst()
                return "у \(a.vehicleName) \(lowered)"
            }.joined(separator: ", ")
            let urgent = pending.contains { $0.severity == .critical }
            let headline = "\(pending.count) \(DailyBrief.plural(pending.count, "проблема", "проблемы", "проблем"))"
            let worst = top[0]
            return ChatReply(
                text: (urgent ? "Срочно. " : "") + "\(headline): \(summary).",
                openAnomalyId: worst.id,
                actionLabel: "Разобраться с \(worst.vehicleShortName)"
            )
        }

        if matches(q, #"недел|сколько аномал"#) {
            let week = weekAnomalies(visible)
            let byCat = MetricCategory.allCases.compactMap { cat -> (MetricCategory, Int)? in
                let n = week.filter { $0.category == cat.rawValue }.count
                return n > 0 ? (cat, n) : nil
            }
            var text = "За 7 дней \(week.count) \(DailyBrief.plural(week.count, "аномалия", "аномалии", "аномалий"))"
            if !byCat.isEmpty {
                text += ": " + byCat.map { "\($0.0.title.lowercased()) — \($0.1)" }.joined(separator: "; ")
            }
            return ChatReply(text: text + ".")
        }

        if matches(q, #"кто больше|топ|жгут|жжёт|расход"#) {
            let counts = Dictionary(grouping: weekAnomalies(visible), by: \.vehicleName)
                .map { ($0.key, $0.value.count) }
                .sorted { $0.1 > $1.1 }
                .prefix(3)
            if counts.isEmpty {
                return ChatReply(text: "За неделю особых нарушителей нет.")
            }
            let line = counts.map { "\($0.0) (\($0.1))" }.joined(separator: ", ")
            return ChatReply(text: "Больше всего аномалий: \(line)")
        }

        if matches(q, #"без связи|не на связи|связь"#) {
            let affected = visible.filter { $0.isNew && $0.kind == "power" }.map(\.vehicleName)
            let unique = Array(Set(affected)).sorted()
            if unique.isEmpty {
                return ChatReply(text: "Проблем со связью не вижу.")
            }
            return ChatReply(text: "Возможны проблемы со связью или питанием: \(unique.joined(separator: ", ")).")
        }

        return ChatReply(
            text: "Не уверен, что понял вопрос. Спросите про конкретную машину, про аномалии за неделю или кто больше всех жжёт топливо."
        )
    }

    private static func recallReply(q: String, ctx: Anomaly, anomalies: [Anomaly]) -> ChatReply? {
        guard matches(q, #"раньше|повтор|уже было|так делал"#) else { return nil }
        if let prev = anomalies.previousOccurrence(of: ctx) {
            let when = prev.eventDate.formatted(date: .abbreviated, time: .omitted)
            return ChatReply(
                text: "Да, \(when) на этой же машине уже было похожее: «\(prev.title.lowercased())»."
            )
        }
        return ChatReply(
            text: "За всё время, что я слежу за парком, похожих случаев на \(ctx.vehicleName) не было. Это первый раз."
        )
    }

    private static func assignReply(ctx: Anomaly, contacts: [StaffContact]) -> ChatReply {
        if let mechanic = contacts.first(where: { $0.role.localizedCaseInsensitiveContains("механ") }) {
            return ChatReply(
                text: "Готов передать «\(mechanic.name)» (\(mechanic.role)).",
                assignable: AssignSuggestion(
                    anomalyId: ctx.id,
                    assigneeName: mechanic.name,
                    assigneeRole: mechanic.role
                )
            )
        }
        return ChatReply(
            text: "В настройках нет контакта с ролью «механик». Добавьте сотрудника на вкладке «Настройки» — и я смогу передавать ему случаи."
        )
    }

    private static func emailReply(
        q: String,
        context: Anomaly?,
        anomalies: [Anomaly],
        contacts: [StaffContact]
    ) -> ChatReply {
        let toAccountant = matches(q, #"бухгалтер|отчёт"#) && !matches(q, #"сб\b|безопасн"#)
        if toAccountant {
            let cal = Calendar.current
            let now = Date()
            let monthAnomalies = anomalies.filter { a in
                a.category == MetricCategory.fuel.rawValue
                    && a.resolution != .falseAlarm
                    && cal.isDate(a.eventDate, equalTo: now, toGranularity: .month)
            }
            let contact = contacts.first { $0.role.localizedCaseInsensitiveContains("бухг") }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "ru_RU")
            formatter.dateFormat = "LLLL yyyy"
            let monthLabel = formatter.string(from: now)
            let body: String
            if monthAnomalies.isEmpty {
                body = "За \(monthLabel) отклонений по топливу не найдено."
            } else {
                let list = monthAnomalies
                    .map { "\($0.vehicleName) — \($0.title.lowercased())" }
                    .joined(separator: "; ")
                body = "За \(monthLabel) по топливу: \(monthAnomalies.count) \(DailyBrief.plural(monthAnomalies.count, "случай", "случая", "случаев")). \(list)"
            }
            return ChatReply(
                text: "Собрал отчёт по топливу за \(monthLabel).",
                emailDraft: LocalEmailDraft(
                    recipientRole: "Бухгалтер",
                    recipientName: contact?.name,
                    recipientEmail: contact?.email.isEmpty == false ? contact?.email : nil,
                    subject: "Отчёт по топливу · \(monthLabel)",
                    body: body
                )
            )
        }
        guard let target = context
            ?? anomalies.filter(\.isNew).sorted(by: AnomalyOrder.compare).first
        else {
            return ChatReply(text: "Сейчас нет открытых случаев, чтобы о них написать.")
        }
        let contact = contacts.first {
            $0.role.localizedCaseInsensitiveContains("сб")
                || $0.role.localizedCaseInsensitiveContains("безопасн")
        }
        let whenText = target.eventDate.formatted(date: .abbreviated, time: .shortened)
        return ChatReply(
            text: "Собрал письмо про \(target.vehicleName).",
            emailDraft: LocalEmailDraft(
                recipientRole: "Начальник СБ",
                recipientName: contact?.name,
                recipientEmail: contact?.email.isEmpty == false ? contact?.email : nil,
                subject: "\(target.vehicleName): \(target.title)",
                body: "\(whenText) у \(target.vehicleName) — \(target.description)"
            )
        )
    }

    private static func vehicleMentioned(q: String, vehicles: [Vehicle]) -> Vehicle? {
        guard q.count >= 3 else { return nil }
        return vehicles.first { v in
            if let plate = v.resolvedPlate ?? v.plate,
               q.contains(plate.lowercased()) { return true }
            let tokens = v.listName.split { $0 == " " || $0 == "-" }.map(String.init)
            return tokens.contains { token in
                token.count >= 3 && q.contains(token.lowercased())
            }
        }
    }

    private static func weekAnomalies(_ anomalies: [Anomaly]) -> [Anomaly] {
        let since = Calendar.current.date(byAdding: .day, value: -6, to: Date()) ?? Date()
        return anomalies.filter {
            $0.resolution != .falseAlarm && $0.eventDate >= since
        }
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
