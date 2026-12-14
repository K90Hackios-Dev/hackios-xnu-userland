/* Check the 23G90 phone-side prerequisites without a receiver or vehicle records. */
#import <AVFoundation/AVFoundation.h>
#import <ExternalAccessory/ExternalAccessory.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <dns_sd.h>
#include <mach/mach.h>
#include <net/if.h>
#include <unistd.h>

extern mach_port_t bootstrap_port;
extern kern_return_t bootstrap_look_up(mach_port_t, const char *, mach_port_t *);

@protocol CarPreferences
@property(readonly) BOOL isCarPlayCapable, isCarPlayAllowed;
@property(readonly) NSNumber *isCarPlaySetupEnabled;
@end

@protocol AccessoryTransport
+ (instancetype)sharedClient;
- (void)launchServer;
@end

static void found(DNSServiceRef ref, DNSServiceFlags flags, uint32_t index, DNSServiceErrorType error,
                  const char *name, const char *type, const char *domain, void *context)
{
    if (error) printf("browse error=%d\n", error);
    else if (index == if_nametoindex("en0")) *(int *)context += (flags & kDNSServiceFlagsAdd) ? 1 : -1;
}

int main(int argc, char **argv)
{
    if (argc > 2 || (argc == 2 && strcmp(argv[1], "transport"))) return 2;
    alarm(20);
    setvbuf(stdout, NULL, _IONBF, 0);
    if (getuid() == 0 && (setgid(501) || setuid(501))) return 1;
    @autoreleasepool {
        for (NSString *name in @[@"AssistantServices", @"CarKit", @"CoreAccessories"]) {
            NSString *path = [NSString stringWithFormat:@"/System/Library/PrivateFrameworks/%@.framework/%@", name, name];
            if (!dlopen(path.UTF8String, RTLD_NOW | RTLD_GLOBAL)) return 1;
        }
        Boolean (*enabled)(void) = dlsym(RTLD_DEFAULT, "AFPreferencesAssistantEnabled");
        id<CarPreferences> prefs = [NSClassFromString(@"CRCarPlayPreferences") new];
        if (!enabled || !prefs || ![(id)prefs respondsToSelector:@selector(isCarPlaySetupEnabled)]) return 1;
        printf("CarKit uid=%d capable=%d allowed=%d setup=%d siri=%d\n", getuid(), prefs.isCarPlayCapable,
               prefs.isCarPlayAllowed, prefs.isCarPlaySetupEnabled.boolValue, enabled());
        unsigned missing = 0;
        for (NSString *s in @[@"com.apple.iap2d.xpc", @"com.apple.iaptransportd.xpc",
                             @"com.apple.accessories.transport-server", @"com.apple.caraccessoryframework.cardata",
                             @"com.apple.carkit.pairing.service", @"com.apple.CarPlayApp.service", @"com.apple.iapd.xpc",
                             @"com.apple.airplay.discoverybroker", @"com.apple.carkit.sessionRequestHandler"]) {
            mach_port_t port = MACH_PORT_NULL;
            int result = bootstrap_look_up(bootstrap_port, s.UTF8String, &port);
            printf("lookup %s=%d\n", s.UTF8String, result);
            if (result) ++missing;
            else mach_port_deallocate(mach_task_self(), port);
        }
        if (argc == 2) {
            Class<AccessoryTransport> cls = (Class<AccessoryTransport>)NSClassFromString(@"ACCTransportClient");
            id<AccessoryTransport> transport = [cls sharedClient];
            if (!transport) return 1;
            [transport launchServer];
        }
        AVRouteDetector *routes = [AVRouteDetector new];
        routes.routeDetectionEnabled = YES;
        DNSServiceRef browse = NULL;
        int count = 0;
        unsigned index = if_nametoindex("en0");
        if (!index || DNSServiceBrowse(&browse, 0, index, "_airplay._tcp", "local.", found, &count)) return 1;
        if (DNSServiceSetDispatchQueue(browse, dispatch_get_main_queue())) return 1;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:6]];
        DNSServiceRefDeallocate(browse);
        printf("browse en0=%d multipleRoutes=%d connectedAccessories=%lu\n", count, routes.multipleRoutesDetected,
               (unsigned long)EAAccessoryManager.sharedAccessoryManager.connectedAccessories.count);
        routes.routeDetectionEnabled = NO;
        return missing != 0;
    }
}
