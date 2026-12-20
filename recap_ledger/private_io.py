"""Local storage primitives. The caller holds the state lock while publishing."""
import errno
import fcntl
import os
import re
import secrets
import stat
import time
from contextlib import contextmanager
from pathlib import Path
from typing import Iterator

VERSION = "2.0.0"
CLOEXEC = getattr(os, "O_CLOEXEC", 0)
DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | CLOEXEC
BIDI_CONTROL = re.compile(r"[\u202a-\u202e\u2066-\u2069]")
__all__ = [
    "BIDI_CONTROL", "CLOEXEC", "DIR_FLAGS", "Problem", "VERSION", "cleanup_leftovers",
    "cleanup_staging", "directory", "locked", "private_dir", "private_file", "private_mode",
    "publish", "regular", "staged", "sync_fd",
]


class Problem(Exception):
    """Only constant, non-sensitive diagnostics."""


def sync_fd(fd: int) -> None:
    """Flush file or directory metadata durably, using F_FULLFSYNC on macOS when available."""
    if hasattr(fcntl, "F_FULLFSYNC"):
        try:
            fcntl.fcntl(fd, fcntl.F_FULLFSYNC)
            return
        except OSError as exc:
            if exc.errno not in (errno.ENOTSUP, errno.EINVAL, errno.ENOTTY):
                raise
    os.fsync(fd)


@contextmanager
def directory(path: Path, *, create: bool = False) -> Iterator[int]:
    """Walk from / without following links, even if a component is exchanged."""
    if not path.is_absolute() or ".." in path.parts:
        raise Problem("Use a physical directory without parent traversal")
    fd = os.open("/", DIR_FLAGS)
    try:
        for name in path.parts[1:]:
            try:
                child = os.open(name, DIR_FLAGS, dir_fd=fd)
            except FileNotFoundError:
                if not create:
                    raise
                try:
                    os.mkdir(name, 0o700, dir_fd=fd)
                except FileExistsError:
                    pass
                child = os.open(name, DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)


def private_dir(path: Path, *, create: bool = True) -> None:
    with directory(path, create=create) as fd:
        info = os.fstat(fd)
        if info.st_uid != os.geteuid() or stat.S_IMODE(info.st_mode) != 0o700:
            raise Problem("State and export directories must be owned by you and mode 0700")


def regular(info: os.stat_result) -> None:
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise Problem("Expected a regular file without links")


def private_mode(info: os.stat_result) -> os.stat_result:
    regular(info)
    if info.st_uid != os.geteuid() or (stat.S_IMODE(info.st_mode) & ~0o600):
        raise Problem("Expected a private file owned by you")
    return info


def private_file(path: Path) -> os.stat_result | None:
    if not path.name or path == Path(path.anchor):
        raise Problem("Expected a regular file without links")
    try:
        with directory(path.parent) as fd:
            return private_mode(os.stat(path.name, dir_fd=fd, follow_symlinks=False))
    except FileNotFoundError:
        return None


def _open_lock(dir_fd: int, shared: bool) -> int:
    flags = os.O_NOFOLLOW | CLOEXEC
    try:
        existing = private_mode(os.stat("lock", dir_fd=dir_fd, follow_symlinks=False))
    except FileNotFoundError:
        existing = None
    try:
        fd = os.open("lock", os.O_CREAT | os.O_RDWR | flags, 0o600, dir_fd=dir_fd)
    except OSError as exc:
        if not shared or existing is None or exc.errno not in (errno.EACCES, errno.EROFS):
            raise
        fd = os.open("lock", os.O_RDONLY | flags, dir_fd=dir_fd)
    os.set_inheritable(fd, False)
    return fd


def _acquire_flock(fd: int, shared: bool, wait: float) -> None:
    mode = (fcntl.LOCK_SH if shared else fcntl.LOCK_EX) | fcntl.LOCK_NB
    deadline = time.monotonic() + max(0.0, float(wait))
    while True:
        try:
            fcntl.flock(fd, mode)
            return
        except BlockingIOError:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise
            time.sleep(min(0.05, remaining))


@contextmanager
def locked(state: Path, *, shared: bool = False, wait: float = 0.0) -> Iterator[None]:
    with directory(state) as dir_fd:
        fd = _open_lock(dir_fd, shared)
        try:
            info = private_mode(os.fstat(fd))
            _acquire_flock(fd, shared, wait)
            try:
                same = os.path.samestat(info, os.stat("lock", dir_fd=dir_fd, follow_symlinks=False))
            except FileNotFoundError as exc:
                raise Problem("State lock disappeared before acquisition") from exc
            if not same:
                raise Problem("State lock changed before acquisition")
        except BaseException:
            os.close(fd)
            raise
    try:
        yield
    finally:
        os.close(fd)


def _clear_snapshot_dir(parent_fd: int, name: str) -> bool:
    try:
        sub = os.open(name, DIR_FLAGS, dir_fd=parent_fd)
    except OSError:
        return False
    try:
        entries = os.listdir(sub)
        allowed = {"AgentSessionStore.sqlite" + suffix for suffix in ("", "-wal", "-shm", "-journal")}
        if set(entries) - allowed:
            return False
        for entry in entries:
            try:
                if stat.S_ISREG(os.stat(entry, dir_fd=sub, follow_symlinks=False).st_mode):
                    os.unlink(entry, dir_fd=sub)
            except OSError:
                pass
    finally:
        os.close(sub)
    try:
        os.rmdir(name, dir_fd=parent_fd)
        return True
    except OSError:
        return False


def cleanup_staging(folder: Path) -> int:
    """Remove orphaned .recaps-* regular staging files inside a locked private folder."""
    removed = 0
    with directory(folder) as fd:
        for name in os.listdir(fd):
            if not re.fullmatch(r"\.recaps-[0-9a-f]{16}", name):
                continue
            try:
                info = os.stat(name, dir_fd=fd, follow_symlinks=False)
                if stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
                    os.unlink(name, dir_fd=fd)
                    removed += 1
            except OSError:
                pass
    return removed


def cleanup_leftovers(folder: Path) -> int:
    """Remove orphaned staging files and snapshot dirs inside a locked private folder."""
    removed = cleanup_staging(folder)
    with directory(folder) as fd:
        for name in os.listdir(fd):
            if not re.fullmatch(r"\.snapshot-[a-z0-9_]{8}", name):
                continue
            try:
                info = os.stat(name, dir_fd=fd, follow_symlinks=False)
                if stat.S_ISDIR(info.st_mode):
                    removed += _clear_snapshot_dir(fd, name)
            except OSError:
                pass
    return removed


class _StagedFile:
    def __init__(self, stream, full_name: str, basename: str, dir_fd: int) -> None:
        self._stream = stream
        self.name = full_name
        self._basename = basename
        self._dir_fd = dir_fd

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self._stream.close()

    def __getattr__(self, item: str):
        return getattr(self._stream, item)


@contextmanager
def staged(path: Path):
    """Write beside the final file through one pinned directory descriptor."""
    with directory(path.parent) as dir_fd:
        flags = os.O_CREAT | os.O_EXCL | os.O_RDWR | os.O_NOFOLLOW | CLOEXEC
        for _ in range(32):
            basename = ".recaps-" + secrets.token_hex(8)
            try:
                file_fd = os.open(basename, flags, 0o600, dir_fd=dir_fd)
                break
            except FileExistsError:
                continue
        else:
            raise Problem("Could not allocate staging file")
        os.set_inheritable(file_fd, False)
        out = _StagedFile(os.fdopen(file_fd, "w+b"), str(path.parent / basename), basename, dir_fd)
        try:
            with out:
                yield out
        finally:
            try:
                os.unlink(basename, dir_fd=dir_fd)
            except FileNotFoundError:
                pass


def publish(out, path: Path, *, replace: bool = True) -> None:
    out.flush()
    sync_fd(out.fileno())
    out.close()
    with directory(path.parent) as live_fd:
        pinned_fd = getattr(out, "_dir_fd", None)
        if pinned_fd is not None and not os.path.samestat(os.fstat(pinned_fd), os.fstat(live_fd)):
            raise Problem("Destination directory changed before publication")
        basename = getattr(out, "_basename", Path(out.name).name)
        if replace:
            os.replace(basename, path.name, src_dir_fd=live_fd, dst_dir_fd=live_fd)
        else:
            # Atomically claim a new backup name, even with concurrent writers.
            try:
                os.link(basename, path.name, src_dir_fd=live_fd, dst_dir_fd=live_fd,
                        follow_symlinks=False)
            except FileExistsError as exc:
                raise Problem("Backup destination already exists. Choose a new file") from exc
            os.unlink(basename, dir_fd=live_fd)
        sync_fd(live_fd)
