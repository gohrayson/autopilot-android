"""Format/integrity checks only: never loads a native library or runs Gradle."""

from __future__ import annotations

import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import struct
import tempfile
import unittest
from unittest import mock
import zipfile
from contextlib import redirect_stderr, redirect_stdout


MODULE_PATH = Path(__file__).with_name("package-aar.py")
SPEC = importlib.util.spec_from_file_location("package_aar", MODULE_PATH)
packager = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(packager)


def elf_bytes(elf_class: int, machine: int, marker: bytes = b"synthetic-go-core") -> bytes:
    size = 52 if elf_class == 1 else 64
    header = bytearray(size)
    header[:7] = b"\x7fELF" + bytes((elf_class, 1, 1))
    struct.pack_into("<HHI", header, 16, 3, machine, 1)
    struct.pack_into("<H", header, 40 if elf_class == 1 else 52, size)
    return bytes(header) + marker


class PackageAarTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="autopilot-aar-test-")
        self.root = Path(self.temporary.name)
        self.addCleanup(self.temporary.cleanup)
        self.base = self.root / "base.aar"
        self.native = self.root / "jniLibs"
        self.output = self.root / "custom.aar"
        self.base_members = {}
        for name in sorted(packager.EXPECTED_BASE_MEMBERS):
            data = b"" if name.endswith("/") else ("verified-base:" + name).encode()
            self.base_members[name] = data
        self._write_base()
        for abi, (elf_class, machine) in packager.ABI_LAYOUT.items():
            folder = self.native / abi
            folder.mkdir(parents=True)
            (folder / "libclash.so").write_bytes(elf_bytes(elf_class, machine, abi.encode()))
        self.pin = mock.patch.multiple(packager, BASE_SIZE_BYTES=self.base.stat().st_size, BASE_SHA256=hashlib.sha256(self.base.read_bytes()).hexdigest())
        self.pin.start()
        self.addCleanup(self.pin.stop)
        self.runtime_pin = mock.patch.object(packager, "_read_base_pin", side_effect=lambda: {
            "url": packager.BASE_URL, "sha256": packager.BASE_SHA256, "sizeBytes": packager.BASE_SIZE_BYTES,
        })
        self.runtime_pin.start()
        self.addCleanup(self.runtime_pin.stop)

    def _write_base(self, omit: str | None = None, extra: str | None = None):
        with zipfile.ZipFile(self.base, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for name, data in self.base_members.items():
                if name != omit:
                    archive.writestr(packager._zip_info(name, len(data)), data)
            if extra:
                archive.writestr(packager._zip_info(extra, 5), b"extra")

    def _repin(self):
        packager.BASE_SIZE_BYTES = self.base.stat().st_size
        packager.BASE_SHA256 = hashlib.sha256(self.base.read_bytes()).hexdigest()

    def test_preserves_every_unchanged_member_and_replaces_only_go_cores(self):
        result = packager.package_aar(self.base, self.native, self.output)
        with zipfile.ZipFile(self.output) as archive:
            self.assertEqual(set(archive.namelist()), packager.EXPECTED_BASE_MEMBERS)
            for name, original in self.base_members.items():
                expected = (self.native / Path(name).relative_to("jni")).read_bytes() if name in packager.REPLACEMENT_MEMBERS else original
                self.assertEqual(archive.read(name), expected, name)
        self.assertTrue(result["unchangedBridgeConfirmed"])
        self.assertTrue(result["unchangedClassesConfirmed"])
        self.assertEqual(set(result["replacements"]), packager.REPLACEMENT_MEMBERS)
        self.assertEqual(result["artifact"]["sha256"], hashlib.sha256(self.output.read_bytes()).hexdigest())

    def test_cli_outputs_json_evidence_and_returns_failure_without_an_artifact(self):
        stdout = io.StringIO()
        with redirect_stdout(stdout):
            status = packager.main([str(self.base), str(self.native), str(self.output)])
        self.assertEqual(status, 0)
        self.assertEqual(json.loads(stdout.getvalue())["artifact"]["file"], "custom.aar")
        self.output.unlink()
        self.base.write_bytes(b"X" * self.base.stat().st_size)
        stdout, stderr = io.StringIO(), io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            status = packager.main([str(self.base), str(self.native), str(self.output)])
        self.assertEqual(status, 1)
        self.assertEqual(stdout.getvalue(), "")
        self.assertIn("Pinned base AAR SHA-256 differs", stderr.getvalue())
        self.assertFalse(self.output.exists())

    def test_repeated_packaging_is_byte_deterministic(self):
        packager.package_aar(self.base, self.native, self.output)
        first = self.output.read_bytes()
        second = self.root / "second.aar"
        packager.package_aar(self.base, self.native, second)
        self.assertEqual(first, second.read_bytes())
        with zipfile.ZipFile(second) as archive:
            self.assertEqual(archive.namelist(), sorted(packager.EXPECTED_BASE_MEMBERS))
            for entry in archive.infolist():
                self.assertEqual(entry.date_time, packager.ZIP_TIMESTAMP)
                self.assertEqual(entry.compress_type, packager.ZIP_COMPRESSION)

    def test_rejects_wrong_base_hash_before_opening_zip(self):
        self.base.write_bytes(b"X" * self.base.stat().st_size)
        with mock.patch.object(packager.zipfile, "ZipFile", side_effect=AssertionError("must not trust ZIP before pin")):
            with self.assertRaisesRegex(packager.PackagingError, "SHA-256"):
                packager.package_aar(self.base, self.native, self.output)
        self.assertFalse(self.output.exists())

    def test_rejects_wrong_base_size_before_opening_zip(self):
        self.base.write_bytes(b"not a pinned archive")
        with mock.patch.object(packager.zipfile, "ZipFile", side_effect=AssertionError("must not trust ZIP before pin")):
            with self.assertRaisesRegex(packager.PackagingError, "size"):
                packager.package_aar(self.base, self.native, self.output)

    def test_rejects_missing_abi_and_extra_native_members(self):
        target = self.native / "x86_64" / "libclash.so"
        data = target.read_bytes()
        target.unlink()
        with self.assertRaisesRegex(packager.PackagingError, "only a regular libclash"):
            packager.package_aar(self.base, self.native, self.output)
        target.write_bytes(data)
        (target.parent / "libmihomo-jni.so").write_bytes(b"cannot replace the bridge")
        with self.assertRaisesRegex(packager.PackagingError, "only a regular libclash"):
            packager.package_aar(self.base, self.native, self.output)

    def test_rejects_missing_abi_directory(self):
        folder = self.native / "x86_64"
        (folder / "libclash.so").unlink()
        folder.rmdir()
        with self.assertRaisesRegex(packager.PackagingError, "exactly the three"):
            packager.package_aar(self.base, self.native, self.output)

    def test_rejects_wrong_elf_machine_class_and_type(self):
        target = self.native / "arm64-v8a" / "libclash.so"
        for data in [elf_bytes(2, 62), elf_bytes(1, 183), b"not an ELF" * 10]:
            with self.subTest(header=data[:20]):
                target.write_bytes(data)
                with self.assertRaisesRegex(packager.PackagingError, "ELF"):
                    packager.package_aar(self.base, self.native, self.output)
        bad_type = bytearray(elf_bytes(2, 183))
        struct.pack_into("<H", bad_type, 16, 2)
        target.write_bytes(bad_type)
        with self.assertRaisesRegex(packager.PackagingError, "shared-library"):
            packager.package_aar(self.base, self.native, self.output)

    def test_rejects_oversized_native_library(self):
        target = self.native / "arm64-v8a" / "libclash.so"
        with mock.patch.object(packager, "MAX_LIBRARY_BYTES", target.stat().st_size - 1):
            with self.assertRaisesRegex(packager.PackagingError, "outside bound"):
                packager.package_aar(self.base, self.native, self.output)

    def test_rejects_base_entry_set_drift_even_with_a_test_pin(self):
        self._write_base(omit="classes.jar", extra="unexpected.txt")
        self._repin()
        with self.assertRaisesRegex(packager.PackagingError, "exact pinned base entry set"):
            packager.package_aar(self.base, self.native, self.output)

    def test_rejects_duplicate_base_members_even_with_a_test_pin(self):
        with zipfile.ZipFile(self.base, "a") as archive:
            with self.assertWarns(UserWarning):
                archive.writestr("classes.jar", b"duplicate")
        self._repin()
        with self.assertRaisesRegex(packager.PackagingError, "without duplicates"):
            packager.package_aar(self.base, self.native, self.output)

    def test_rejects_output_over_base_and_inside_native_tree(self):
        for output in [self.base, self.native / "custom.aar", self.native / "arm64-v8a" / "libclash.so"]:
            with self.subTest(output=output):
                with self.assertRaisesRegex(packager.PackagingError, "cannot overwrite"):
                    packager.package_aar(self.base, self.native, output)

    def test_rejects_output_hard_link_to_base(self):
        os.link(self.base, self.output)
        with self.assertRaisesRegex(packager.PackagingError, "hard link"):
            packager.package_aar(self.base, self.native, self.output)

    def test_rejects_output_hard_link_to_native_input(self):
        os.link(self.native / "x86_64" / "libclash.so", self.output)
        with self.assertRaisesRegex(packager.PackagingError, "hard link to a native input"):
            packager.package_aar(self.base, self.native, self.output)

    def test_failed_verification_keeps_existing_output_and_cleans_temporary(self):
        self.output.write_bytes(b"keep the existing artifact")
        with mock.patch.object(packager, "_verify_output", side_effect=packager.PackagingError("injected output mismatch")):
            with self.assertRaisesRegex(packager.PackagingError, "output mismatch"):
                packager.package_aar(self.base, self.native, self.output)
        self.assertEqual(self.output.read_bytes(), b"keep the existing artifact")
        self.assertEqual(list(self.root.glob(".custom.aar.*.tmp")), [])

    def test_catches_replacement_mutation_during_copy(self):
        original_copy = packager._copy_member
        def changed(source, target, size):
            digest = original_copy(source, target, size)
            return "0" * 64 if getattr(source, "name", "").endswith("libclash.so") else digest
        with mock.patch.object(packager, "_copy_member", side_effect=changed):
            with self.assertRaisesRegex(packager.PackagingError, "Replacement SHA-256 changed"):
                packager.package_aar(self.base, self.native, self.output)
        self.assertFalse(self.output.exists())
        self.assertEqual(list(self.root.glob(".custom.aar.*.tmp")), [])

    def test_output_verifier_rejects_changed_member_bytes(self):
        captured = {}
        actual_verify = packager._verify_output
        def capture(filename, expected):
            captured.update(expected)
            actual_verify(filename, expected)
        with mock.patch.object(packager, "_verify_output", side_effect=capture):
            packager.package_aar(self.base, self.native, self.output)
        wrong = self.root / "wrong.aar"
        with zipfile.ZipFile(self.output) as source, zipfile.ZipFile(wrong, "w") as destination:
            for info in source.infolist():
                data = source.read(info)
                if info.filename == "classes.jar":
                    data = bytes([data[0] ^ 1]) + data[1:]
                destination.writestr(packager._zip_info(info.filename, len(data)), data)
        with self.assertRaisesRegex(packager.PackagingError, "SHA-256 differs: classes.jar"):
            actual_verify(wrong, captured)


class PinnedBaseAarTest(unittest.TestCase):
    def test_canonical_runtime_pin_cannot_select_another_base(self):
        with tempfile.TemporaryDirectory(prefix="autopilot-base-pin-") as temporary:
            metadata = Path(temporary) / "mihomo-patch.json"
            pin = {"url": packager.BASE_URL, "sha256": packager.BASE_SHA256, "sizeBytes": packager.BASE_SIZE_BYTES}
            with mock.patch.object(packager, "PIN_PATH", metadata):
                for key, bad in [("url", "https://example.com/different.aar"), ("sha256", "0" * 64), ("sizeBytes", 1)]:
                    with self.subTest(key=key):
                        metadata.write_text(json.dumps({"wrapper": {"baseAar": {**pin, key: bad}}}), encoding="utf-8")
                        with self.assertRaisesRegex(packager.PackagingError, "exact reviewed"):
                            packager._read_base_pin()
                metadata.write_text(json.dumps({"wrapper": {"baseAar": pin}}), encoding="utf-8")
                self.assertEqual(packager._read_base_pin(), pin)

    def test_real_pinned_base_preserves_classes_and_all_jni_bridges(self):
        base = Path(os.environ.get("AUTOPILOT_PINNED_BASE_AAR", str(MODULE_PATH.parent.parent / "app/libs/libmihomo-android-v0.3.11.aar")))
        if not base.is_file():
            self.skipTest("Authentic base unavailable; set AUTOPILOT_PINNED_BASE_AAR")
        with tempfile.TemporaryDirectory(prefix="autopilot-real-base-") as temporary:
            root = Path(temporary)
            native = root / "jniLibs"
            for abi, (elf_class, machine) in packager.ABI_LAYOUT.items():
                directory = native / abi
                directory.mkdir(parents=True)
                (directory / "libclash.so").write_bytes(elf_bytes(elf_class, machine))
            output = root / "custom.aar"
            evidence = packager.package_aar(base, native, output)
            self.assertEqual(evidence["base"], {"url": packager.BASE_URL, "sha256": "01bc41748840c8200bbaf08c044ba8704e35303a3179b75a3cce8517c8944251", "sizeBytes": 46903079})
            with zipfile.ZipFile(base) as original, zipfile.ZipFile(output) as composed:
                for name in packager.EXPECTED_BASE_MEMBERS - packager.REPLACEMENT_MEMBERS:
                    self.assertEqual(original.read(name), composed.read(name), name)
            self.assertTrue(evidence["unchangedClassesConfirmed"])
            self.assertTrue(evidence["unchangedBridgeConfirmed"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
