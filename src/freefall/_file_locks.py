"""Optional native file locking modules, shared by the task and notes locks."""

from importlib import import_module
from types import ModuleType


def _available(name: str) -> ModuleType | None:
    try:
        return import_module(name)
    except ImportError:
        return None


fcntl = _available("fcntl")
msvcrt = _available("msvcrt")
