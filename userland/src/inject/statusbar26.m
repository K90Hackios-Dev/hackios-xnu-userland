/*
 * libannibale-statusbar.dylib (tools/k90auto/package.py STATUSBAR): the status bar's time and
 * battery on 23G90's iPhone 17 canvas (1206x2622, 402 points) placed 12 points closer to the
 * screen edges than iOS places them. Each process lays out its own status bar, so only the
 * processes the library is inserted into get the new place.
 *
 * On that canvas iOS lays the status bar out for the Dynamic Island. The time is centred in the
 * region from the left edge + 17 points to the island - 8, the battery in the region from the
 * island + 8 to the right edge - 18: centres at 73.7 and 327.7 points with the island at
 * 138.3..263.3. The K90 has no island. After -setupInContainerView: this sets the gap between each
 * region and the island to CUTOUT_GAP; the outer edges stay, so each centre moves outward by half
 * of the added gap, to 61.7 and 339.7 (docs/analysis/2026-11-02-status-bar-layout.md).
 *
 * SpringBoard's own status bar uses SystemStatusUI's STUIStatusBarVisualProvider_DynamicSplit; an
 * application's is taken to use UIKitCore's _UIStatusBarVisualProvider_DynamicSplit. In
 * kernel-12377-rate10-w1 Settings showed the time and battery where SpringBoard did, but no line of
 * Settings' reached the log, so which class drew them there is not known. The library changes each
 * of the two classes that is loaded. Both
 * build the two constraints as region.trailing == cutout.leading - 8 and region.leading ==
 * cutout.trailing + 8 and activate them before returning; only constraints of exactly that form are
 * changed. UIKitCore's -cutoutEdgeInset is left at 8 on purpose:
 * -avoidanceFrameUpdatedFromFrame:withAnimationSettings:options: computes the regions' width from it
 * to pick their item scale, and with 32 that width (89.5) is under 0.94 x 96.7, so every item would
 * be drawn at 0.94 from the first time the island changes size. SystemStatusUI has the 8 as a
 * constant in the same computation and keeps full scale.
 */
#import <UIKit/UIKit.h>
#include <mach-o/dyld.h>
#include <objc/runtime.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <pthread.h>
#include <unistd.h>

#define IOS_CUTOUT_GAP 8.0
#define CUTOUT_GAP 32.0

@interface NSObject (StatusBar26)
- (UILayoutGuide *)cutoutLayoutGuide;
@end

typedef id (*setup_function)(id, SEL, UIView *);

static setup_function original_stui, original_uikit;

static void
widen_cutout_gap(id provider, UIView *container)
{
	UILayoutGuide *cutout = [provider cutoutLayoutGuide];
	int moved = 0;

	for (NSLayoutConstraint *constraint in container.constraints) {
		if (constraint.secondItem != cutout) {
			continue;
		}
		if (constraint.firstAttribute == NSLayoutAttributeTrailing &&
		    constraint.secondAttribute == NSLayoutAttributeLeading && constraint.constant == -IOS_CUTOUT_GAP) {
			constraint.constant = -CUTOUT_GAP;
			moved++;
		} else if (constraint.firstAttribute == NSLayoutAttributeLeading &&
		    constraint.secondAttribute == NSLayoutAttributeTrailing && constraint.constant == IOS_CUTOUT_GAP) {
			constraint.constant = CUTOUT_GAP;
			moved++;
		}
	}
	fprintf(stderr, "statusbar26: %s %s: %d of 2 region constraints moved\n", getprogname(),
	        object_getClassName(provider), moved);
}

static id
stui_setup(id self, SEL selector, UIView *container)
{
	id regions = original_stui(self, selector, container);

	widen_cutout_gap(self, container);
	return regions;
}

static id
uikit_setup(id self, SEL selector, UIView *container)
{
	id regions = original_uikit(self, selector, container);

	widen_cutout_gap(self, container);
	return regions;
}

static void
install(const char *class_name, IMP replacement, setup_function *original)
{
	Class cls = objc_getClass(class_name);
	Method method = cls ? class_getInstanceMethod(cls, @selector(setupInContainerView:)) : NULL;
	const char *encoding = method ? method_getTypeEncoding(method) : NULL;

	if (cls == Nil) {
		return;
	}
	if (encoding == NULL || strcmp(encoding, "@24@0:8@16") != 0 ||
	    class_getInstanceMethod(cls, @selector(cutoutLayoutGuide)) == NULL) {
		fprintf(stderr, "statusbar26: %s %s: setupInContainerView: is %s, left alone\n", getprogname(),
		        class_name, encoding ? encoding : "missing");
		return;
	}
	*original = (setup_function)method_setImplementation(method, replacement);
	fprintf(stderr, "statusbar26: %s %s: cutout gap %.0f\n", getprogname(), class_name, CUTOUT_GAP);
}


/* ---- diagnostic: dump STUIStatusBarData cellular entries to /private/var/tmp/sbdata.log ---- */
static FILE *sbdata_file;
static int sbdata_lines;
static IMP sbdata_orig_cellular, sbdata_orig_secondary;
static void sbct_start(void);

static void
sbdata_dump(const char *which, id entry)
{
	if (sbdata_file == NULL) {
		sbdata_file = fopen("/private/var/tmp/sbdata.log", "a");
		if (sbdata_file == NULL) {
			return;
		}
	}
	if (entry == nil || sbdata_lines >= 400) {
		return;
	}
	sbdata_lines++;
	fprintf(sbdata_file, "%s %s class=%s desc=%s\n", getprogname(), which,
	        [NSStringFromClass(object_getClass(entry)) UTF8String], [[entry description] UTF8String]);
	unsigned n = 0;
	objc_property_t *props = class_copyPropertyList(object_getClass(entry), &n);
	for (unsigned i = 0; i < n; i++) {
		const char *name = property_getName(props[i]);
		id value = nil;
		@try {
			value = [entry valueForKey:[NSString stringWithUTF8String:name]];
		} @catch (NSException *e) {
			value = nil;
		}
		if (value != nil) {
			fprintf(sbdata_file, "  %s=%s\n", name, [[value description] UTF8String]);
		}
	}
	free(props);
	fflush(sbdata_file);
}

static void
sbdata_set_cellular(id self, SEL command, id entry)
{
	if (sbdata_orig_cellular != NULL) {
		((void (*)(id, SEL, id))sbdata_orig_cellular)(self, command, entry);
	}
	sbdata_dump("primary", entry);
}

static void
sbdata_set_secondary(id self, SEL command, id entry)
{
	if (sbdata_orig_secondary != NULL) {
		((void (*)(id, SEL, id))sbdata_orig_secondary)(self, command, entry);
	}
	sbdata_dump("secondary", entry);
}

static void
sbdata_install(void)
{
	static int done;
	Class cls;
	Method m, sec;

	if (done) {
		return;
	}
	cls = objc_getClass("STUIStatusBarData");
	if (cls == Nil) {
		return;
	}
	m = class_getInstanceMethod(cls, @selector(setCellularEntry:));
	sec = class_getInstanceMethod(cls, @selector(setSecondaryCellularEntry:));
	if (m != NULL && sbdata_orig_cellular == NULL) {
		sbdata_orig_cellular = method_setImplementation(m, (IMP)sbdata_set_cellular);
	}
	if (sec != NULL && sbdata_orig_secondary == NULL) {
		sbdata_orig_secondary = method_setImplementation(sec, (IMP)sbdata_set_secondary);
	}
	if (sbdata_orig_cellular != NULL || sbdata_orig_secondary != NULL) {
		done = 1;
		sbct_start();
		fprintf(stderr, "statusbar26: %s STUIStatusBarData probe installed (cellular %d secondary %d)\n",
		        getprogname(), sbdata_orig_cellular != NULL, sbdata_orig_secondary != NULL);
	}
}


/* ---- diagnostic: poll CoreTelephony per-service signal strength from inside SpringBoard ---- */
static void *
sbct_poll(void *arg)
{
	(void)arg;
	for (int i = 0; i < 40; i++) {
		sleep(3);
		@autoreleasepool {
			Class cls = NSClassFromString(@"CTTelephonyNetworkInfo");
			if (cls == Nil) {
				continue;
			}
			id info = [[cls alloc] init];
			id sig = nil, rat = nil;
			FILE *f;
			@try {
				sig = [info valueForKey:@"serviceSignalStrength"];
				rat = [info valueForKey:@"serviceCurrentRadioAccessTechnology"];
			} @catch (NSException *e) {
				(void)e;
			}
			f = fopen("/private/var/tmp/sbct.log", "a");
			if (f != NULL) {
				fprintf(f, "POLL %d sig=%s rat=%s\n", i,
				        sig ? [[sig description] UTF8String] : "(nil)",
				        rat ? [[rat description] UTF8String] : "(nil)");
				fflush(f);
				fclose(f);
			}
		}
	}
	return NULL;
}

static void
sbct_start(void)
{
	static int started;
	pthread_t th;

	if (started || strcmp(getprogname(), "SpringBoard") != 0) {
		return;
	}
	started = 1;
	if (pthread_create(&th, NULL, sbct_poll, NULL) == 0) {
		pthread_detach(th);
	}
}

/* again whenever an image is added: SystemStatusUI may be loaded after this library */
static void
install_both(const struct mach_header *header, intptr_t slide)
{
	(void)header;
	(void)slide;
	if (original_stui == NULL) {
		install("STUIStatusBarVisualProvider_DynamicSplit", (IMP)stui_setup, &original_stui);
	}
	if (original_uikit == NULL) {
		install("_UIStatusBarVisualProvider_DynamicSplit", (IMP)uikit_setup, &original_uikit);
	}
	sbdata_install();
}

__attribute__((constructor)) static void
statusbar26_start(void)
{
	_dyld_register_func_for_add_image(install_both);
}
