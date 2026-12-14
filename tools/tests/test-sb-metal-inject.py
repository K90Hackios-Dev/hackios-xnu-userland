#!/usr/bin/env python3
"""Compile and run the host tests of the SpringBoard Metal injection.

sb_metal_test_sequence.m drives sb_metal_registration_sequence.inc and
sb_metal_test_compression_preference.m drives sb_metal_compression_preference.inc, each
with host stubs and the production flags of libannibale-sbmetal-experiment.dylib
(-fno-objc-arc -Wall -Wextra -Werror). The compression case sets and then removes a
value in a preferences domain named with a fresh UUID. The wireless display
case checks the migration against a separate, disposable preferences domain.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
TESTS = ROOT / "userland/src/tests"
CASES = (
    ("sb_metal_test_sequence.m", "SEQUENCE_PASS "),
    ("sb_metal_test_compression_preference.m", "COMPRESSION_PREFERENCE_PASS "),
    ("wireless.m", "WIRELESS_PREFERENCE_PASS "),
)

WIRELESS = r'''
int main(void) { @autoreleasepool {
    CFStringRef domain = (CFStringRef)[@"org.hackios.test." stringByAppendingString:NSUUID.UUID.UUIDString];
    CFStringRef key = CFSTR("wirelessdisplay_max_count");
    CFStringRef other = CFSTR("unrelated");
    CFPreferencesSetAppValue(other, kCFBooleanTrue, domain);
    CFPreferencesSetAppValue(key, (CFNumberRef)@0, domain);
    restore_wireless_displays(domain);
    assert(!CFPreferencesCopyAppValue(key, domain));
    assert(CFPreferencesGetAppBooleanValue(other, domain, NULL));
    for (id keep in @[@2, @NO, @"0"]) {
        CFPreferencesSetAppValue(key, (CFTypeRef)keep, domain);
        restore_wireless_displays(domain);
        CFTypeRef value = CFPreferencesCopyAppValue(key, domain);
        assert(value && CFEqual(value, keep));
        CFRelease(value);
    }
    CFPreferencesSetAppValue(key, NULL, domain);
    CFPreferencesSetAppValue(other, NULL, domain);
    assert(CFPreferencesAppSynchronize(domain));
    puts("WIRELESS_PREFERENCE_PASS zero_removed=1 other_values_preserved=1");
} return 0; }
'''


def main():
    with tempfile.TemporaryDirectory(prefix="sb-metal-inject-") as directory:
        source = (TESTS.parent / "inject/sb_metal_experiment.m").read_text()
        start = source.index("static void restore_wireless_displays(")
        end = source.index("\n}", start) + 2
        wireless = Path(directory) / "wireless.m"
        wireless.write_text("#import <Foundation/Foundation.h>\n#include <assert.h>\n" +
                            source[start:end] + WIRELESS)
        for name, marker in CASES:
            binary = Path(directory) / Path(name).stem
            subprocess.run(["xcrun", "clang", "-fno-objc-arc", "-Wall", "-Wextra", "-Werror",
                            "-framework", "Foundation", str(wireless if name == wireless.name else TESTS / name),
                            "-o", str(binary)], check=True)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            assert result.returncode == 0 and marker in result.stdout, result.stdout + result.stderr
            print(next(line for line in result.stdout.splitlines() if line.startswith(marker)))


if __name__ == "__main__":
    main()
