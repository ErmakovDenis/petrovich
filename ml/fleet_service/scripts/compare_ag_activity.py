"""Live compare AutoGRAPH trip/online vs stand /v1/fleet/activity."""

from __future__ import annotations

import asyncio
from collections import Counter
from datetime import UTC, datetime, timedelta

import httpx

from fleet_service.autograph.client import AutoGraphClient
from fleet_service.breaker import CircuitBreaker
from fleet_service.config import Settings
from fleet_service.limits import UpstreamLimiter
from fleet_service.telemetry.activity import VehicleActivity, classify_activity, last_contact_at
from fleet_service.telemetry.online import parse_online_payload
from fleet_service.telemetry.service import TelemetryService

SCHEMA = "43455895-93c6-4e03-b911-a3cfba71eb86"
OFFSET = 300
BASE = "https://web.tk-ekat.ru/ServiceJSON/"
STAND = "https://petrovichai.ru/v1/fleet/activity"
USER = "testsber"
PASSWORD = "testsber"


async def main() -> None:
    settings = Settings(
        _env_file=None,
        autograph_base_url=BASE,
        openrouter_api_key="x",
        predictive_url="",
    )
    async with httpx.AsyncClient(timeout=120.0) as http:
        client = AutoGraphClient(
            settings,
            http,
            UpstreamLimiter("autograph", 8),
            CircuitBreaker("autograph", failures=20, window_seconds=60, open_seconds=30),
        )
        session = await client.login(USER, PASSWORD, OFFSET)
        vehicles = await client.enum_devices(session, SCHEMA)
        print(f"AG EnumDevices: {len(vehicles)} machines")

        raw_online = await client.get_online_info(session, SCHEMA, [v.id for v in vehicles])
        now_local = datetime.now(UTC).replace(tzinfo=None) + timedelta(minutes=OFFSET)
        online_infos = {
            o.id: o for o in parse_online_payload(raw_online, [v.id for v in vehicles], OFFSET)
        }
        ag_online_offline = 0
        for v in vehicles:
            info = online_infos.get(v.id)
            last = None
            if info:
                last = info.last_data_at or info.last_coords_at or info.at
            if last is None or now_local - last > timedelta(minutes=45):
                ag_online_offline += 1
        print(f"GetOnlineInfo (нет/_LastData старше 45 мин): {ag_online_offline}/{len(vehicles)}")

        tel = TelemetryService(settings, client)
        from_ = now_local - timedelta(hours=2)
        sem = asyncio.Semaphore(4)

        async def one(v):
            async with sem:
                try:
                    built = await tel.telemetry(session, SCHEMA, v.id, from_, now_local, OFFSET)
                    act = classify_activity(built.telemetry, now_local)
                    contact = last_contact_at(built.telemetry)
                    return v, act, contact, None
                except Exception as e:  # noqa: BLE001
                    return v, VehicleActivity.OFFLINE, None, str(e)

        rows = await asyncio.gather(*(one(v) for v in vehicles))
        c = Counter(act for _, act, _, _ in rows)
        print(
            "GetTripTables classifyActivity: "
            f"ON_LINE={c[VehicleActivity.ON_LINE]} "
            f"STOPPED={c[VehicleActivity.STOPPED]} "
            f"OFFLINE={c[VehicleActivity.OFFLINE]}"
        )

        stand = await http.get(
            STAND,
            params={"utcOffsetMinutes": OFFSET, "lookbackHours": 2},
            headers={
                "Authorization": f"Bearer {session}",
                "X-Schema-Id": SCHEMA,
                "X-User-Name": USER,
            },
        )
        stand.raise_for_status()
        body = stand.json()
        sc = Counter(v["activity"] for v in body["vehicles"])
        print(
            "stand /v1/fleet/activity: "
            f"ON_LINE={sc.get('ON_LINE', 0)} "
            f"STOPPED={sc.get('STOPPED', 0)} "
            f"OFFLINE={sc.get('OFFLINE', 0)}"
        )

        stand_by = {v["id"]: v["activity"] for v in body["vehicles"]}
        diffs = []
        for v, act, contact, err in rows:
            sa = stand_by.get(v.id)
            if sa != act.value:
                diffs.append((v.name, act.value, sa, str(contact), err))
        print(f"mismatches trip vs stand: {len(diffs)}")
        for row in diffs[:15]:
            print(" ", row)

        trip_off = {v.id for v, act, _, _ in rows if act == VehicleActivity.OFFLINE}
        online_off = set()
        for v in vehicles:
            info = online_infos.get(v.id)
            last = (info.last_data_at or info.last_coords_at or info.at) if info else None
            if last is None or now_local - last > timedelta(minutes=45):
                online_off.add(v.id)
        print(
            f"only trip OFFLINE: {len(trip_off - online_off)}; "
            f"only OnlineInfo stale: {len(online_off - trip_off)}; "
            f"both: {len(trip_off & online_off)}"
        )
        print("--- per vehicle ---")
        for v, act, contact, _ in sorted(rows, key=lambda r: (r[1].value, r[0].name)):
            info = online_infos.get(v.id)
            last = (info.last_data_at or info.last_coords_at or info.at) if info else None
            age = None if last is None else int((now_local - last).total_seconds() // 60)
            trip_age = (
                None
                if contact is None
                else int((now_local - contact).total_seconds() // 60)
            )
            print(
                f"{act.value:8} {v.name[:34]:34} "
                f"trip_age_min={trip_age} online_age_min={age} "
                f"oi_state={getattr(info, 'state', None)}"
            )


if __name__ == "__main__":
    asyncio.run(main())
