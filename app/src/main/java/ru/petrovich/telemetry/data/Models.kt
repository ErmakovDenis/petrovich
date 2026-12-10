package ru.petrovich.telemetry.data

import java.time.LocalDate
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter

// Сериализация — контракт со стендом (ml/fleet_service, schemas/contract.py): camelCase, время без пояса.

@Serializable
data class Vehicle(
    val id: String,
    val name: String,
    val group: String? = null,
    /** Гос. номер, если есть в AutoGRAPH или удаётся вытащить из [name]. */
    val plate: String? = null,
) {
    /** Для уведомлений и кнопок: гос. номер, иначе имя. */
    val shortLabel: String get() = plate?.takeIf { it.isNotBlank() } ?: name

    /** Подпись с номером: если номер уже в имени — само [name], иначе «имя + номер». */
    val label: String
        get() {
            val p = plate?.takeIf { it.isNotBlank() } ?: return name
            val compactName = name.replace(" ", "")
            val compactPlate = p.replace(" ", "")
            return if (compactPlate.contains(compactName, ignoreCase = true) ||
                compactName.contains(compactPlate, ignoreCase = true)
            ) name else "$name $p"
        }

    /** Номер из [plate] или из [name] — для списков виджетов («По машинам»). */
    fun withPlateResolved(): Vehicle =
        if (!plate.isNullOrBlank()) this else copy(plate = VehiclePlate.fromName(name))

    /** Первая строка в виджете: гос. номер, иначе имя. */
    fun widgetListTitle(): String = withPlateResolved().shortLabel

    /** Вторая строка: модель/имя без номера; null если совпадает с [widgetListTitle]. */
    fun widgetListSubtitle(): String? {
        val v = withPlateResolved()
        val model = v.nameWithoutPlate
        return model.takeIf { it.isNotBlank() && !it.equals(v.shortLabel, ignoreCase = true) }
    }

    /** Однострочно: «номер · модель» или просто номер/имя. */
    fun widgetListName(): String = listOfNotNull(widgetListTitle(), widgetListSubtitle()).joinToString(" · ")

    /** Имя без гос. номера — для подписи под крупным номером на карточке. */
    val nameWithoutPlate: String
        get() {
            val p = plate?.takeIf { it.isNotBlank() } ?: return name
            return name
                .replace(Regex("""(?i)\(\s*гн\s*[:.\-]?\s*${Regex.escape(p)}\s*\)"""), "")
                .replace(Regex("""(?i)(?:^|[\s])гн\s*[:.\-]?\s*${Regex.escape(p)}(?=$|[\s,;])"""), " ")
                .replace(p, "", ignoreCase = true)
                .replace(Regex("""\(\s*\)"""), "")
                .replace(Regex("\\s+"), " ")
                .trim()
                .trim('(', ')', '-', '—')
                .ifBlank { name }
        }
}

/** Разделы табличных данных / графиков. */
@Serializable
enum class MetricCategory(val title: String, val keywords: List<String>) {
    FUEL("Топливо", listOf("топлив", "fuel", "бак", "дут", "lls", "расход", "заправ", "слив")),
    POWER("Аккумулятор", listOf("аккум", "питан", "напряж", "voltage", "power", "батар", "бортов", "vbat")),
    ENGINE("Двигатель", listOf("двигат", "engine", "оборот", "rpm", "охлажд", "coolant", "масл", "oil", "моточас")),
    MOTION("Движение", listOf("скорост", "speed", "пробег", "odometer", "mileage", "одометр"));

    companion object {
        fun classify(vararg texts: String?): MetricCategory? {
            val haystack = texts.filterNotNull().joinToString(" ").lowercase()
            return entries.firstOrNull { c -> c.keywords.any { it in haystack } }
        }
    }
}

@Serializable
data class ParameterInfo(
    val name: String,
    val caption: String,
    val unit: String?,
    val category: MetricCategory,
)

@Serializable
data class ParameterColumn(
    val parameter: ParameterInfo,
    /** Значения, выровненные по [CategoryTable.timestamps]; null — нет данных. */
    val values: List<Double?>,
)

@Serializable
data class CategoryTable(
    val category: MetricCategory,
    val timestamps: List<@Serializable(LocalDateTimeSerializer::class) LocalDateTime>,
    val columns: List<ParameterColumn>,
)

@Serializable
data class VehicleTelemetry(
    val vehicle: Vehicle,
    @Serializable(LocalDateTimeSerializer::class) val from: LocalDateTime,
    @Serializable(LocalDateTimeSerializer::class) val to: LocalDateTime,
    val tables: Map<MetricCategory, CategoryTable>,
)

data class Schema(val id: String, val name: String)

@Serializable
data class DailyVehicleStats(
    val vehicle: Vehicle,
    val day: String,
    val fuel: Double = 0.0,
    val idle: Double = 0.0,
    val mileage: Double = 0.0,
    val refuels: Int = 0,
    val lastSeen: String? = null,
)

@Serializable
data class WidgetStatsResponse(
    @SerialName("from") val fromDay: String,
    val to: String,
    val items: List<DailyVehicleStats> = emptyList(),
)

// ---------- Карта машины (3.14) ----------
//
// Последняя точка (lat/lng) приходит со стенда через GetOnlineInfo (`VehicleOnlineInfo`).
// Трек и геозоны за день в Service API по-прежнему не берём — карта остаётся схемой (макет, стр. 20),
// условные координаты 0..1 ниже — не географические.

/** Точка трека на схематичной карте: условные координаты 0..1 (не географические). */
data class RoutePoint(val x: Float, val y: Float, val at: LocalDateTime)

/** Прямоугольная геозона (база/объект) на той же условной сетке 0..1. */
data class GeoZone(val x: Float, val y: Float, val width: Float, val height: Float, val label: String)

enum class TripEventKind { DEPARTURE, DRIVE, STOP, ANOMALY }

/** Строка списка поездок под картой: «07:10–09:40 · В пути · 95 км» и т. п. */
data class TripEvent(
    val from: LocalDateTime,
    val to: LocalDateTime? = null,
    val kind: TripEventKind,
    val text: String,
    val detail: String? = null,
)

/**
 * Маршрут и геозона машины за один день для схематичной карты (3.14).
 * Возвращается только источником, который реально знает местоположение (сегодня — только демо-данные,
 * см. [ru.petrovich.telemetry.data.DemoTelemetryRepository]). Для реального АвтоГРАФ этого источника
 * нет — [ru.petrovich.telemetry.data.TelemetryRepository.route] честно возвращает null.
 */
data class VehicleRoute(
    val day: LocalDate,
    val base: GeoZone?,
    val points: List<RoutePoint>,
    val events: List<TripEvent>,
    val movedToday: Boolean,
)

/**
 * Ответ `GET /v1/fleet/activity` — активность всего парка одним запросом
 * (вместо N×`/v1/telemetry` для плиток «Главная»/«Парк»).
 */
@Serializable
data class FleetActivityResponse(
    val lookbackHours: Int,
    @Serializable(LocalDateTimeSerializer::class) val updatedAt: LocalDateTime,
    val vehicles: List<FleetVehicleActivity> = emptyList(),
)

@Serializable
data class FleetVehicleActivity(
    val id: String,
    /** ON_LINE | STOPPED | OFFLINE — как [ru.petrovich.telemetry.anomaly.VehicleActivity]. */
    val activity: String,
    @Serializable(LocalDateTimeSerializer::class) val lastContact: LocalDateTime? = null,
)

/**
 * Ответ `GET /v1/fleet/online` — последнее местоположение из AutoGRAPH GetOnlineInfo.
 */
@Serializable
data class FleetOnlineResponse(
    @Serializable(LocalDateTimeSerializer::class) val updatedAt: LocalDateTime,
    val vehicles: List<VehicleOnlineInfo> = emptyList(),
)

@Serializable
data class VehicleOnlineInfo(
    val id: String,
    val name: String? = null,
    val position: GeoPoint? = null,
    @Serializable(LocalDateTimeSerializer::class) val at: LocalDateTime? = null,
    /** PARK | MOVE | FLIGHT */
    val state: String? = null,
    val speedKmh: Double? = null,
    val course: Double? = null,
    val address: String? = null,
)

@Serializable
data class GeoPoint(
    val lat: Double,
    val lng: Double,
)

/** Местное время без пояса: `2026-09-16T10:00:00` (секунды всегда, как у стенда); при разборе — любой ISO-вид. */
object LocalDateTimeSerializer : KSerializer<LocalDateTime> {
    private val format: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss")

    override val descriptor = PrimitiveSerialDescriptor("LocalDateTime", PrimitiveKind.STRING)

    override fun serialize(encoder: Encoder, value: LocalDateTime) = encoder.encodeString(value.format(format))

    override fun deserialize(decoder: Decoder): LocalDateTime = LocalDateTime.parse(decoder.decodeString())
}
