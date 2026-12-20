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
	struct service svc = {
		.properties = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
		    &kCFTypeDictionaryValueCallBacks),
		.sensor_event_type = HID_EVENT_TYPE_ACCEL,
	};
	int interval = 20000;
	CFNumberRef number = CFNumberCreate(NULL, kCFNumberIntType, &interval);
	assert(svc.properties && number);
	assert(service_set_property(NULL, &svc, NULL, CFSTR("ReportInterval"), number));
	assert(atomic_load(&motion_report_interval_us[0]) == 20000);
	CFRelease(number);
	interval = 0;
	number = CFNumberCreate(NULL, kCFNumberIntType, &interval);
	assert(number);
	assert(service_set_property(NULL, &svc, NULL, CFSTR("ReportInterval"), number));
	assert(atomic_load(&motion_report_interval_us[0]) == 0);
	CFRelease(number);
	number = CFNumberCreate(NULL, kCFNumberDoubleType, &(double){ 50000.0 });
	assert(number);
	assert(service_set_property(NULL, &svc, NULL, CFSTR("ReportInterval"), number));
	assert(atomic_load(&motion_report_interval_us[0]) == 50000);
	CFRelease(number);
	CFStringRef wrong_type = CFSTR("not-a-number");
	assert(service_set_property(NULL, &svc, NULL, CFSTR("ReportInterval"), wrong_type));
	assert(atomic_load(&motion_report_interval_us[0]) == 50000);
	CFDictionaryRef shake = (CFDictionaryRef)CFSTR("shake-value");
	assert(service_set_property(NULL, &svc, NULL, CFSTR("Shake"), shake));
	assert(service_set_property(NULL, &svc, NULL, CFSTR("BatchInterval"),
	    (CFNumberRef)CFSTR("bad-number")));
	assert(motion_index(HID_EVENT_TYPE_ACCEL) == 0);
	assert(motion_index(HID_EVENT_TYPE_GYRO) == 1);
	assert(motion_index(HID_EVENT_TYPE_ALS) == -1);
	CFRelease(svc.properties);

	struct service motion_service = { .sensor_event_type = HID_EVENT_TYPE_ACCEL };
	assert(!service_copy_event(NULL, &motion_service, NULL, HID_EVENT_TYPE_ACCEL, NULL, 0));
	cached_accel.sample.received_at = 123;
	cached_accel.sample.xyz_milli[0] = 9807;
	cached_accel.sample.xyz_milli[1] = 0;
	cached_accel.sample.xyz_milli[2] = 0;
	cached_accel_valid = true;
	IOHIDEventRef event = service_copy_event(NULL, &motion_service, NULL,
	    HID_EVENT_TYPE_ACCEL, NULL, 0);
	assert(event != NULL);
	CFRelease(event);
	cached_accel_valid = false;
	assert(!service_copy_event(NULL, &motion_service, NULL, HID_EVENT_TYPE_ACCEL, NULL, 0));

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
