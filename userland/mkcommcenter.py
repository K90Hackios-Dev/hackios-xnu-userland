#!/usr/bin/env python3
"""Patch the two Internet PDP postponement guards in the 23G90 CommCenter into a signed copy.

usage: mkcommcenter.py SOURCE DEST [--trustcache PATH]

SOURCE is the stock CommCenter of iOS 26.6.2 (23G90), read-only and never modified. DEST is the patched,
ad-hoc re-signed copy. --trustcache PATH additionally writes a TrustCache v1 file for DEST; see the
TrustCache note below.

The two guard functions are at VA 0x10008c3d0 and 0x10008f368 (file offsets 0x8c3d0 and 0x8f368; __TEXT vmaddr 0x100000000).
Each one calls the vtable+0x190 isActivated check first: a tbz w0, #0 branches away
when clear, and the fall-through is a "mov w0, #0; b epilogue" block. When not activated, each one calls the
vtable+0x1c0 requiresPostponement check; the cbz w0 at the patch site (file offsets 0x8c444 and 0x8f4d0) branches to
that epilogue with w0 still 0, and the fall-through writes *outReason = -2, sets w0 = 1 and returns. The second guard
also has a vtable+0x3f8 exemption check up front (tbnz w21 at 0x10008f470 straight to its return-0 block); the two
patch sites sit after it, so its result keeps its effect.

Both patch sites become f4ffff17, b -0x30: the branch lands on the function's own "mov w0, #0" block at patch-0x30
(bytes 00008052 0f000014, checked before writing), which then reaches the epilogue with w0 = 0. A b +0x10 at the same
site would reach the epilogue with w0 = 1 unchanged, so the guard would still block the PDP context. NX789J's
documentation also records replacing the tbz w0, #0 in front of the return-0 block (file offsets 0x8c410 and 0x8f49c,
60000036) with a nop: execution then falls through to that block and skips the requiresPostponement call entirely.
The tail sites used here keep the isActivated and requiresPostponement calls, and the second guard's exemption check,
in their original order, and change only the final *outReason write and the returned value.

Strict validation, all before anything is written: the 20-byte guard pattern must hit exactly twice, at file offsets
0x8c440 and 0x8f4cc; the instruction at each patch site must be 80000034 (cbz w0, +0x10); the return-0 block at
patch-0x30 must be the expected 8 bytes; both sites must lie in __TEXT,__text; the input sha256, LC_UUID and
CodeDirectory identifier must match the pinned 23G90 values below. Any mismatch exits without creating DEST.

Entitlements & signing: the stock 23G90 CommCenter already carries an ad-hoc CodeDirectory (flags 0x2, sha256,
4096-byte pages) with seven special slots including embedded XML (slot 5) and DER (slot 7) entitlements. Because
patching two instructions changes only two code pages and keeps the file size and layout unchanged, rehash_codesig()
recomputes those two SHA-256 page hashes in place inside the CodeDirectory in pure Python. No external codesign or
ldid binary is required, macOS and Linux produce byte-identical output, all seven special slots survive untouched,
and macOS runs /usr/bin/codesign --verify --strict afterwards to confirm the signature. Entitlements survive in full
because the kernel hands a process the entitlements its signature lists
(hackios-xnu-kernel/xnu/files/libkern/amfi/miniamfi_entitlements.cpp) and a program with no signature holds none.

TrustCache: no TrustCache is written by default. This kernel registers miniamfi in place of AMFI
(hackios-xnu-kernel/xnu/files/libkern/amfi/miniamfi.c): "No trust cache contains anything, and there is no signature
policy behind it", the TrustCache load entry points return Unsupported and query returns NotFound, and
miniamfi_vnode_check_signature (xnu/files/bsd/kern/kern_minimac.c) accepts the signature, marks entitlements
validated, and populates them from the embedded blob. An ad-hoc copy with the original entitlements is therefore
accepted as it stands. --trustcache emits the NX789J TrustCache v1 layout (22-byte entries, sha256 hash type 2,
UUID derived from the CDHash entries) for use outside this kernel.

Delivery: tools/k90auto/package.py runs this script when BB_PATCH_COMM_CENTER=1 and stages the copy as
lib/CommCenter in root.apfs (/annibale/lib/CommCenter), pointing both com.apple.CommCenter jobs at it. The
stock system volume keeps its own CommCenter. With the switch unset the packer does not run this script.
"""
import hashlib
import os
import plistlib
import struct
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

EXPECTED_SHA256 = "c76326e730aa4c4f027ea160782e20f4ba1f26385e614b9585fc62d859c2a058"
EXPECTED_UUID = "C5695BA3-FAC9-30CD-A8C6-E77343544A13"
EXPECTED_IDENTIFIER = "com.apple.coretelephony"
# blraa x8, x16; cbz w0, +0x10; mov w8, #-2; str w8, [x19]; mov w0, #1
PATTERN = bytes.fromhex("10093fd78000003428008012680200b920008052")
EXPECTED_PATTERN_OFFSETS = (0x8C440, 0x8F4CC)
ORIG_INSN = bytes.fromhex("80000034")
PATCH_INSN = bytes.fromhex("f4ffff17")        # b -0x30, to the return-0 block at patch-0x30
TARGET_8B = bytes.fromhex("000080520f000014")  # mov w0, #0; b epilogue
MH_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_ARM64 = 0x0100000C
LC_SEGMENT_64 = 0x19
LC_UUID = 0x1B
LC_CODE_SIGNATURE = 0x1D
CSMAGIC_CODEDIRECTORY = 0xFADE0C02
CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CSMAGIC_EMBEDDED_ENTITLEMENTS = 0xFADE7171


def parse_macho(data):
    """LC_UUID, the __TEXT,__text range, and LC_CODE_SIGNATURE of a 64-bit arm64e executable."""
    if len(data) < 32:
        raise ValueError("input is shorter than a Mach-O header")
    magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, _flags, _res = struct.unpack_from("<8I", data, 0)
    if magic != MH_MAGIC_64:
        raise ValueError(f"unexpected Mach-O magic 0x{magic:08x}")
    if cputype != CPU_TYPE_ARM64 or cpusubtype & 0xFF != 2 or filetype != 2:
        raise ValueError(f"expected an arm64e MH_EXECUTE, got cputype 0x{cputype:x} subtype 0x{cpusubtype:x} filetype {filetype}")
    if 32 + sizeofcmds > len(data):
        raise ValueError("load commands extend past the end of the file")
    layout = {"header_end": 32 + sizeofcmds, "uuid": None, "code_sig": None}
    cursor = 32
    for _ in range(ncmds):
        if cursor + 8 > layout["header_end"]:
            raise ValueError("truncated load command")
        cmd, cmdsize = struct.unpack_from("<2I", data, cursor)
        if cmdsize < 8 or cursor + cmdsize > layout["header_end"]:
            raise ValueError(f"invalid load command size {cmdsize} at 0x{cursor:x}")
        if cmd == LC_SEGMENT_64:
            segname = data[cursor + 8:cursor + 24].split(b"\0", 1)[0].decode("ascii", "replace")
            if segname == "__TEXT":
                layout["text_vmaddr"], _vmsize, layout["text_fileoff"], _fsize = struct.unpack_from("<4Q", data, cursor + 24)
                nsects = struct.unpack_from("<I", data, cursor + 64)[0]
                if 72 + nsects * 80 > cmdsize:
                    raise ValueError("__TEXT sections extend past its LC_SEGMENT_64")
                for index in range(nsects):
                    sect = cursor + 72 + index * 80
                    if data[sect:sect + 16].split(b"\0", 1)[0] == b"__text":
                        layout["text_sect_addr"], layout["text_sect_size"] = struct.unpack_from("<2Q", data, sect + 32)
                        layout["text_sect_offset"] = struct.unpack_from("<I", data, sect + 48)[0]
        elif cmd == LC_UUID and cmdsize == 24:
            layout["uuid"] = str(uuid.UUID(bytes=data[cursor + 8:cursor + 24])).upper()
        elif cmd == LC_CODE_SIGNATURE and cmdsize == 16:
            layout["code_sig"] = struct.unpack_from("<2I", data, cursor + 8)
        cursor += cmdsize
    for key in ("uuid", "code_sig", "text_sect_offset"):
        if layout.get(key) is None:
            raise ValueError(f"Mach-O has no {key}")
    return layout


def parse_code_signature(data, layout):
    """Identifier, page size, CDHash and embedded entitlements from the CS SuperBlob."""
    off, size = layout["code_sig"]
    if size < 12 or off + size > len(data):
        raise ValueError(f"LC_CODE_SIGNATURE out of bounds: offset {off} size {size}")
    blob = data[off:off + size]
    magic, length, count = struct.unpack_from(">3I", blob, 0)
    if magic != CSMAGIC_EMBEDDED_SIGNATURE or length > size or count < 1:
        raise ValueError(f"invalid CS SuperBlob header: magic 0x{magic:08x} length {length} count {count}")
    slots = {}
    for index in range(count):
        slot_type, slot_off = struct.unpack_from(">2I", blob, 12 + index * 8)
        _magic, slot_len = struct.unpack_from(">2I", blob, slot_off)
        if slot_len < 8 or slot_off + slot_len > length:
            raise ValueError(f"CS slot {slot_type} at 0x{slot_off:x} has length {slot_len} out of range")
        slots[slot_type] = blob[slot_off:slot_off + slot_len]
    cd = slots.get(0)
    if cd is None or len(cd) < 44:
        raise ValueError("CS SuperBlob has no CodeDirectory")
    cd_magic, cd_len, _ver, _flags, _hash_off, ident_off, _nspec, _ncode, _limit = struct.unpack_from(">9I", cd, 0)
    hash_size, hash_type, _platform, page_shift = struct.unpack_from(">4B", cd, 36)
    if cd_magic != CSMAGIC_CODEDIRECTORY or cd_len != len(cd):
        raise ValueError(f"invalid CodeDirectory header: magic 0x{cd_magic:08x} length {cd_len}")
    if hash_type != 2 or hash_size != 32 or ident_off >= len(cd):
        raise ValueError("CodeDirectory is not the expected sha256 layout")
    identifier = cd[ident_off:].split(b"\0", 1)[0].decode("utf-8", "replace")
    ent_blob = slots.get(5)
    if ent_blob is None or len(ent_blob) < 8:
        raise ValueError("CS SuperBlob has no entitlements blob")
    ent_magic, ent_len = struct.unpack_from(">2I", ent_blob, 0)
    if ent_magic != CSMAGIC_EMBEDDED_ENTITLEMENTS or ent_len != len(ent_blob):
        raise ValueError(f"invalid entitlements blob: magic 0x{ent_magic:08x} length {ent_len}")
    ent_xml = ent_blob[8:]
    entitlements = plistlib.loads(ent_xml)
    if not isinstance(entitlements, dict) or not entitlements:
        raise ValueError("embedded entitlements are not a non-empty plist dictionary")
    return {"identifier": identifier, "page_size": 1 << page_shift,
            "cdhash": hashlib.sha256(cd).digest()[:20].hex(), "entitlements_xml": ent_xml}


def find_sites(data, layout):
    """The two postponement patch sites, with every expected byte checked."""
    hits, start = [], 0
    while True:
        index = data.find(PATTERN, start)
        if index < 0:
            break
        hits.append(index)
        start = index + 1
    if len(hits) != 2:
        raise ValueError(f"postponement pattern matched {len(hits)} site(s) {[hex(h) for h in hits]}; expected exactly 2")
    sect_start = layout["text_sect_offset"]
    sect_end = sect_start + layout["text_sect_size"]
    va_delta = layout["text_vmaddr"] - layout["text_fileoff"]
    sites = []
    for number, pattern_off in enumerate(hits):
        patch_off = pattern_off + 4
        target_off = patch_off - 0x30
        if pattern_off != EXPECTED_PATTERN_OFFSETS[number]:
            raise ValueError(f"pattern hit #{number + 1} at 0x{pattern_off:x} (patch 0x{patch_off:x}); "
                             f"expected 0x{EXPECTED_PATTERN_OFFSETS[number]:x} (patch 0x{EXPECTED_PATTERN_OFFSETS[number] + 4:x})")
        if not (sect_start <= target_off and patch_off + 4 <= sect_end):
            raise ValueError(f"patch site 0x{patch_off:x} or its target 0x{target_off:x} is outside __TEXT,__text")
        if data[patch_off:patch_off + 4] != ORIG_INSN:
            raise ValueError(f"instruction at 0x{patch_off:x} is {data[patch_off:patch_off + 4].hex()}; expected {ORIG_INSN.hex()}")
        if data[target_off:target_off + 8] != TARGET_8B:
            raise ValueError(f"target block at 0x{target_off:x} is {data[target_off:target_off + 8].hex()}; "
                             f"expected {TARGET_8B.hex()} (mov w0, #0; b epilogue)")
        sites.append({"pattern_offset": pattern_off, "patch_offset": patch_off, "patch_va": patch_off + va_delta,
                      "target_offset": target_off, "target_va": target_off + va_delta,
                      "orig_hex": ORIG_INSN.hex(), "patched_hex": PATCH_INSN.hex()})
    return sites


def build_trustcache_v1(cdhash_hex):
    """One-entry TrustCache v1; the UUID derives from the entry, so equal CDHashes give equal files."""
    entry = bytes.fromhex(cdhash_hex)
    if len(entry) != 20:
        raise ValueError(f"CDHash must be 20 bytes, got {len(entry)}")
    tc_uuid = uuid.UUID(bytes=hashlib.sha256(b"hakios-bb-trustcache-v1:" + entry).digest()[:16])
    header = struct.pack("<I16sI", 1, tc_uuid.bytes, 1)
    return header + struct.pack("<20sBB", entry, 2, 0)  # hash type 2 is sha256


def rehash_codesig(patched, layout, sites):
    """Update affected CodeDirectory page hashes in place and ensure CS_ADHOC (0x2) is set."""
    cs_off, cs_size = layout["code_sig"]
    if cs_size < 12 or cs_off + cs_size > len(patched):
        raise ValueError(f"LC_CODE_SIGNATURE out of bounds: offset {cs_off} size {cs_size}")
    magic, length, count = struct.unpack_from(">3I", patched, cs_off)
    if magic != CSMAGIC_EMBEDDED_SIGNATURE or length > cs_size or count < 1:
        raise ValueError(f"invalid CS SuperBlob header: magic 0x{magic:08x} length {length} count {count}")
    cd_rel = None
    for index in range(count):
        slot_type, slot_off = struct.unpack_from(">2I", patched, cs_off + 12 + index * 8)
        if slot_type == 0:
            cd_rel = slot_off
            break
    if cd_rel is None:
        raise ValueError("CS SuperBlob has no CodeDirectory")
    cd_off = cs_off + cd_rel
    cd_magic, cd_len, _ver, flags, hash_off, _ident_off, _nspec, ncode, code_limit = struct.unpack_from(">9I", patched, cd_off)
    hash_size, hash_type, _platform, page_shift = struct.unpack_from(">4B", patched, cd_off + 36)
    if cd_magic != CSMAGIC_CODEDIRECTORY or cd_rel + cd_len > length or hash_type != 2 or hash_size != 32:
        raise ValueError("CodeDirectory is not the expected sha256 layout")
    if code_limit != cs_off:
        raise ValueError(f"unexpected CodeDirectory codeLimit 0x{code_limit:x} (expected 0x{cs_off:x})")
    page_size = 1 << page_shift
    pages = sorted({(site["patch_offset"] + i) // page_size for site in sites for i in range(4)})
    for page_idx in pages:
        if page_idx >= ncode:
            raise ValueError(f"patched page {page_idx} exceeds nCodeSlots {ncode}")
        start = page_idx * page_size
        end = min(start + page_size, code_limit)
        digest = hashlib.sha256(patched[start:end]).digest()
        hpos = cd_off + hash_off + page_idx * hash_size
        if hpos + hash_size > cd_off + cd_len:
            raise ValueError(f"CodeDirectory hash slot {page_idx} out of bounds")
        patched[hpos:hpos + hash_size] = digest
    struct.pack_into(">I", patched, cd_off + 12, flags | 0x2)


def patch_commcenter_bytes(data):
    """Patch 23G90 CommCenter bytes in memory and update its ad-hoc CodeDirectory in place."""
    layout = parse_macho(data)
    sites = find_sites(data, layout)
    code_sig = parse_code_signature(data, layout)
    source_sha256 = hashlib.sha256(data).hexdigest()
    if source_sha256 != EXPECTED_SHA256:
        raise ValueError(f"input sha256 is {source_sha256}; expected {EXPECTED_SHA256} for the 23G90 CommCenter")
    if layout["uuid"] != EXPECTED_UUID:
        raise ValueError(f"input LC_UUID is {layout['uuid']}; expected {EXPECTED_UUID}")
    if code_sig["identifier"] != EXPECTED_IDENTIFIER:
        raise ValueError(f"input identifier is {code_sig['identifier']!r}; expected {EXPECTED_IDENTIFIER!r}")
    patched = bytearray(data)
    for site in sites:
        patched[site["patch_offset"]:site["patch_offset"] + 4] = PATCH_INSN
    rehash_codesig(patched, layout, sites)
    final = bytes(patched)
    final_layout = parse_macho(final)
    final_sig = parse_code_signature(final, final_layout)
    if final_layout["uuid"] != layout["uuid"]:
        raise ValueError("rehashing changed LC_UUID")
    if final_sig["entitlements_xml"] != code_sig["entitlements_xml"]:
        raise ValueError("rehashing changed the embedded entitlements")
    if final_sig["identifier"] != code_sig["identifier"]:
        raise ValueError(f"rehashing changed the identifier to {final_sig['identifier']!r}")
    for site in sites:
        if final[site["patch_offset"]:site["patch_offset"] + 4] != PATCH_INSN:
            raise ValueError(f"patched copy does not carry the patch at 0x{site['patch_offset']:x}")
    record = {"source_sha256": source_sha256, "source_size": len(data),
              "uuid": layout["uuid"], "identifier": code_sig["identifier"],
              "output_sha256": hashlib.sha256(final).hexdigest(),
              "output_size": len(final), "cdhash": final_sig["cdhash"],
              "page_size": final_sig["page_size"],
              "entitlements": {"bytes": len(code_sig["entitlements_xml"]),
                               "sha256": hashlib.sha256(code_sig["entitlements_xml"]).hexdigest(),
                               "keys": len(plistlib.loads(code_sig["entitlements_xml"])),
                               "byte_identical_after_signing": True},
              "patches": sites}
    return final, record


def patch_commcenter(source, dest, trustcache=None):
    """Write the patched, re-signed copy to dest and return a record of the input, output and both sites."""
    source, dest = Path(source), Path(dest)
    if not source.is_file():
        raise FileNotFoundError(f"input not found: {source}")
    if source.resolve() == dest.resolve():
        raise ValueError("output path is the input path; the input is read-only")
    final, record = patch_commcenter_bytes(source.read_bytes())
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = None
    try:
        fd, tmp_name = tempfile.mkstemp(prefix=".commcenter-", dir=dest.parent)
        tmp = Path(tmp_name)
        with os.fdopen(fd, "wb") as handle:
            handle.write(final)
        os.chmod(tmp, 0o755)
        if sys.platform == "darwin" and Path("/usr/bin/codesign").is_file():
            proc = subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(tmp)],
                                  capture_output=True, text=True)
            if proc.returncode != 0:
                raise ValueError(f"signature verification failed for {tmp}: {proc.stderr.strip()}")
        if trustcache is not None:
            trustcache = Path(trustcache)
            trustcache.parent.mkdir(parents=True, exist_ok=True)
            trustcache.write_bytes(build_trustcache_v1(record["cdhash"]))
        os.replace(tmp, dest)
        tmp = None
    finally:
        if tmp is not None and tmp.exists():
            tmp.unlink()
    record["source"] = str(source)
    record["output"] = str(dest)
    record["trustcache"] = str(trustcache) if trustcache is not None else None
    return record


def main(argv):
    args = list(argv)
    trustcache = None
    if "--trustcache" in args:
        index = args.index("--trustcache")
        if index + 1 >= len(args):
            sys.exit(__doc__.split("\n\n")[1])
        trustcache = args[index + 1]
        del args[index:index + 2]
    if len(args) != 2 or any(arg.startswith("--") for arg in args):
        sys.exit(__doc__.split("\n\n")[1])
    try:
        record = patch_commcenter(args[0], args[1], trustcache)
    except (ValueError, OSError, struct.error) as error:
        sys.exit(f"mkcommcenter.py: {error}")
    patches = "; ".join(f"0x{site['patch_offset']:x} (VA 0x{site['patch_va']:x}) {site['orig_hex']} -> {site['patched_hex']}"
                         for site in record["patches"])
    print(f"  commcenter patches: {patches}")
    print(f"  commcenter: {record['source_sha256']} -> {record['output']} sha256={record['output_sha256']} "
          f"cdhash={record['cdhash']} entitlements {record['entitlements']['bytes']} B byte-identical"
          + (f", trustcache {record['trustcache']}" if record["trustcache"] else ""))


if __name__ == "__main__":
    main(sys.argv[1:])
