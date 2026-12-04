"""Read boundary.

Every file read in this package goes through this module. ``Path.open`` is
called here and nowhere else.
"""

from __future__ import annotations

import errno
from enum import Enum
from pathlib import Path

MAX_TEXT_BYTES: int = 65_536


class ReadCause(Enum):
    """Why a read failed."""

    MISSING = "missing"
    DIRECTORY = "directory"
    PERMISSION_DENIED = "permission denied"
    INVALID_UTF8 = "invalid utf-8"
    TOO_LARGE = "too large"
    SYMLINK_LOOP = "symlink loop"
    OTHER = "other"


class ReadError(Exception):
    """A file could not be read.

    ``path`` is the path the caller passed. ``cause`` is the classified
    failure. ``detail`` is the operating-system text or the limit that was hit.
    """

    path: Path
    cause: ReadCause
    detail: str

    def __init__(self, path: Path, cause: ReadCause, detail: str) -> None:
        """Store the path, the cause, and the detail."""
        self.path = path
        self.cause = cause
        self.detail = detail
        message = f"cannot read {path}: {detail}"
        super().__init__(message)


def read_bytes(path: Path, *, limit: int = MAX_TEXT_BYTES) -> bytes:
    """Read at most ``limit`` bytes from ``path``.

    Args:
        path: File to read.
        limit: Maximum number of bytes to accept.

    Returns:
        The bytes that were read.

    Raises:
        ReadError: The path cannot be read within ``limit``.
        ValueError: ``limit`` is negative.

    """
    if limit < 0:
        message = "limit must be zero or positive"
        raise ValueError(message)
    try:
        with path.open("rb") as handle:  # this module is the read boundary
            data = handle.read(limit + 1)
    except FileNotFoundError as error:
        raise ReadError(path, ReadCause.MISSING, "no such file") from error
    except IsADirectoryError as error:
        raise ReadError(path, ReadCause.DIRECTORY, "is a directory") from error
    except PermissionError as error:
        raise ReadError(
            path,
            ReadCause.PERMISSION_DENIED,
            "permission denied",
        ) from error
    except OSError as error:
        if error.errno == errno.ELOOP:
            detail = "is a symbolic-link loop"
            raise ReadError(path, ReadCause.SYMLINK_LOOP, detail) from error
        detail = _other_detail(error)
        raise ReadError(path, ReadCause.OTHER, detail) from error
    if len(data) > limit:
        detail = f"is larger than {limit} bytes"
        raise ReadError(path, ReadCause.TOO_LARGE, detail)
    return data


def read_text(path: Path, *, limit: int = MAX_TEXT_BYTES) -> str:
    """Read ``path`` as UTF-8, up to ``limit`` bytes.

    Args:
        path: File to read.
        limit: Maximum number of bytes to accept.

    Returns:
        The decoded text.

    Raises:
        ReadError: The path cannot be read as UTF-8 within ``limit``.
        ValueError: ``limit`` is negative.

    """
    data = read_bytes(path, limit=limit)
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError as error:
        detail = f"is not valid UTF-8, valid up to byte {error.start}"
        raise ReadError(path, ReadCause.INVALID_UTF8, detail) from error


def _other_detail(error: OSError) -> str:
    return f"{type(error).__name__}: {error.strerror}"
