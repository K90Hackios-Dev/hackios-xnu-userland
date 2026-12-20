#!/usr/bin/env python3
"""Check input26 motion ReportInterval state and dispatch gating on Darwin."""
from pathlib import Path
import subprocess
import sys
import tempfile

if sys.platform != "darwin":
    print("SKIP: requires Darwin CoreFoundation and IOKit")
    sys.exit(77)

SOURCE = Path(__file__).resolve().parents[2] / "userland/src/services"
CHECK = r'''
#include <assert.h>
#include <stdatomic.h>
#include <unistd.h>

#define main input26_main
#include "input26_service.c"
#undef main

int
main(void)
{
	atomic_store(&motion_report_interval_us[0], 0);
	atomic_store(&motion_report_interval_us[1], 0);
	assert(!motion_dispatch_due(HID_EVENT_TYPE_ACCEL));
	assert(!motion_dispatch_due(HID_EVENT_TYPE_GYRO));

	atomic_store(&motion_report_interval_us[0], -1);
	atomic_store(&motion_report_interval_us[1], -1);
	assert(motion_dispatch_due(HID_EVENT_TYPE_ACCEL));
	assert(motion_dispatch_due(HID_EVENT_TYPE_ACCEL));
	assert(motion_dispatch_due(HID_EVENT_TYPE_GYRO));

	atomic_store(&motion_report_interval_us[0], 50000);
	motion_last_dispatch_us[0] = 0;
	assert(motion_dispatch_due(HID_EVENT_TYPE_ACCEL));
	assert(!motion_dispatch_due(HID_EVENT_TYPE_ACCEL));
	usleep(60000);
	assert(motion_dispatch_due(HID_EVENT_TYPE_ACCEL));
	return 0;
}
'''

with tempfile.TemporaryDirectory(prefix="input26-motion-") as tmp:
    src = Path(tmp) / "check.c"
    exe = src.with_suffix("")
    src.write_text(CHECK)
    subprocess.run(["cc", "-Os", "-fblocks", "-I", str(SOURCE), "-Wl,-dead_strip",
                    "-Wl,-undefined,dynamic_lookup", "-framework", "CoreFoundation",
                    "-framework", "IOKit", str(src), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True, timeout=10)
print("PASS: input26 motion ReportInterval gating")
