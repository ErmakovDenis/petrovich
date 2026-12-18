package ru.petrovich.telemetry.anomaly

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import ru.petrovich.telemetry.MainActivity
import ru.petrovich.telemetry.R
import ru.petrovich.telemetry.data.VehiclePlate
import ru.petrovich.telemetry.ui.common.label

/** Уведомления об аномалиях; в тестах — подставные. */
interface AnomalyNotifications {
    fun canNotify(): Boolean

    fun notify(all: List<Anomaly>, pushCritical: Boolean = true, pushWarning: Boolean = true)

    companion object {
        /**
         * О чём уведомлять: информационные события (например, кратковременное пропадание питания) — только в списке,
         * без уведомления; остальное — по выбору владельца (настройки уведомлений).
         */
        fun wanted(all: List<Anomaly>, pushCritical: Boolean, pushWarning: Boolean): List<Anomaly> = all.filter {
            when (it.severity) {
                Severity.CRITICAL -> pushCritical
                Severity.WARNING -> pushWarning
                Severity.INFO -> false
            }
        }
    }
}

class AnomalyNotifier(private val context: Context) : AnomalyNotifications {

    fun createChannel() {
        val channel = NotificationChannel(
            CHANNEL_ID,
            context.getString(R.string.channel_anomalies_name),
            NotificationManager.IMPORTANCE_HIGH,
        ).apply { description = context.getString(R.string.channel_anomalies_desc) }
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }

    override fun notify(all: List<Anomaly>, pushCritical: Boolean, pushWarning: Boolean) {
        val anomalies = AnomalyNotifications.wanted(all, pushCritical, pushWarning)
        if (anomalies.isEmpty() || !canNotify()) return
        val manager = NotificationManagerCompat.from(context)

        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(MainActivity.EXTRA_OPEN_TAB, MainActivity.TAB_ANOMALIES)
        }
        val pending = PendingIntent.getActivity(
            context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        // На экране блокировки — только общий текст, без названий машин и описаний.
        val publicVersion = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("Обнаружены аномалии")
            .setContentText("Разблокируйте устройство, чтобы посмотреть подробности")
            .build()

        // Отдельные уведомления для первых нескольких + сводное.
        anomalies.sortedByDescending { it.severity }.take(5).forEach { a ->
            // Формат заголовка — «Срочно · А101МР66: ушло 140 л топлива» (3.3 «Уведомления»).
            val who = VehiclePlate.fromName(a.vehicleName) ?: a.vehicleName
            val n = NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle("${a.severity.label()} · $who: ${a.title}")
                .setContentText(a.description)
                .setStyle(NotificationCompat.BigTextStyle().bigText(a.description))
                .setPriority(if (a.severity == Severity.CRITICAL) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_DEFAULT)
                .setCategory(NotificationCompat.CATEGORY_ALARM)
                .setGroup(GROUP)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setPublicVersion(publicVersion)
                .setContentIntent(pending)
                .addAction(0, "Разберись", pending)
                .addAction(0, "Напомнить утром", pending)
                .setAutoCancel(true)
                .build()
            manager.notify(a.id.hashCode(), n)
        }
        val summary = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("Выявлено аномалий: ${anomalies.size}")
            .setContentText(anomalies.map { VehiclePlate.fromName(it.vehicleName) ?: it.vehicleName }.distinct().joinToString())
            .setGroup(GROUP)
            .setGroupSummary(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion)
            .setContentIntent(pending)
            .setAutoCancel(true)
            .build()
        manager.notify(SUMMARY_ID, summary)
    }

    /** Утренний доклад: один пуш со сводкой за сутки, открывает приложение на «Главной». */
    fun notifyDailyReport(data: ru.petrovich.telemetry.ui.home.HomeData) {
        if (!canNotify()) return
        val body = if (data.pendingCount == 0) {
            "Замечаний нет."
        } else {
            buildString {
                append(data.topLines.joinToString(". ") { (vehicle, what) -> "$vehicle — $what" })
                if (data.moreCount > 0) append(". И ещё ${data.moreCount}.")
            }
        }
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pending = PendingIntent.getActivity(context, 1, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val n = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("Петрович · ${data.verdict}")
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setContentIntent(pending)
            .setAutoCancel(true)
            .build()
        NotificationManagerCompat.from(context).notify(REPORT_ID, n)
    }

    fun notifyMail() {
        if (!canNotify()) return
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(MainActivity.EXTRA_OPEN_TAB, MainActivity.TAB_CHAT)
        }
        val pending = PendingIntent.getActivity(context, 2, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("Петрович · Новая почта")
            .setContentText("Откройте чат и напишите «Разбери почту»")
            .setCategory(NotificationCompat.CATEGORY_EMAIL)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setContentIntent(pending)
            .setAutoCancel(true)
            .build()
        NotificationManagerCompat.from(context).notify("inbox", 1, notification)
    }

    override fun canNotify(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    companion object {
        const val CHANNEL_ID = "anomalies"
        private const val GROUP = "ru.petrovich.telemetry.ANOMALIES"
        private const val SUMMARY_ID = 1
        private const val REPORT_ID = 2
    }
}
