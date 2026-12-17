"""Строгий разбор прав на схемы: null, bool и объекты нельзя превращать в строковые полномочия."""


def parse_schema_ids(schemas: list) -> set[str]:
    return {item["id"] for item in parse_schemas(schemas)}


def parse_schemas(schemas: list) -> list[dict[str, str]]:
    """Список {id, name} из ответа EnumSchemas; имя — Name или сам id."""
    result: list[dict[str, str]] = []
    seen: set[str] = set()
    for schema in schemas:
        if not isinstance(schema, dict):
            continue
        value = schema.get("ID")
        if isinstance(value, bool) or not isinstance(value, (str, int)):
            continue
        value = str(value)
        if not value or value != value.strip() or any(ord(c) < 32 or ord(c) == 127 for c in value):
            continue
        if value in seen:
            continue
        seen.add(value)
        name = schema.get("Name")
        if not isinstance(name, str) or not name.strip():
            name = value
        result.append({"id": value, "name": name.strip()})
    return result
