"""Music Studio page and label policy shared by the worker and editor."""
from pathlib import Path
import tomllib


def policy(path):
    with path.open("rb") as stream:
        values = tomllib.load(stream)
    keys = {"rows_per_page", "notes_per_page", "name_characters"}
    if values.keys() != keys or any(type(n) is not int or n < 1 for n in values.values()):
        raise ValueError("Studio projection requires a positive integer for " + ", ".join(sorted(keys)))
    return values


PROJECTION = policy(Path(__file__).with_name("projection.toml"))
PAGE_SIZE = PROJECTION["rows_per_page"]


def page_window(items, offset, total):
    following = offset + len(items)
    return {"total": total, "offset": offset, "next_offset": following if following < total else None,
            "items": items}


def project_pages(value, project):
    """Only the editor's four-field page shape carries a movable cursor."""
    if not isinstance(value, dict):
        return value
    if value.keys() == {"items", "offset", "next_offset", "total"}:
        return project(value)
    return {key: project_pages(child, project) for key, child in value.items()}
