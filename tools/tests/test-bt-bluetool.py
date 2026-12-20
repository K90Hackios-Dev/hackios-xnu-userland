#!/usr/bin/env python3
"""Exercise BlueTool boot replies with simulated kernel state and a deferred XPC send."""
from pathlib import Path
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[2] / "userland/src/services/bluetool.c").read_text()
stubs = r"""
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef const char *xpc_object_t, *xpc_connection_t;
static int ready_at, ended_at, slept, sends, releases, retained, delayed, result, firmware, manufacturer;
static int sysctlbyname(const char *name, void *out, size_t *size, void *input, size_t count) {
    assert(!input && !count && *size == sizeof(int));
    int ready = !strcmp(name, "kern.annibale.bt_ready");
    assert(ready || !strcmp(name, "kern.annibale.bt_ended"));
    *(int *)out = slept >= (ready ? ready_at : ended_at);
    return 0;
}
static void usleep(int delay) { assert(delay == 50000 && slept < 40000); slept += 50; }
#define XPC_TYPE_DICTIONARY 1
#define xpc_get_type(object) XPC_TYPE_DICTIONARY
#define xpc_dictionary_get_string(object, key) (object)
#define xpc_dictionary_get_value(object, key) (object)
#define xpc_dictionary_create_reply(object) (object)
#define xpc_dictionary_get_remote_connection(object) (object)
#define xpc_retain(object) (++retained)
#define xpc_release(object) (++releases)
#define xpc_connection_send_message(peer, reply) (++sends)
#define NSEC_PER_SEC 1000000000ull
#define dispatch_time(now, delta) (delta)
#define dispatch_after(delay, queue, block) do { assert((delay) == 5 * NSEC_PER_SEC && !sends); delayed++; (block)(); } while (0)
static void xpc_dictionary_set_int64(xpc_object_t reply, const char *key, int value) {
    assert(reply);
    if (!strcmp(key, "result")) result = value;
    else { assert(!strcmp(key, "manufacturer") && value == 15); manufacturer++; }
}
static void xpc_dictionary_set_string(xpc_object_t reply, const char *key, const char *value) {
    assert(reply && value);
    if (!strcmp(key, "firmware")) firmware++;
}
"""
cases = r"""
static void check(const char *script, int ready, int ended, int wait, int success, int deferred) {
    ready_at = ready;
    ended_at = ended;
    slept = sends = releases = retained = delayed = firmware = manufacturer = 0;
    result = -1;
    answer(script);
    assert(slept == wait && sends == 1 && releases == retained + 1 && delayed == deferred);
    assert(result == !success && firmware == success && manufacturer == success);
}
int main(void) {
    check("boot", 21500, 50000, 21500, 1, 0);
    check("init", 0, 50000, 0, 1, 0);
    check("boot", 50000, 0, 0, 0, 1);
    check("init", 50000, 50, 50, 0, 1);
    check("boot", 50000, 50000, 40000, 0, 1);
    check("deepsleep", 50000, 0, 0, 0, 0);
}
"""
with tempfile.TemporaryDirectory() as directory:
    unit = Path(directory) / "reply.c"
    binary = unit.with_suffix("")
    unit.write_text(stubs + source[source.index("static int\nbt_flag"):source.index("int\nmain(")] + cases)
    subprocess.run(["cc", "-Wall", "-Wextra", "-Werror", "-fblocks", str(unit), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
