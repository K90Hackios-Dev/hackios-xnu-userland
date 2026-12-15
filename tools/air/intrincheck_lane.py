"""Render-target lane packing helpers for intrincheck.py."""
import struct

from intrincheck_ref import parse_type, wrap


def lanes_per_comp(bty):
    """32-bit render-target lanes one component of type `bty` occupies.

    A `double` is here for the same reason an `i64` is, and it was NOT: the
    generated shader put a double straight into a <4 x float> and llvm-as said
    so -- "'%c0' defined with type 'double' but expected 'float'" -- which was
    reported as `2 could not be built or did not fold`, a REFUSED row whose
    reason was a formatting mistake in this harness and nothing about the
    frontend. The frontend is fine: air.floor.f64(0x1.ccccccccccccdp+0) folds
    to 0x3FF0000000000000, exactly 1.0. So a double is carried as its two
    32-bit halves through an int4 target and put back together by unlane,
    exactly as an i64 is, and compared at 64 bits by same_float.
    """
    return 2 if bty in ("i64", "double") else 1


def comp_batches(retty):
    """[(components, cases per shader)]: how to split a result over shaders.

    A four-lane target holds `4 // lanes_per_comp` components, so a v4i64
    result does not fit in one shader at all and its components are split over
    two. Returning the split rather than assuming one shader per case is what
    keeps a component from being silently dropped -- the packing below cuts
    the lane list to four, so a v4i64 would have had components 2 and 3
    quietly never measured.
    """
    bty, rn = parse_type(retty)
    lanes = lanes_per_comp(bty)
    per_group = max(1, 4 // lanes)
    out = []
    for k in range(0, rn, per_group):
        comps = list(range(k, min(k + per_group, rn)))
        out.append((comps, max(1, 4 // (lanes * len(comps)))))
    return out


def unlane(flat, ncases, comps, bty, signed):
    """The four lanes of one shader's target, back as [[component]] per case.

    `flat` holds the lanes as they were printed: a float for a float target,
    an unsigned 32-bit word for an integer one.
    """
    lanes = lanes_per_comp(bty)
    out = []
    for i in range(ncases):
        row = []
        for p in range(len(comps)):
            base = (i * len(comps) + p) * lanes
            if base + lanes > len(flat):
                return None          # a short row is the caller's to report
            if lanes == 2:
                bits = ((flat[base] & 0xFFFFFFFF)
                        | ((flat[base + 1] & 0xFFFFFFFF) << 32))
                if bty == "double":
                    row.append(struct.unpack("<d", struct.pack("<Q", bits))[0])
                else:
                    row.append(wrap(bits, 64, bool(signed)))
            elif isinstance(flat[base], float):
                row.append(flat[base])
            else:
                row.append(wrap(flat[base], 32, bool(signed)))
        out.append(row)
    return out


