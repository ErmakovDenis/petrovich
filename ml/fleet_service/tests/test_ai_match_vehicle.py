"""Сопоставление машин ленты API 1 курса с парком схемы — имя и госномер."""

from fleet_service.petrovich_ai.mapping import match_vehicle
from fleet_service.schemas.contract import Vehicle


def _park() -> list[Vehicle]:
    return [
        Vehicle(id="veh-1", name="FAW №1", plate=None),
        Vehicle(id="veh-2", name="Урал NEXT", plate="А001АА66"),
        Vehicle(id="veh-3", name="Scania R450 К417АУ96", plate="К417АУ96"),
        Vehicle(id="veh-4", name="КАМАЗ (гн 8901)", plate=None),
    ]


def test_match_by_exact_name():
    assert match_vehicle("FAW №1", _park()).id == "veh-1"


def test_match_by_plate_field():
    assert match_vehicle("чужое имя", _park(), plate="А001АА66").id == "veh-2"
    assert match_vehicle("чужое имя", _park(), plate="а001аа66").id == "veh-2"


def test_match_by_plate_inside_feed_name():
    assert match_vehicle("Урал NEXT А001АА66", _park()).id == "veh-2"
    assert match_vehicle("К417АУ96", _park()).id == "veh-3"


def test_match_by_plate_extracted_from_park_name():
    assert match_vehicle("ТС 8901", _park(), plate="8901").id == "veh-4"


def test_ambiguous_plate_returns_none():
    park = _park() + [Vehicle(id="veh-5", name="Двойник", plate="А001АА66")]
    assert match_vehicle("А001АА66", park) is None


def test_unknown_skipped():
    assert match_vehicle("МАЗ неведомый", _park()) is None
    assert match_vehicle("", _park()) is None
