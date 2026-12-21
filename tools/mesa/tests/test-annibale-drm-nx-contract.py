#!/usr/bin/env python3
"""Host contract test for annibale-drm's NX789J transport additions.

Compiles tools/mesa/annibale-drm/annibale_drm.c against minimal IOKit stubs and checks:
- IOConnectMapMemory64 short mappings are rejected and unmapped;
- tu_darwin_note_surface() routes a named host pointer to selector 0x7e;
- other host pointers import through selector 0x7c;
- annibale_drm_extra_bos() appends surfaces with 0x8000 and honours
  TU_DARWIN_HOST_SELECTIVE / tu_darwin_touch_host() dirty tracking;
- GEM_CLOSE removes a handle from the host/surface registries.
"""

from pathlib import Path
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[3]
DRM_DIR = ROOT / "tools" / "mesa" / "annibale-drm"


def mesa_include():
    for candidate in (
        ROOT.parent / "hackios-xnu-kernel" / "xnu-deps" / "build" / "mesa" / "mesa-26.2.5" / "include",
        ROOT.parent / "hackios-xnu-kernel" / "out" / "ios26-resume" / "mesa-arm64e" / "mesa-26.2.5" / "include",
    ):
        if (candidate / "drm-uapi" / "msm_drm.h").is_file():
            return candidate
    raise SystemExit("missing Mesa include/drm-uapi headers")


IOKIT_HEADER = r"""
#ifndef HOST_IOKIT_STUB_H
#define HOST_IOKIT_STUB_H
#include <stddef.h>
#include <stdint.h>
typedef int kern_return_t;
typedef unsigned int io_connect_t;
typedef unsigned int mach_port_t;
typedef unsigned long long mach_vm_address_t;
typedef unsigned long long mach_vm_size_t;
typedef unsigned int IOOptionBits;
#define KERN_SUCCESS 0
#define KERN_INVALID_ARGUMENT 4
#define KERN_PROTECTION_FAILURE 2
#define kIOReturnSuccess 0
#define kIOReturnError 0x2c7
#define kIOReturnNoMemory 0x2c8
#define kIOReturnNoResources 0x2c9
#define kIOReturnBadArgument 0x2c2
#define kIOReturnUnsupported 0x2c7
#define kIOReturnNotReady 0x2cd
#define kIOReturnNoSpace 0x2c3
#define kIOReturnVMError 0x2c5
#define kIOReturnTimeout 0x2ca
#define kIOReturnBusy 0x2cb
#define kIOReturnNotFound 0x2cc
#define kIOMapAnywhere 0x00001000u
#define kIOMapReadOnly 0x00002000u
#define kIOMapWriteCombineCache 0x00004000u
#define IOCPARM_LEN(x) 0
#define mach_task_self() 0
typedef unsigned int io_service_t;
static inline void *IOServiceMatching(const char *name) { (void)name; return NULL; }
static inline io_service_t IOServiceGetMatchingService(unsigned int port, void *match) { (void)port; (void)match; return 0; }
static inline int IOServiceOpen(io_service_t service, mach_port_t task, unsigned int type, io_connect_t *conn) {
    (void)service; (void)task; (void)type; *conn = 0; return 0;
}
static inline void IOObjectRelease(io_service_t service) { (void)service; }
kern_return_t IOConnectCallStructMethod(io_connect_t connection, uint32_t selector,
    const void *input, size_t input_size, void *output, size_t *output_size);
kern_return_t IOConnectMapMemory64(io_connect_t connection, uint32_t memory_type,
    mach_port_t task, mach_vm_address_t *address, mach_vm_size_t *size, IOOptionBits options);
kern_return_t IOConnectUnmapMemory64(io_connect_t connection, uint32_t memory_type,
    mach_port_t task, mach_vm_address_t address);
#endif
"""

HARNESS = r"""
#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "IOKit/IOKitLib.h"

#include "annibale_drm.c"

static unsigned call_7c, call_7e;
static uint64_t last_7c_address, last_7c_bytes;
static uint32_t last_7e_surface;
static uint32_t map_result = 0;
static mach_vm_size_t map_mapped = 0x10000;
static unsigned unmap_calls;
static mach_vm_address_t last_unmap;
static unsigned close_calls;

kern_return_t
IOConnectCallStructMethod(io_connect_t connection, uint32_t selector,
    const void *input, size_t input_size, void *output, size_t *output_size)
{
    (void)connection; (void)input_size;
    if (output_size) *output_size = input_size;
    if (selector == 0x7c) {
        struct annibale_memory_request *r = output;
        call_7c++;
        last_7c_address = r->address; last_7c_bytes = r->size;
        r->handle = 20;
        return KERN_SUCCESS;
    }
    if (selector == 0x7e) {
        struct annibale_drm_surface *s = output;
        call_7e++;
        last_7e_surface = s->surface;
        s->handle = 30;
        s->size = 0x5000;
        return KERN_SUCCESS;
    }
    if (selector == 0x09) {
        close_calls++;
        return KERN_SUCCESS;
    }
    return kIOReturnUnsupported;
}

kern_return_t
IOConnectMapMemory64(io_connect_t connection, uint32_t memory_type,
    mach_port_t task, mach_vm_address_t *address, mach_vm_size_t *size, IOOptionBits options)
{
    (void)connection; (void)memory_type; (void)task; (void)options;
    *address = 0x10000000ull;
    *size = map_mapped;
    return map_result;
}

kern_return_t
IOConnectUnmapMemory64(io_connect_t connection, uint32_t memory_type,
    mach_port_t task, mach_vm_address_t address)
{
    (void)connection; (void)memory_type; (void)task;
    unmap_calls++; last_unmap = address;
    return KERN_SUCCESS;
}

int main(void)
{
    setenv("TU_DARWIN_HOST_SELECTIVE", "1", 1);

    /* short mapping: never hand back a view shorter than bo->size */
    map_result = KERN_SUCCESS; map_mapped = 4096;
    assert(annibale_drm_map(0, 1, 8192) == (void *)-1);
    assert(unmap_calls == 1 && last_unmap == 0x10000000ull);
    map_mapped = 0x10000;
    void *p = annibale_drm_map(0, 1, 8192);
    assert(p == (void *)0x10000000ull);
    annibale_drm_unmap(0, 1, p);
    assert(unmap_calls == 2);

    /* named surface goes through 0x7e; other host memory through 0x7c */
    tu_darwin_note_surface(77, (const void *)0x10000000ull, 0x4000);
    uint32_t handle = 0, sid = 999;
    assert(annibale_drm_import_host(0, 0x10000000ull, 0x4000, 0, &handle, &sid) == 0);
    assert(handle == 30 && sid == 77 && call_7e == 1 && last_7e_surface == 77);
    assert(annibale_drm_import_host(0, 0x20000000ull, 0x4000, 0, &handle, &sid) == 0);
    assert(handle == 20 && sid == 0 && call_7c == 1);
    assert(last_7c_address == 0x20000000ull && last_7c_bytes == 0x4000);

    struct drm_msm_gem_submit_bo bos[8] = {
        { .flags = MSM_SUBMIT_BO_READ, .handle = 99 },
        { .flags = MSM_SUBMIT_BO_READ, .handle = 20 },
        { .flags = MSM_SUBMIT_BO_READ, .handle = 30 },
    };
    unsigned n = annibale_drm_extra_bos(bos, 3, 8);
    assert(n == 3 && bos[0].handle == 99 && bos[1].handle == 20 && bos[2].handle == 30);
    /* first submission: host is dirty -> no 0x8000; surface always 0x8000 */
    assert((bos[1].flags & 0x8000u) == 0);
    assert((bos[2].flags & 0x8000u) == 0x8000u);

    /* second submission without touching: host is idle -> 0x8000 skips kernel flush */
    bos[1].flags = MSM_SUBMIT_BO_READ; n = annibale_drm_extra_bos(bos, 3, 8);
    assert(n == 3 && (bos[1].flags & 0x8000u) == 0x8000u);
    tu_darwin_touch_host((const void *)0x20000000ull, 0x4000);
    bos[1].flags = MSM_SUBMIT_BO_READ; n = annibale_drm_extra_bos(bos, 3, 8);
    assert(n == 3 && (bos[1].flags & 0x8000u) == 0);

    /* registry entries never add unknown handles to a submission */
    bos[1].handle = 99; bos[2].handle = 99; n = annibale_drm_extra_bos(bos, 3, 8);
    assert(n == 3 && bos[1].handle == 99 && bos[2].handle == 99);

    /* close forgets the host handle; it is not present in later submissions */
    drmIoctl(0, 0x09, &bos[1].handle);
    assert(close_calls == 1);
    bos[0].flags = MSM_SUBMIT_BO_READ; n = annibale_drm_extra_bos(bos, 1, 8);
    assert(n == 1 && bos[0].handle == 99);

    puts("annibale-drm NX transport contract: short map, 0x7c/0x7e routing, selective 0x8000 and handle close passed");
    return 0;
}
"""


def main():
    with tempfile.TemporaryDirectory(prefix="annibale-drm-nx-") as td:
        tmp = Path(td)
        (tmp / "IOKit").mkdir()
        (tmp / "IOKit" / "IOKitLib.h").write_text(IOKIT_HEADER)
        harness = tmp / "contract.c"
        harness.write_text(HARNESS)
        binary = tmp / "contract"
        cmd = [
            "cc", "-std=c11", "-O1", "-g", "-Wall", "-Wextra", "-Wno-unused-function",
            "-fsanitize=address,undefined", "-fno-omit-frame-pointer",
            f"-I{tmp}", f"-I{DRM_DIR}", f"-I{mesa_include()}",
            str(harness), "-lpthread", "-o", str(binary),
        ]
        subprocess.run(cmd, check=True)
        env = dict(os.environ, ASAN_OPTIONS="detect_leaks=0")
        subprocess.run([str(binary)], check=True, env=env)


if __name__ == "__main__":
    main()
