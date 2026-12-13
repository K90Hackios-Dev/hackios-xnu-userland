#!/usr/bin/env python3
"""Check mkcommcenter.py against the real 23G90 CommCenter when it is present."""
import hashlib
import importlib.util
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("mkcommcenter.py")
# build.sh takes the ios26 tree from $IOS (default ../ios26 beside this file) and reads rootfs/ under it
IOS = Path(os.environ["IOS"]) if os.environ.get("IOS") else Path(__file__).resolve().parents[1] / "ios26"
if not IOS.is_absolute():
    IOS = (Path(__file__).resolve().parent / IOS).resolve()
COMM_CENTER = IOS / "rootfs/System/Library/Frameworks/CoreTelephony.framework/Support/CommCenter"
PATCH_OFFSETS = (0x8C444, 0x8F4D0)
spec = importlib.util.spec_from_file_location("mkcommcenter", SCRIPT)
mkcommcenter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mkcommcenter)


def run(*args):
    return subprocess.run([sys.executable, str(SCRIPT), *map(str, args)], capture_output=True, text=True)


def signature_of(data):
    return mkcommcenter.parse_code_signature(data, mkcommcenter.parse_macho(data))


def body_diffs(source, dest):
    """Offsets differing between header end and the code signature, the range signing may resize after."""
    source_layout, dest_layout = mkcommcenter.parse_macho(source), mkcommcenter.parse_macho(dest)
    start = source_layout["header_end"]
    source_body = source[start:source_layout["code_sig"][0]]
    dest_body = dest[dest_layout["header_end"]:dest_layout["code_sig"][0]]
    if len(source_body) != len(dest_body):
        return None
    return [start + i for i in range(len(source_body)) if source_body[i] != dest_body[i]]


@unittest.skipUnless(COMM_CENTER.is_file(), "the 23G90 CommCenter is only in a local ios26 tree")
class PatchedCopyTest(unittest.TestCase):
    def test_patches_two_guards_and_keeps_entitlements(self):
        source = COMM_CENTER.read_bytes()
        before = hashlib.sha256(source).hexdigest()
        with tempfile.TemporaryDirectory() as directory:
            dest = Path(directory) / "CommCenter"
            result = run(COMM_CENTER, dest)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("0x8c444", result.stdout)
            self.assertIn("0x8f4d0", result.stdout)
            self.assertIn("80000034 -> f4ffff17", result.stdout)
            copy = dest.read_bytes()
            for offset in PATCH_OFFSETS:
                self.assertEqual(source[offset:offset + 4].hex(), "80000034")
                self.assertEqual(copy[offset:offset + 4], mkcommcenter.PATCH_INSN)
                self.assertEqual(copy[offset - 0x30:offset - 0x28], mkcommcenter.TARGET_8B)
            expected = sorted({offset + i for offset in PATCH_OFFSETS for i in range(4)})
            self.assertEqual(body_diffs(source, copy), expected)
            self.assertEqual(len(copy), len(source))
            total_diffs = sum(a != b for a, b in zip(source, copy))
            self.assertLessEqual(total_diffs, 8 + 2 * 32)
            mem_copy, _ = mkcommcenter.patch_commcenter_bytes(source)
            self.assertEqual(mem_copy, copy)
            source_sig, copy_sig = signature_of(source), signature_of(copy)
            self.assertEqual(copy_sig["entitlements_xml"], source_sig["entitlements_xml"])
            self.assertEqual(plistlib.loads(copy_sig["entitlements_xml"]),
                             plistlib.loads(source_sig["entitlements_xml"]))
            self.assertEqual(copy_sig["identifier"], source_sig["identifier"])
            self.assertEqual(copy_sig["page_size"], source_sig["page_size"])
            trustcache = Path(directory) / "CommCenter.trustcache"
            self.assertFalse(trustcache.exists())
            if sys.platform == "darwin":
                verify = subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(dest)],
                                        capture_output=True, text=True)
                self.assertEqual(verify.returncode, 0, verify.stderr)
        self.assertEqual(hashlib.sha256(COMM_CENTER.read_bytes()).hexdigest(), before)

    def test_trustcache_only_when_asked(self):
        with tempfile.TemporaryDirectory() as directory:
            dest, trustcache = Path(directory) / "CommCenter", Path(directory) / "commcenter.trustcache"
            result = run(COMM_CENTER, dest, "--trustcache", trustcache)
            self.assertEqual(result.returncode, 0, result.stderr)
            blob = trustcache.read_bytes()
            version, _uuid, count = struct.unpack_from("<I16sI", blob, 0)
            cdhash, hash_type, _flags = struct.unpack_from("<20sBB", blob, 24)
            self.assertEqual((version, count), (1, 1))
            self.assertEqual(len(blob), 24 + 22)
            self.assertEqual(hash_type, 2)
            self.assertEqual(cdhash.hex(), signature_of(dest.read_bytes())["cdhash"])


@unittest.skipUnless(COMM_CENTER.is_file(), "the 23G90 CommCenter is only in a local ios26 tree")
class RefusalTest(unittest.TestCase):
    def tampered(self, directory, change):
        data = bytearray(COMM_CENTER.read_bytes())
        change(data)
        source = Path(directory) / "CommCenter"
        source.write_bytes(bytes(data))
        return source

    def refused(self, change, message):
        with tempfile.TemporaryDirectory() as directory:
            dest = Path(directory) / "out" / "CommCenter"
            result = run(self.tampered(directory, change), dest)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(message, result.stderr)
            self.assertFalse(dest.exists())

    def test_refuses_a_missing_guard(self):
        def change(data):
            data[PATCH_OFFSETS[1]] ^= 0xFF
        self.refused(change, "matched 1 site(s)")

    def test_refuses_a_third_guard(self):
        def change(data):
            data[0x100000:0x100000 + len(mkcommcenter.PATTERN)] = mkcommcenter.PATTERN
        self.refused(change, "matched 3 site(s)")

    def test_refuses_a_changed_return_zero_block(self):
        def change(data):
            data[0x8C414:0x8C418] = bytes.fromhex("20008052")  # mov w0, #1 in place of mov w0, #0
        self.refused(change, "target block at 0x8c414")

    def test_refuses_an_unexpected_input(self):
        def change(data):
            data[0x200000] ^= 0xFF
        self.refused(change, "sha256")


if __name__ == "__main__":
    unittest.main()
