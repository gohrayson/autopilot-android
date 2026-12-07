#!/usr/bin/env python3
"""Compose the custom core with the byte-identical, independently pinned bridge."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import stat
import struct
import sys
import tempfile
from typing import BinaryIO
import zipfile


BASE_SIZE_BYTES = 46903079
BASE_SHA256 = "01bc41748840c8200bbaf08c044ba8704e35303a3179b75a3cce8517c8944251"
BASE_URL = "https://github.com/oviron/libmihomo-android/releases/download/v0.3.11/libmihomo-android-v0.3.11.aar"
PIN_PATH = Path(__file__).with_name("mihomo-patch.json")
MAX_LIBRARY_BYTES = 128 * 1024 * 1024
MAX_OUTPUT_BYTES = 192 * 1024 * 1024
CHUNK_BYTES = 1024 * 1024
ZIP_TIMESTAMP = (1980, 1, 1, 0, 0, 0)
ZIP_COMPRESSION = zipfile.ZIP_DEFLATED
ZIP_COMPRESSION_LEVEL = 9
ABI_LAYOUT = {
    "arm64-v8a": (2, 183),
    "armeabi-v7a": (1, 40),
    "x86_64": (2, 62),
}
REPLACEMENT_MEMBERS = frozenset(f"jni/{abi}/libclash.so" for abi in ABI_LAYOUT)
BRIDGE_MEMBERS = frozenset(f"jni/{abi}/libmihomo-jni.so" for abi in ABI_LAYOUT)
EXPECTED_BASE_MEMBERS = frozenset({
    "R.txt",
    "AndroidManifest.xml",
    "classes.jar",
    "proguard.txt",
    "META-INF/com/android/build/gradle/aar-metadata.properties",
    "jni/",
    *(f"jni/{abi}/" for abi in ABI_LAYOUT),
    *REPLACEMENT_MEMBERS,
    *BRIDGE_MEMBERS,
})


class PackagingError(ValueError):
    """An input or the resulting archive differs from its required contract."""


def _fail(message: str) -> None:
    raise PackagingError(message)


def _digest(stream: BinaryIO, expected_size: int) -> str:
    hasher = hashlib.sha256()
    size = 0
    while chunk := stream.read(CHUNK_BYTES):
        size += len(chunk)
        if size > expected_size:
            _fail("Input grew beyond its verified size")
        hasher.update(chunk)
    if size != expected_size:
        _fail("Input size changed while reading")
    return hasher.hexdigest()


def _regular(path: Path) -> os.stat_result:
    try:
        info = path.lstat()
    except OSError as error:
        raise PackagingError(f"Required regular file is unavailable: {path}") from error
    if not stat.S_ISREG(info.st_mode):
        _fail(f"Require a regular file without symlinks: {path}")
    return info


def _read_base_pin() -> dict[str, object]:
    try:
        if _regular(PIN_PATH).st_size > 256 * 1024:
            _fail("Canonical native patch manifest is oversized")
        metadata = json.loads(PIN_PATH.read_text(encoding="utf-8"))
        pin = metadata["wrapper"]["baseAar"]
    except (KeyError, TypeError, OSError, ValueError) as error:
        raise PackagingError("Canonical mihomo-patch.json wrapper.baseAar is required") from error
    expected = {"url": BASE_URL, "sha256": BASE_SHA256, "sizeBytes": BASE_SIZE_BYTES}
    if not isinstance(pin, dict) or pin != expected or type(pin.get("sizeBytes")) is not int:
        _fail("Canonical base AAR pin differs from the exact reviewed upstream artifact")
    return pin


def _verify_base(stream: BinaryIO, pin: dict[str, object]) -> None:
    info = os.fstat(stream.fileno())
    if not stat.S_ISREG(info.st_mode) or info.st_size != pin["sizeBytes"]:
        _fail("Pinned base AAR size differs")
    stream.seek(0)
    if _digest(stream, pin["sizeBytes"]) != pin["sha256"]:
        _fail("Pinned base AAR SHA-256 differs")
    stream.seek(0)


def _inventory(archive: zipfile.ZipFile) -> dict[str, zipfile.ZipInfo]:
    entries = archive.infolist()
    names = [entry.filename for entry in entries]
    if len(names) != len(EXPECTED_BASE_MEMBERS) or set(names) != EXPECTED_BASE_MEMBERS:
        _fail("AAR must contain the exact pinned base entry set without duplicates")
    for entry in entries:
        if entry.flag_bits & 1 or entry.is_dir() != entry.filename.endswith("/"):
            _fail(f"Invalid encrypted or directory AAR member: {entry.filename}")
        mode = entry.external_attr >> 16
        if not (stat.S_ISDIR(mode) if entry.is_dir() else stat.S_ISREG(mode)) or entry.file_size < 0:
            _fail(f"Invalid AAR member: {entry.filename}")
        if entry.is_dir() and entry.file_size != 0:
            _fail(f"AAR directory contains bytes: {entry.filename}")
    return {entry.filename: entry for entry in entries}


def _replacement_files(native: Path) -> dict[str, tuple[Path, int, str]]:
    try:
        if not stat.S_ISDIR(native.lstat().st_mode):
            _fail("Native input must be a real directory without symlinks")
        if {entry.name for entry in native.iterdir()} != set(ABI_LAYOUT):
            _fail("Native input requires exactly the three pinned ABI directories")
    except OSError as error:
        raise PackagingError("Native input directory is unavailable") from error
    files = {}
    for abi, (elf_class, machine) in ABI_LAYOUT.items():
        directory = native / abi
        if not stat.S_ISDIR(directory.lstat().st_mode) or {entry.name for entry in directory.iterdir()} != {"libclash.so"}:
            _fail(f"Native ABI must contain only a regular libclash.so: {abi}")
        filename = directory / "libclash.so"
        info = _regular(filename)
        header_size = 52 if elf_class == 1 else 64
        if not header_size <= info.st_size <= MAX_LIBRARY_BYTES:
            _fail(f"Native library size outside bound: {abi}")
        with filename.open("rb") as source:
            opened = os.fstat(source.fileno())
            if not stat.S_ISREG(opened.st_mode) or opened.st_size != info.st_size:
                _fail(f"Native library changed before reading: {abi}")
            header = source.read(header_size)
            if len(header) != header_size or header[:4] != b"\x7fELF" or header[4:7] != bytes((elf_class, 1, 1)):
                _fail(f"Native ELF class, endianness or version differs: {abi}")
            if struct.unpack_from("<HHI", header, 16) != (3, machine, 1):
                _fail(f"Native ELF shared-library type or machine differs: {abi}")
            size_offset = 40 if elf_class == 1 else 52
            if struct.unpack_from("<H", header, size_offset)[0] != header_size:
                _fail(f"Native ELF header size differs: {abi}")
            source.seek(0)
            digest = _digest(source, info.st_size)
        files[f"jni/{abi}/libclash.so"] = (filename, info.st_size, digest)
    if set(files) != REPLACEMENT_MEMBERS:
        _fail("Replacement set must contain only the pinned libclash.so paths")
    return files


def _output_path(base: Path, native: Path, output: Path) -> Path:
    resolved = output.resolve()
    if resolved == base.resolve() or resolved == native.resolve() or native.resolve() in resolved.parents:
        _fail("Output cannot overwrite the base AAR or be inside the native input tree")
    if output.is_symlink():
        _fail("Output cannot be a symlink")
    if output.exists():
        _regular(output)
        if os.path.samefile(base, output):
            _fail("Output cannot overwrite a hard link to the base AAR")
        for abi in ABI_LAYOUT:
            replacement = native / abi / "libclash.so"
            if replacement.exists() and os.path.samefile(replacement, output):
                _fail("Output cannot overwrite a hard link to a native input")
    return resolved


def _zip_info(name: str, size: int) -> zipfile.ZipInfo:
    entry = zipfile.ZipInfo(name, ZIP_TIMESTAMP)
    entry.create_system = 3
    entry.create_version = 20
    entry.extract_version = 20
    entry.compress_type = ZIP_COMPRESSION
    # Python 3.11 uses this field for streaming ZipInfo writes. Set explicitly
    # rather than inheriting the zlib/default compression level.
    entry._compresslevel = ZIP_COMPRESSION_LEVEL
    entry.file_size = size
    directory = name.endswith("/")
    entry.external_attr = ((stat.S_IFDIR | 0o755) if directory else (stat.S_IFREG | 0o644)) << 16
    if directory:
        entry.external_attr |= 0x10
    return entry


def _copy_member(source: BinaryIO, target: BinaryIO, size: int) -> str:
    hasher = hashlib.sha256()
    copied = 0
    while chunk := source.read(CHUNK_BYTES):
        copied += len(chunk)
        if copied > size:
            _fail("AAR member grew while copying")
        target.write(chunk)
        hasher.update(chunk)
    if copied != size:
        _fail("AAR member size changed while copying")
    return hasher.hexdigest()


def _verify_output(filename: Path, expected: dict[str, dict[str, object]]) -> None:
    with zipfile.ZipFile(filename) as archive:
        members = _inventory(archive)
        if list(members) != sorted(EXPECTED_BASE_MEMBERS) or archive.comment:
            _fail("Output ZIP order or archive comment is not deterministic")
        for name, entry in members.items():
            if entry.date_time != ZIP_TIMESTAMP or entry.compress_type != ZIP_COMPRESSION or entry.extra or entry.comment:
                _fail(f"Output ZIP metadata differs: {name}")
            record = expected[name]
            if entry.file_size != record["sizeBytes"]:
                _fail(f"Output member size differs: {name}")
            with archive.open(entry) as member:
                if _digest(member, entry.file_size) != record["sha256"]:
                    _fail(f"Output member SHA-256 differs: {name}")


def package_aar(base: Path | str, native: Path | str, output: Path | str) -> dict[str, object]:
    base, native, output = Path(base), Path(native), Path(output)
    _regular(base)
    output = _output_path(base, native, output)
    base_pin = _read_base_pin()
    temporary = None
    try:
        with base.open("rb") as base_stream:
            # Authenticate the raw archive before trusting its ZIP directory.
            _verify_base(base_stream, base_pin)
            with zipfile.ZipFile(base_stream) as original:
                members = _inventory(original)
                replacements = _replacement_files(native)
                output.parent.mkdir(parents=True, exist_ok=True)
                descriptor, temporary_name = tempfile.mkstemp(prefix=f".{output.name}.", suffix=".tmp", dir=output.parent)
                temporary = Path(temporary_name)
                expected = {}
                with os.fdopen(descriptor, "w+b") as destination:
                    with zipfile.ZipFile(destination, "w", compression=ZIP_COMPRESSION, compresslevel=ZIP_COMPRESSION_LEVEL, allowZip64=False) as composed:
                        for name in sorted(EXPECTED_BASE_MEMBERS):
                            size = replacements[name][1] if name in replacements else members[name].file_size
                            source = replacements[name][0].open("rb") if name in replacements else original.open(members[name])
                            with source, composed.open(_zip_info(name, size), "w") as target:
                                digest = _copy_member(source, target, size)
                            if name in replacements and digest != replacements[name][2]:
                                _fail(f"Replacement SHA-256 changed while packaging: {name}")
                            expected[name] = {"sizeBytes": size, "sha256": digest}
                    destination.flush()
                    os.fsync(destination.fileno())
                if temporary.stat().st_size > MAX_OUTPUT_BYTES:
                    _fail("Composed AAR exceeds the bounded artifact size")
                _verify_output(temporary, expected)
                # Reject a changed source archive even if it changed after the
                # initial pin check or while unchanged members were copied.
                _verify_base(base_stream, base_pin)
        with temporary.open("rb") as artifact:
            artifact_size = temporary.stat().st_size
            artifact_sha256 = _digest(artifact, artifact_size)
        unchanged = {name: expected[name] for name in sorted(EXPECTED_BASE_MEMBERS - REPLACEMENT_MEMBERS)}
        replacement_evidence = {name: expected[name] for name in sorted(REPLACEMENT_MEMBERS)}
        evidence = {
            "schemaVersion": 1,
            "method": "pinned-base-aar-go-core-replacement",
            "base": base_pin,
            "unchangedMembers": unchanged,
            "unchangedClassesConfirmed": "classes.jar" in unchanged,
            "unchangedBridgeConfirmed": BRIDGE_MEMBERS <= unchanged.keys(),
            "replacements": replacement_evidence,
            "artifact": {"file": output.name, "sha256": artifact_sha256, "sizeBytes": artifact_size},
        }
        os.replace(temporary, output)
        temporary = None
        return evidence
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base_aar", type=Path, help="Exact pinned upstream v0.3.11 AAR")
    parser.add_argument("native_directory", type=Path, help="Wrapper src/main/jniLibs containing three compiled Go cores")
    parser.add_argument("output_aar", type=Path)
    args = parser.parse_args(argv)
    try:
        evidence = package_aar(args.base_aar, args.native_directory, args.output_aar)
    except (PackagingError, OSError, zipfile.BadZipFile, RuntimeError) as error:
        print(f"AAR packaging: {error}", file=sys.stderr)
        return 1
    print(json.dumps(evidence, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
