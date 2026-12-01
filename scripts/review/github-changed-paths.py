"""Changed repository paths reported by GitHub."""

from typing import cast


def from_rest(row: object) -> tuple[str, ...] | None:
    """Names reported by a REST comparison or pull request file listing."""
    if not isinstance(row, dict):
        return None
    fields = cast(dict[object, object], row)
    name = fields.get('filename')
    if not isinstance(name, str) or not name:
        return None
    match fields.get('status'):
        case 'renamed':
            previous = fields.get('previous_filename')
            return (name, previous) if isinstance(previous, str) and previous else None
        case 'added' | 'removed' | 'modified' | 'copied' | 'changed' | 'unchanged':
            return (name,)
        case _:
            return None


def is_workflow(path: object) -> bool:
    return isinstance(path, str) and path.startswith('.github/workflows/')
