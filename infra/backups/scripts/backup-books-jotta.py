#!/usr/bin/env python3
#  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  %
#  %ccm_git_repo: TermiteTowers %
#  %ccm_git_branch: dev1 %
#  %ccm_git_object_id: infra/backups/scripts/backup-books-jotta.py:227 %
#  %ccm_git_author: Matthew Pegg %
#  %ccm_git_author_email: mpegg@hotmail.com %
#  %ccm_git_blob_sha: b41708c662dfceb432cf3547d5065f5500fc242e %
#  %ccm_git_commit_id: 6e5f79d4d0cd8b3995bb18282548dd8d80a4ac26 %
#  %ccm_git_commit_count: 227 %
#  %ccm_git_commit_date: 2026-11-23 20:31:37 -0500 %
#  %ccm_git_commit_author: Matthew Pegg %
#  %ccm_git_commit_email: mpegg@hotmail.com %
#  %ccm_git_commit_message: feat(backups): plan books backup and add Jottacloud prototype %
#  %ccm_git_modify_date: 2026-11-23 20:31:41 %
#  %ccm_git_file_last_modified: 2026-11-23 20:31:41 %
#  %ccm_git_file_name: backup-books-jotta.py %
#  %ccm_git_path: infra/backups/scripts/backup-books-jotta.py %
#  %ccm_git_language_mode: python %
#  %ccm_git_file_type: text/x-script.python %
#  %ccm_git_file_encoding: us-ascii %
#  %ccm_git_file_eol: CRLF %
#  %ccm_git_exec: yes %
#  %ccm_git_size: 43593 %
#  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  %  
"""Back up the books library to Jottacloud as encrypted, churn-resistant chunks.

Design
------
* Chunk by book folder, not by whole library. Converting one EPUB to an
  audiobook rewrites only that book's chunk.
* Small ebook-only authors are bundled into one AUTHOR chunk so the remote does
  not fill with hundreds of tiny objects. The bundle is re-uploaded only when
  that author changes.
* Fingerprints are content-based for files up to 8 MiB (ebooks, metadata,
  covers) and size+mtime based for large audio. Touching an EPUB does not
  re-upload it; changing its bytes does.
* Every chunk streams tar -> zstd -> age. No plaintext archive is written.
* The age recipient is the public half of the repo's `general` tier. The
  private half stays in the master-wrapped keyring on the monolith.
* Jottacloud receives immutable, fingerprint-named objects via
  `jotta-cli archive`. State is local SQLite; the encrypted manifest is uploaded
  beside the chunks for disaster recovery.

Usage
-----
    backup-books-jotta.py inventory
    backup-books-jotta.py run --dry-run
    backup-books-jotta.py run
    backup-books-jotta.py list

Exit codes: 0 ok | 2 environment/config | 3 arguments | 4 pipeline/upload
            5 verification
"""

from __future__ import annotations

import argparse
import fnmatch
import glob
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import time
import tomllib
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Iterable, Sequence

APP = "backup-books-jotta"
VERSION = 1
REPO_DIR = Path(__file__).resolve().parents[3]
DEFAULT_CONFIG = REPO_DIR / "infra" / "backups" / "books-backup.toml"
AGE_MAGIC = b"age-encryption.org/v1"
AGE_RE = re.compile(r"^age1[0-9a-z]{50,}$")

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


def utc_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class Fail(Exception):
    def __init__(self, msg: str, code: int = 4) -> None:
        super().__init__(msg)
        self.code = code


class Log:
    def __init__(self, log_dir: Path | None) -> None:
        self.detail: Path | None = None
        self.summary: Path | None = None
        if log_dir is not None:
            log_dir.mkdir(parents=True, exist_ok=True)
            stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
            self.detail = log_dir / f"{APP}-{stamp}.log"
            self.summary = log_dir / f"{APP}.history.log"

    def _write(self, path: Path | None, line: str) -> None:
        if path is None:
            return
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(line + "\n")

    def __call__(self, level: str, msg: str) -> None:
        line = f"[{datetime.now():%Y-%m-%d %H:%M:%S}] [{level:<5}] {msg}"
        print(line, flush=True)
        self._write(self.detail, line)

    def summary_line(self, msg: str) -> None:
        self._write(self.summary, f"[{datetime.now():%Y-%m-%d %H:%M:%S}] {msg}")


# ---------------------------------------------------------------------------
# config / tools
# ---------------------------------------------------------------------------
def load_config(path: Path) -> dict:
    if not path.is_file():
        raise Fail(f"config not found: {path}", 2)
    try:
        with open(path, "rb") as fh:
            cfg = tomllib.load(fh)
    except (OSError, tomllib.TOMLDecodeError) as exc:
        raise Fail(f"cannot read config {path}: {exc}", 2)
    for section in ("paths", "age", "jotta", "chunking"):
        if section not in cfg:
            raise Fail(f"config missing [{section}]: {path}", 2)
    return cfg


def resolve_library(cfg: dict) -> Path:
    first = Path(cfg["paths"]["library"]).expanduser()
    if first.is_dir():
        return first
    fallback = cfg["paths"].get("library_fallback")
    if fallback and Path(fallback).expanduser().is_dir():
        return Path(fallback).expanduser()
    raise Fail(f"library not found: {first}"
               + (f" (fallback {fallback} also missing)" if fallback else ""), 2)


def _resolve_exe(explicit: str, names: Sequence[str], patterns: Sequence[str]) -> Path | None:
    if explicit and explicit != "auto":
        p = Path(explicit).expanduser()
        return p if p.is_file() else None
    for name in names:
        found = shutil.which(name)
        if found:
            return Path(found)
    for pattern in patterns:
        expanded = os.path.expandvars(pattern)
        matches = sorted(glob.glob(expanded, recursive=True))
        for match in matches:
            p = Path(match)
            if p.is_file():
                return p
    return None


@dataclass(frozen=True)
class Tools:
    age: Path
    zstd: Path | None
    jotta: Path
    recipient: Path
    registry: Path | None


def resolve_tools(cfg: dict, require_jotta: bool = True) -> Tools:
    local = os.environ.get("LOCALAPPDATA", "")
    age = _resolve_exe(
        cfg["age"].get("age_exe", "auto"),
        ("age", "age.exe"),
        (
            os.path.join(local, r"Microsoft\WinGet\Packages\FiloSottile.age_*\age\age.exe"),
            r"C:\Program Files\age\age.exe",
        ),
    )
    zstd = _resolve_exe(
        cfg["age"].get("zstd_exe", "auto"),
        ("zstd", "zstd.exe"),
        (
            os.path.join(local, r"Microsoft\WinGet\Packages\Meta.Zstandard_*\zstd-*\zstd.exe"),
            r"C:\Program Files\zstd\zstd.exe",
        ),
    )
    jotta = Path(cfg["jotta"]["cli"]).expanduser()
    recipient = REPO_DIR / cfg["age"]["recipient_file"]
    registry = REPO_DIR / cfg["age"].get("registry", "infra/backups/age/registry.json")
    if age is None:
        raise Fail("age not found; install it or set [age].age_exe", 2)
    if require_jotta and not jotta.is_file():
        raise Fail(f"jotta-cli not found: {jotta}", 2)
    if not recipient.is_file():
        raise Fail(f"age recipient file missing: {recipient}", 2)
    return Tools(age=age, zstd=zstd, jotta=jotta, recipient=recipient,
                 registry=registry if registry.is_file() else None)


def recipient_key(path: Path) -> str:
    for line in path.read_text(encoding="utf-8").splitlines():
        text = line.strip()
        if not text or text.startswith("#"):
            continue
        if AGE_RE.match(text):
            return text
        raise Fail(f"unexpected recipient line in {path}: {text[:20]}...", 2)
    raise Fail(f"no age recipient found in {path}", 2)


def generation_of(tier: str, recipient: Path, registry: Path | None) -> str:
    if registry is not None:
        try:
            data = json.loads(registry.read_text(encoding="utf-8"))
            current = data.get("tiers", {}).get(tier, {}).get("current")
            if current:
                return str(current)
        except (OSError, json.JSONDecodeError):
            pass
    for line in recipient.read_text(encoding="utf-8").splitlines():
        if not line.lstrip().startswith("#") or "generation:" not in line:
            continue
        fields = {}
        for part in line.split("|"):
            key, _, value = part.partition(":")
            fields[key.strip("# ").strip()] = value.strip()
        gen = fields.get("generation", "")
        header_tier = fields.get("tier", "")
        if gen and header_tier and header_tier != tier:
            raise Fail(f"{recipient} belongs to tier {header_tier}, not {tier}", 2)
        if gen:
            return gen
    raise Fail(f"cannot determine generation for tier {tier}", 2)


# ---------------------------------------------------------------------------
# inventory
# ---------------------------------------------------------------------------
@dataclass(frozen=True)
class FileEntry:
    relpath: str
    abspath: Path
    size: int
    mtime_ns: int
    ext: str
    sha256: str | None = None

    @property
    def fingerprint_value(self) -> int | str:
        # Small files are content-addressed; large media uses mtime. A touched
        # EPUB therefore does not re-upload; a rewritten one does.
        return self.sha256 if self.sha256 else self.mtime_ns


@dataclass
class Chunk:
    key: str
    kind: str
    author: str | None = None
    book: str | None = None
    files: list[FileEntry] = field(default_factory=list)
    special: str | None = None

    @property
    def bytes(self) -> int:
        return sum(f.size for f in self.files)

    @property
    def audio_bytes(self) -> int:
        return sum(f.size for f in self.files if f.ext in AUDIO_EXTS)

    @property
    def ebook_bytes(self) -> int:
        return sum(f.size for f in self.files if f.ext in EBOOK_EXTS)


AUDIO_EXTS: set[str] = set()
EBOOK_EXTS: set[str] = set()


def _load_extensions(cfg: dict) -> None:
    global AUDIO_EXTS, EBOOK_EXTS
    AUDIO_EXTS = {e.lower() for e in cfg["inventory"]["audio_extensions"]}
    EBOOK_EXTS = {e.lower() for e in cfg["inventory"]["ebook_extensions"]}


def _skip_name(name: str, cfg: dict) -> bool:
    return name.lower() in {n.lower() for n in cfg["inventory"].get("skip_names", [])}


def _skip_dir(name: str, cfg: dict) -> bool:
    return name in set(cfg["inventory"].get("skip_dirs", []))


def _iter_library_files(root: Path, cfg: dict) -> Iterable[FileEntry]:
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = [d for d in dirnames if not _skip_dir(d, cfg)]
        for name in filenames:
            if _skip_name(name, cfg):
                continue
            path = Path(dirpath) / name
            try:
                if path.is_symlink() or not path.is_file():
                    continue
                st = path.stat()
            except OSError:
                continue
            rel = os.path.relpath(str(path), str(root)).replace(os.sep, "/")
            yield FileEntry(relpath=rel, abspath=path, size=st.st_size,
                            mtime_ns=st.st_mtime_ns, ext=path.suffix.lower())


def _classify(entry: FileEntry) -> tuple[str, str | None, str | None]:
    parts = entry.relpath.split("/")
    if len(parts) >= 3:
        return "book", parts[0], parts[1]
    if len(parts) == 2:
        return "loose", parts[0], None
    return "root", None, None


def scan_library(root: Path, cfg: dict) -> list[Chunk]:
    groups: dict[tuple[str, str | None, str | None], list[FileEntry]] = {}
    for entry in _iter_library_files(root, cfg):
        kind, author, book = _classify(entry)
        groups.setdefault((kind, author, book), []).append(entry)

    chunks: list[Chunk] = []
    for (kind, author, book), files in groups.items():
        if kind == "book":
            key = f"BOOK:{author}/{book}"
            chunks.append(Chunk(key=key, kind="book", author=author, book=book,
                                files=sorted(files, key=lambda f: f.relpath)))
        elif kind == "loose":
            key = f"LOOSE:{author}"
            chunks.append(Chunk(key=key, kind="loose", author=author,
                                files=sorted(files, key=lambda f: f.relpath)))
        else:
            chunks.append(Chunk(key="ROOT", kind="root",
                                files=sorted(files, key=lambda f: f.relpath)))

    # Bundle small ebook-only authors. Any audio keeps the author per-book.
    by_author: dict[str, list[Chunk]] = {}
    for chunk in chunks:
        if chunk.author and chunk.kind in ("book", "loose"):
            by_author.setdefault(chunk.author, []).append(chunk)

    max_bytes = int(cfg["chunking"]["small_author_bundle_max_bytes"])
    max_books = int(cfg["chunking"]["small_author_bundle_max_books"])
    bundled: set[str] = set()
    out: list[Chunk] = []
    for author, author_chunks in by_author.items():
        files = [f for c in author_chunks for f in c.files]
        total = sum(f.size for f in files)
        book_count = sum(1 for c in author_chunks if c.kind == "book")
        has_audio = any(f.ext in AUDIO_EXTS for f in files)
        if not has_audio and total <= max_bytes and book_count <= max_books:
            bundled.add(author)
            out.append(Chunk(key=f"AUTHOR:{author}", kind="author_bundle",
                             author=author, files=sorted(files, key=lambda f: f.relpath)))
    for chunk in chunks:
        if chunk.author in bundled:
            continue
        out.append(chunk)
    return sorted(out, key=lambda c: c.key)


def scan_abs(cfg: dict) -> list[Chunk]:
    chunks: list[Chunk] = []
    db = Path(cfg["paths"]["abs_config"]).expanduser() / "absdatabase.sqlite"
    if db.is_file():
        st = db.stat()
        chunks.append(Chunk(
            key="ABS:db", kind="abs_db", special="abs_db",
            files=[FileEntry(relpath="abs/absdatabase.sqlite", abspath=db,
                             size=st.st_size, mtime_ns=st.st_mtime_ns,
                             ext=".sqlite")],
        ))

    meta_root = Path(cfg["paths"]["abs_metadata"]).expanduser()
    files: list[FileEntry] = []
    if meta_root.is_dir():
        excludes = cfg["inventory"].get("exclude_abs", [])
        for base in (meta_root / "items", meta_root / "authors"):
            if not base.is_dir():
                continue
            for dirpath, dirnames, filenames in os.walk(base, followlinks=False):
                dirnames[:] = [d for d in dirnames
                               if not any(fnmatch.fnmatch(d, p) for p in excludes)]
                for name in filenames:
                    if any(fnmatch.fnmatch(name, p) for p in excludes):
                        continue
                    path = Path(dirpath) / name
                    try:
                        if path.is_symlink() or not path.is_file():
                            continue
                        st = path.stat()
                    except OSError:
                        continue
                    rel = os.path.relpath(str(path), str(meta_root)).replace(os.sep, "/")
                    files.append(FileEntry(relpath=f"abs/metadata/{rel}", abspath=path,
                                           size=st.st_size, mtime_ns=st.st_mtime_ns,
                                           ext=path.suffix.lower()))
    if files:
        chunks.append(Chunk(key="ABS:metadata", kind="abs_metadata", special="abs_metadata",
                            files=sorted(files, key=lambda f: f.relpath)))
    return chunks


def fingerprint_chunk(chunk: Chunk, cfg: dict, rehash: bool = False) -> str:
    threshold = int(cfg["chunking"]["content_hash_max_bytes"])
    digest = hashlib.sha256()
    entries = []
    for f in chunk.files:
        sha = f.sha256
        if sha is None and (rehash or f.size <= threshold):
            sha = sha256_of(f.abspath)
        entries.append({
            "p": f.relpath,
            "s": f.size,
            "v": sha if sha else f.mtime_ns,
        })
    digest.update(json.dumps(entries, sort_keys=True, separators=(",", ":")).encode())
    return digest.hexdigest()


def sha256_of(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for block in iter(lambda: fh.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def _with_hashes(chunk: Chunk, cfg: dict, rehash: bool) -> Chunk:
    threshold = int(cfg["chunking"]["content_hash_max_bytes"])
    files = []
    for f in chunk.files:
        sha = f.sha256
        if sha is None and (rehash or f.size <= threshold):
            sha = sha256_of(f.abspath)
        files.append(FileEntry(relpath=f.relpath, abspath=f.abspath, size=f.size,
                               mtime_ns=f.mtime_ns, ext=f.ext, sha256=sha))
    return Chunk(key=chunk.key, kind=chunk.kind, author=chunk.author,
                 book=chunk.book, files=files, special=chunk.special)


# ---------------------------------------------------------------------------
# state
# ---------------------------------------------------------------------------
SCHEMA = """
CREATE TABLE IF NOT EXISTS chunks (
    chunk_key         TEXT PRIMARY KEY,
    kind              TEXT NOT NULL,
    fingerprint       TEXT NOT NULL,
    archive_relpath   TEXT,
    archive_sha256    TEXT,
    plaintext_bytes   INTEGER,
    encrypted_bytes   INTEGER,
    file_count        INTEGER,
    tier              TEXT,
    generation        TEXT,
    created_utc       TEXT,
    uploaded_utc      TEXT,
    status            TEXT NOT NULL,
    error             TEXT
);
CREATE TABLE IF NOT EXISTS archive_history (
    id                INTEGER PRIMARY KEY AUTOINCREMENT,
    chunk_key         TEXT NOT NULL,
    archive_relpath   TEXT NOT NULL,
    archive_sha256    TEXT,
    tier              TEXT,
    generation        TEXT,
    uploaded_utc      TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS files (
    chunk_key         TEXT NOT NULL,
    relpath           TEXT NOT NULL,
    size              INTEGER NOT NULL,
    mtime_ns          INTEGER NOT NULL,
    sha256            TEXT,
    PRIMARY KEY (chunk_key, relpath)
);
CREATE TABLE IF NOT EXISTS runs (
    run_id            INTEGER PRIMARY KEY AUTOINCREMENT,
    started_utc       TEXT NOT NULL,
    finished_utc      TEXT,
    status            TEXT,
    scanned           INTEGER,
    changed           INTEGER,
    uploaded          INTEGER,
    failed            INTEGER,
    bytes_uploaded    INTEGER,
    error             TEXT
);
CREATE TABLE IF NOT EXISTS tombstones (
    chunk_key         TEXT PRIMARY KEY,
    deleted_utc       TEXT NOT NULL,
    purge_after_utc   TEXT
);
"""


def state_path(cfg: dict) -> Path:
    return Path(cfg["paths"]["state_dir"]).expanduser() / "state.sqlite"


def open_state(cfg: dict, create: bool = True) -> sqlite3.Connection | None:
    path = state_path(cfg)
    if not create and not path.exists():
        return None
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    conn.executescript(SCHEMA)
    return conn


def state_for(conn: sqlite3.Connection, key: str) -> sqlite3.Row | None:
    return conn.execute("SELECT * FROM chunks WHERE chunk_key = ?", (key,)).fetchone()


def record_files(conn: sqlite3.Connection, chunk: Chunk) -> None:
    conn.execute("DELETE FROM files WHERE chunk_key = ?", (chunk.key,))
    conn.executemany(
        "INSERT INTO files (chunk_key, relpath, size, mtime_ns, sha256) VALUES (?, ?, ?, ?, ?)",
        [(chunk.key, f.relpath, f.size, f.mtime_ns, f.sha256) for f in chunk.files],
    )


def upsert_chunk(conn: sqlite3.Connection, chunk: Chunk, fingerprint: str, *,
                 status: str, archive_relpath: str | None = None,
                 archive_sha256: str | None = None, plaintext_bytes: int | None = None,
                 encrypted_bytes: int | None = None, tier: str | None = None,
                 generation: str | None = None, error: str | None = None) -> None:
    now = utc_now()
    old = state_for(conn, chunk.key)

    if status != "success":
        # A failed attempt must not erase the last known-good archive pointer
        # or its file list. The row is marked failed so the next run retries,
        # while restore still knows which remote object is valid.
        if old is None:
            conn.execute("""
                INSERT INTO chunks (chunk_key, kind, fingerprint, archive_relpath,
                    archive_sha256, plaintext_bytes, encrypted_bytes, file_count,
                    tier, generation, created_utc, uploaded_utc, status, error)
                VALUES (?, ?, ?, NULL, NULL, ?, NULL, ?, ?, ?, ?, NULL, ?, ?)
            """, (chunk.key, chunk.kind, fingerprint, chunk.bytes, len(chunk.files),
                  tier, generation, now, status, error))
        else:
            conn.execute("""
                UPDATE chunks
                   SET status = ?, error = ?, kind = ?, file_count = ?
                 WHERE chunk_key = ?
            """, (status, error, chunk.kind, len(chunk.files), chunk.key))
        return

    conn.execute("""
        INSERT INTO chunks (chunk_key, kind, fingerprint, archive_relpath,
            archive_sha256, plaintext_bytes, encrypted_bytes, file_count, tier,
            generation, created_utc, uploaded_utc, status, error)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
        ON CONFLICT(chunk_key) DO UPDATE SET
            kind = excluded.kind,
            fingerprint = excluded.fingerprint,
            archive_relpath = excluded.archive_relpath,
            archive_sha256 = excluded.archive_sha256,
            plaintext_bytes = excluded.plaintext_bytes,
            encrypted_bytes = excluded.encrypted_bytes,
            file_count = excluded.file_count,
            tier = excluded.tier,
            generation = excluded.generation,
            uploaded_utc = excluded.uploaded_utc,
            status = excluded.status,
            error = NULL
    """, (chunk.key, chunk.kind, fingerprint, archive_relpath, archive_sha256,
          plaintext_bytes if plaintext_bytes is not None else chunk.bytes,
          encrypted_bytes, len(chunk.files), tier, generation,
          old["created_utc"] if old else now, now))
    record_files(conn, chunk)
    if old and old["archive_relpath"] and old["archive_relpath"] != archive_relpath:
        conn.execute("""
            INSERT INTO archive_history (chunk_key, archive_relpath, archive_sha256,
                tier, generation, uploaded_utc)
            VALUES (?, ?, ?, ?, ?, ?)
        """, (chunk.key, old["archive_relpath"], old["archive_sha256"],
              old["tier"], old["generation"], now))


# ---------------------------------------------------------------------------
# archive writer
# ---------------------------------------------------------------------------
class ChunkWriter:
    """Streams tar members into zstd into age."""

    def __init__(self, final: Path, tools: Tools, *, threads: int = 0,
                 no_compress: bool = False) -> None:
        self.final = final
        self.tmp = final.with_name(final.name + ".part")
        self.tmp.parent.mkdir(parents=True, exist_ok=True)
        self.tmp.unlink(missing_ok=True)
        self.age = subprocess.Popen(
            [str(tools.age), "--encrypt", "--recipients-file", str(tools.recipient),
             "--output", str(self.tmp)],
            stdin=subprocess.PIPE,
        )
        if no_compress or tools.zstd is None:
            self.zstd = None
            self.stream = self.age.stdin
        else:
            self.zstd = subprocess.Popen(
                [str(tools.zstd), "-q", f"-T{threads}", "-3", "-c"],
                stdin=subprocess.PIPE, stdout=self.age.stdin,
            )
            self.stream = self.zstd.stdin
        assert self.stream is not None
        self.tar = tarfile.open(fileobj=self.stream, mode="w|", format=tarfile.PAX_FORMAT)
        self.members = 0
        self.bytes = 0

    def add_file(self, relpath: str, abspath: Path) -> None:
        info = self.tar.gettarinfo(str(abspath), arcname=relpath)
        info.uid = info.gid = 0
        info.uname = info.gname = ""
        info.mode = 0o600
        with open(abspath, "rb") as fh:
            self.tar.addfile(info, fh)
        self.members += 1
        self.bytes += info.size

    def finish(self) -> Path:
        self.tar.close()
        if self.zstd is not None:
            if self.zstd.stdin:
                self.zstd.stdin.close()
            if self.zstd.wait() != 0:
                self._abort("zstd failed")
        if self.age.stdin:
            self.age.stdin.close()
        if self.age.wait() != 0:
            self._abort("age failed")
        if not self.tmp.is_file() or self.tmp.stat().st_size == 0:
            self._abort("age produced no output")
        with open(self.tmp, "rb") as fh:
            if fh.read(len(AGE_MAGIC)) != AGE_MAGIC:
                self._abort("output is not an age file")
        os.replace(self.tmp, self.final)
        return self.final

    def _abort(self, why: str) -> None:
        for proc in (self.zstd, self.age):
            if proc is not None and proc.poll() is None:
                proc.kill()
        self.tmp.unlink(missing_ok=True)
        raise Fail(f"{why} for {self.final.name}", 4)


# ---------------------------------------------------------------------------
# Jottacloud
# ---------------------------------------------------------------------------
def jotta_archive(tools: Tools, local: Path, remote_rel: str,
                  cfg: dict) -> str:
    remote_root = cfg["jotta"]["remote_root"].strip("/")
    remote = f"{remote_root}/{remote_rel.lstrip('/')}"
    timeout = int(cfg["jotta"].get("upload_timeout_seconds", 21600))
    cmd = [str(tools.jotta), "archive", str(local), f"--remote={remote}", "--nogui"]
    try:
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise Fail(f"jotta-cli archive timed out for {local.name}", 4)
    if result.returncode != 0:
        err = (result.stderr or result.stdout or "").strip()
        raise Fail(f"jotta-cli archive failed for {local.name}: {err}", 4)
    return remote


def _json_find_size(obj, name: str) -> int | None:
    if isinstance(obj, dict):
        values = {str(v) for v in obj.values() if isinstance(v, (str, int))}
        if any(v.rstrip("/").split("/")[-1] == name for v in values):
            for key in ("size", "Size", "bytes", "Bytes"):
                if key in obj:
                    try:
                        return int(obj[key])
                    except (TypeError, ValueError):
                        pass
        for value in obj.values():
            found = _json_find_size(value, name)
            if found is not None:
                return found
    elif isinstance(obj, list):
        for item in obj:
            found = _json_find_size(item, name)
            if found is not None:
                return found
    return None


def jotta_remote_size(tools: Tools, remote_rel: str, cfg: dict) -> int | None:
    remote_root = cfg["jotta"]["remote_root"].strip("/")
    parent = str(Path(remote_rel).parent).replace("\\", "/")
    remote_dir = f"Archive/{remote_root}/{parent}".rstrip("/")
    name = Path(remote_rel).name
    try:
        result = subprocess.run(
            [str(tools.jotta), "ls", remote_dir, "--json"],
            capture_output=True, text=True, timeout=120,
        )
    except subprocess.TimeoutExpired:
        return None
    if result.returncode != 0:
        return None
    try:
        return _json_find_size(json.loads(result.stdout), name)
    except json.JSONDecodeError:
        return None


def wait_remote(tools: Tools, remote_rel: str, expected: int, cfg: dict,
                log: Log) -> None:
    if not cfg["jotta"].get("wait_for_job", True):
        return
    deadline = time.time() + int(cfg["jotta"].get("upload_timeout_seconds", 21600))
    poll = max(1, int(cfg["jotta"].get("poll_seconds", 30)))
    while time.time() < deadline:
        size = jotta_remote_size(tools, remote_rel, cfg)
        if size == expected:
            return
        if size is not None:
            log("WARN", f"remote size {size} != expected {expected}; waiting")
        time.sleep(poll)
    raise Fail(f"remote verification timed out for {remote_rel}", 5)


# ---------------------------------------------------------------------------
# chunk build / upload
# ---------------------------------------------------------------------------
def safe_component(value: str | None) -> str:
    if not value:
        return "unknown"
    value = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", value).strip().rstrip(".")
    return value or "unknown"


def remote_relpath(chunk: Chunk, fingerprint: str) -> str:
    fp = fingerprint[:12]
    if chunk.kind == "book":
        author = safe_component(chunk.author)
        book = safe_component(chunk.book)
        return f"books/{author}/{book}/{book}__{fp}.tar.zst.age"
    if chunk.kind == "author_bundle":
        return f"authors/{safe_component(chunk.author)}/_author__{fp}.tar.zst.age"
    if chunk.kind == "loose":
        return f"loose/{safe_component(chunk.author)}/_loose__{fp}.tar.zst.age"
    if chunk.kind == "root":
        return f"root/_root__{fp}.tar.zst.age"
    if chunk.kind == "abs_db":
        return f"abs/db/absdatabase__{fp}.sqlite.age"
    if chunk.kind == "abs_metadata":
        return f"abs/metadata/_metadata__{fp}.tar.zst.age"
    raise Fail(f"unknown chunk kind: {chunk.kind}", 3)


def sqlite_snapshot(src: Path, dst: Path) -> None:
    """Consistent SQLite copy while Audiobookshelf is running."""
    import sqlite3 as _sqlite
    dst.parent.mkdir(parents=True, exist_ok=True)
    with _sqlite.connect(f"file:{src}?mode=ro", uri=True) as source:
        with _sqlite.connect(dst) as target:
            source.backup(target)


def build_chunk(chunk: Chunk, cfg: dict, tools: Tools, staging: Path,
                fingerprint: str, log: Log, no_compress: bool) -> Path:
    short = hashlib.sha1(chunk.key.encode()).hexdigest()[:16]
    final = staging / f"{short}.tar.zst.age"
    writer = ChunkWriter(final, tools, threads=0, no_compress=no_compress)
    snapshot: Path | None = None
    try:
        if chunk.special == "abs_db":
            snapshot = staging / f"{short}.sqlite"
            sqlite_snapshot(chunk.files[0].abspath, snapshot)
            writer.add_file("abs/absdatabase.sqlite", snapshot)
        else:
            for f in chunk.files:
                writer.add_file(f.relpath, f.abspath)
        result = writer.finish()
        log("INFO", f"built   : {chunk.key}  {writer.members} file(s), "
                    f"{writer.bytes / 1e6:.1f} MB -> {result.stat().st_size / 1e6:.1f} MB")
        return result
    finally:
        if snapshot is not None:
            snapshot.unlink(missing_ok=True)


def upload_chunk(chunk: Chunk, fingerprint: str, cfg: dict, tools: Tools,
                 conn: sqlite3.Connection, staging: Path, log: Log,
                 no_compress: bool, verify_remote: bool) -> int:
    archive = build_chunk(chunk, cfg, tools, staging, fingerprint, log, no_compress)
    try:
        digest = sha256_of(archive)
        remote_rel = remote_relpath(chunk, fingerprint)
        remote = jotta_archive(tools, archive, remote_rel, cfg)
        size = archive.stat().st_size
        if verify_remote:
            wait_remote(tools, remote_rel, size, cfg, log)
        upsert_chunk(conn, chunk, fingerprint, status="success",
                     archive_relpath=remote, archive_sha256=digest,
                     plaintext_bytes=chunk.bytes, encrypted_bytes=size,
                     tier=cfg["age"]["tier"],
                     generation=generation_of(cfg["age"]["tier"], tools.recipient,
                                              tools.registry))
        conn.commit()
        log("INFO", f"uploaded: {chunk.key} -> Archive/{remote}")
        return size
    except Exception as exc:
        upsert_chunk(conn, chunk, fingerprint, status="failed",
                     error=str(exc)[:1000])
        conn.commit()
        raise
    finally:
        archive.unlink(missing_ok=True)


def build_manifest(conn: sqlite3.Connection, cfg: dict, tools: Tools) -> dict:
    rows = conn.execute("SELECT * FROM chunks WHERE status = 'success' ORDER BY chunk_key").fetchall()
    chunks = []
    for row in rows:
        files = conn.execute(
            "SELECT relpath, size, mtime_ns, sha256 FROM files WHERE chunk_key = ? ORDER BY relpath",
            (row["chunk_key"],),
        ).fetchall()
        chunks.append({
            "key": row["chunk_key"],
            "kind": row["kind"],
            "fingerprint": row["fingerprint"],
            "archive": row["archive_relpath"],
            "archive_sha256": row["archive_sha256"],
            "plaintext_bytes": row["plaintext_bytes"],
            "encrypted_bytes": row["encrypted_bytes"],
            "tier": row["tier"],
            "generation": row["generation"],
            "uploaded_utc": row["uploaded_utc"],
            "files": [dict(f) for f in files],
        })
    tombstones = [
        {"key": r["chunk_key"], "deleted_utc": r["deleted_utc"],
         "purge_after_utc": r["purge_after_utc"]}
        for r in conn.execute("SELECT * FROM tombstones ORDER BY chunk_key")
    ]
    return {
        "format": "tt-books-backup/v1",
        "generated_utc": utc_now(),
        "library_root": str(Path(cfg["paths"]["library"]).expanduser()),
        "age_tier": cfg["age"]["tier"],
        "age_recipient": recipient_key(tools.recipient),
        "chunks": chunks,
        "tombstones": tombstones,
    }


def upload_manifest(conn: sqlite3.Connection, cfg: dict, tools: Tools,
                    staging: Path, log: Log) -> None:
    manifest = build_manifest(conn, cfg, tools)
    data = json.dumps(manifest, indent=2, sort_keys=True).encode() + b"\n"
    stamp = datetime.now().strftime("%Y%m%d")
    latest = staging / "latest.json.age"
    snapshot = staging / f"manifest-{stamp}.json.age"
    for out in (latest, snapshot):
        out.unlink(missing_ok=True)
        result = subprocess.run(
            [str(tools.age), "--encrypt", "--recipients-file", str(tools.recipient),
             "--output", str(out)],
            input=data, capture_output=True,
        )
        if result.returncode != 0:
            raise Fail(f"manifest encryption failed: {result.stderr.decode(errors='replace')}", 4)
        remote_rel = f"manifests/{out.name}"
        jotta_archive(tools, out, remote_rel, cfg)
        log("INFO", f"manifest: Archive/{cfg['jotta']['remote_root'].strip('/')}/{remote_rel}")
        out.unlink(missing_ok=True)


# ---------------------------------------------------------------------------
# commands
# ---------------------------------------------------------------------------
def _plan(chunks: list[Chunk], cfg: dict, conn: sqlite3.Connection | None,
          force: bool, rehash: bool) -> list[tuple[Chunk, str, bool]]:
    plan = []
    for chunk in chunks:
        with_hashes = _with_hashes(chunk, cfg, rehash)
        fp = fingerprint_chunk(with_hashes, cfg, rehash)
        skip = False
        if not force and conn is not None:
            row = state_for(conn, chunk.key)
            skip = bool(row and row["status"] == "success"
                        and row["fingerprint"] == fp
                        and row["archive_relpath"])
        plan.append((with_hashes, fp, skip))
    return plan


def cmd_inventory(args: argparse.Namespace, cfg: dict, tools: Tools, log: Log) -> int:
    root = resolve_library(cfg)
    chunks = scan_library(root, cfg) + scan_abs(cfg)
    plan = _plan(chunks, cfg, None, False, args.rehash)
    total_files = sum(len(c.files) for c, _, _ in plan)
    total_bytes = sum(c.bytes for c, _, _ in plan)
    audio = sum(c.audio_bytes for c, _, _ in plan)
    log("INFO", f"library: {root}")
    log("INFO", f"tools  : age={tools.age} zstd={tools.zstd} jotta={tools.jotta}")
    log("INFO", f"age    : tier={cfg['age']['tier']} "
                f"gen={generation_of(cfg['age']['tier'], tools.recipient, tools.registry)} "
                f"recipient={recipient_key(tools.recipient)[:12]}...")
    log("INFO", f"totals : {total_files} files, {total_bytes / 1e9:.2f} GB "
                f"({audio / 1e9:.2f} GB audio)")
    kinds = {}
    for chunk, _, _ in plan:
        kinds[chunk.kind] = kinds.get(chunk.kind, 0) + 1
    log("INFO", "chunks : " + ", ".join(f"{k}={v}" for k, v in sorted(kinds.items())))
    for chunk, fp, _ in sorted(plan, key=lambda x: x[0].bytes, reverse=True)[:args.top]:
        log("INFO", f"  {chunk.key:<55} {len(chunk.files):>5} files "
                    f"{chunk.bytes / 1e6:>9.1f} MB  fp={fp[:12]}")
    if args.json:
        payload = [{
            "key": c.key, "kind": c.kind, "files": len(c.files),
            "bytes": c.bytes, "audio_bytes": c.audio_bytes,
            "fingerprint": fp,
        } for c, fp, _ in plan]
        print(json.dumps(payload, indent=2))
    return 0


def cmd_list(args: argparse.Namespace, cfg: dict, tools: Tools, log: Log) -> int:
    conn = open_state(cfg, create=False)
    if conn is None:
        log("INFO", "no state yet")
        return 0
    rows = conn.execute("SELECT * FROM chunks ORDER BY chunk_key").fetchall()
    if not rows:
        log("INFO", "no state yet")
        return 0
    total = sum(r["encrypted_bytes"] or 0 for r in rows)
    ok = sum(1 for r in rows if r["status"] == "success")
    log("INFO", f"{len(rows)} chunk(s), {ok} success, {total / 1e9:.2f} GB encrypted")
    for r in rows:
        log("INFO", f"  {r['status']:<7} {r['chunk_key']:<55} "
                    f"{r['file_count']:>5} files "
                    f"{(r['encrypted_bytes'] or 0) / 1e6:>9.1f} MB "
                    f"{r['tier'] or '-'}/{r['generation'] or '-'} "
                    f"{r['archive_relpath'] or ''}")
    return 0


def cmd_run(args: argparse.Namespace, cfg: dict, tools: Tools, log: Log) -> int:
    root = resolve_library(cfg)
    all_chunks = scan_library(root, cfg) + scan_abs(cfg)
    chunks = all_chunks
    if args.only:
        chunks = [c for c in chunks if c.key == args.only]
    if args.author:
        needle = args.author.lower()
        chunks = [c for c in chunks if c.author and c.author.lower() == needle]
    if not chunks:
        log("ERROR", "no chunks matched the selection")
        return 3

    conn = open_state(cfg, create=not args.dry_run)
    plan = _plan(chunks, cfg, conn, args.force, args.rehash)
    todo = [(c, fp) for c, fp, skip in plan if not skip]
    skipped = len(plan) - len(todo)
    total_files = sum(len(c.files) for c, _ in todo)
    total_bytes = sum(c.bytes for c, _ in todo)
    log("INFO", f"plan   : {len(todo)} to upload, {skipped} unchanged, "
                f"{total_files} files, {total_bytes / 1e9:.2f} GB plaintext")
    for chunk, fp in sorted(todo, key=lambda x: x[0].bytes, reverse=True)[:args.top]:
        log("INFO", f"  upload {chunk.key:<50} {len(chunk.files):>5} files "
                    f"{chunk.bytes / 1e6:>9.1f} MB  fp={fp[:12]}")

    if args.dry_run:
        log("INFO", "dry-run: nothing written or uploaded")
        return 0

    # Tombstone chunks that disappeared from the library. No remote delete here.
    current = {c.key for c in all_chunks}
    for row in conn.execute("SELECT chunk_key FROM chunks WHERE status = 'success'").fetchall():
        if row["chunk_key"] not in current:
            conn.execute("""
                INSERT INTO tombstones (chunk_key, deleted_utc, purge_after_utc)
                VALUES (?, ?, ?)
                ON CONFLICT(chunk_key) DO NOTHING
            """, (row["chunk_key"], utc_now(),
                  _days_from_now(int(cfg["retention"].get("tombstone_days", 30)))))
    conn.commit()

    if not todo:
        log("INFO", "nothing to do")
        return 0

    generation = generation_of(cfg["age"]["tier"], tools.recipient, tools.registry)
    log("INFO", f"encrypt: tier={cfg['age']['tier']}/{generation} "
                f"recipient={recipient_key(tools.recipient)[:12]}...")

    staging = Path(cfg["paths"]["staging_dir"]).expanduser()
    staging.mkdir(parents=True, exist_ok=True)
    uploaded = failed = 0
    bytes_up = 0
    for chunk, fp in todo[:args.limit]:
        try:
            size = upload_chunk(chunk, fp, cfg, tools, conn, staging, log,
                                no_compress=args.no_compress,
                                verify_remote=not args.no_verify_remote)
            uploaded += 1
            bytes_up += size
        except Exception as exc:
            failed += 1
            log("ERROR", f"{chunk.key}: {exc}")
            if args.fail_fast:
                break

    try:
        upload_manifest(conn, cfg, tools, staging, log)
    except Exception as exc:
        log("ERROR", f"manifest upload failed: {exc}")
        failed += 1

    status = "SUCCESS" if failed == 0 else "PARTIAL"
    log.summary_line(f"status:[{status}] chunks:[{len(todo)}] uploaded:[{uploaded}] "
                     f"failed:[{failed}] bytes:[{bytes_up}]")
    log("INFO", f"done   : uploaded={uploaded} failed={failed} bytes={bytes_up / 1e9:.2f} GB")
    return 0 if failed == 0 else 4


def _days_from_now(days: int) -> str:
    from datetime import timedelta
    return (datetime.now(timezone.utc) + timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%SZ")


def cmd_not_implemented(args: argparse.Namespace, cfg: dict, tools: Tools, log: Log) -> int:
    log("ERROR", f"{args.command} is not implemented yet")
    return 3


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------
def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog=APP, description=__doc__.splitlines()[0])
    parser.add_argument("--config", default=str(DEFAULT_CONFIG),
                        help=f"config file (default: {DEFAULT_CONFIG})")
    sub = parser.add_subparsers(dest="command", required=True)

    inv = sub.add_parser("inventory", help="scan and group the library; no writes")
    inv.add_argument("--json", action="store_true", help="print machine-readable inventory")
    inv.add_argument("--top", type=int, default=15, help="show top N chunks by size")
    inv.add_argument("--rehash", action="store_true", help="hash every file, including audio")

    run = sub.add_parser("run", help="upload changed chunks")
    run.add_argument("--dry-run", action="store_true", help="show the plan only")
    run.add_argument("--force", action="store_true", help="re-upload even if unchanged")
    run.add_argument("--rehash", action="store_true", help="hash every file, including audio")
    run.add_argument("--only", metavar="KEY", help="one chunk key, e.g. BOOK:Author/Book")
    run.add_argument("--author", metavar="NAME", help="one author only")
    run.add_argument("--limit", type=int, default=1000000, help="cap uploads per run")
    run.add_argument("--top", type=int, default=15, help="show top N uploads")
    run.add_argument("--no-compress", action="store_true", help="skip zstd")
    run.add_argument("--no-verify-remote", action="store_true",
                     help="do not poll Jottacloud for the uploaded size")
    run.add_argument("--fail-fast", action="store_true", help="stop after the first failure")

    sub.add_parser("list", help="show local backup state")
    sub.add_parser("verify", help="verify remote chunks (not implemented yet)")
    sub.add_parser("restore", help="restore a chunk (not implemented yet)")
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    cfg = load_config(Path(args.config))
    _load_extensions(cfg)
    log = Log(Path(cfg["paths"]["log_dir"]).expanduser())
    try:
        tools = resolve_tools(cfg, require_jotta=args.command in ("run", "verify", "restore"))
        if args.command == "inventory":
            return cmd_inventory(args, cfg, tools, log)
        if args.command == "list":
            return cmd_list(args, cfg, tools, log)
        if args.command == "run":
            return cmd_run(args, cfg, tools, log)
        return cmd_not_implemented(args, cfg, tools, log)
    except Fail as exc:
        log("ERROR", str(exc))
        return exc.code
    except KeyboardInterrupt:
        log("ERROR", "interrupted")
        return 130


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
