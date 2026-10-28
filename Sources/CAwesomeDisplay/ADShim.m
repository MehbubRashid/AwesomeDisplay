//
//  ADShim.m
//
//  The small amount of Objective-C we cannot express from Swift:
//
//    * runtime presence checks for classes we only declared, never defined;
//    * CoreBrightness, whose Night Shift and True Tone classes are reached by
//      name because the framework is not linked into this process.
//

#import "include/AwesomeDisplayPrivate.h"

#import <dlfcn.h>

BOOL ADPrivateClassesAvailable(void) {
    static const char *const required[] = {
        "CGVirtualDisplay",
        "CGVirtualDisplayDescriptor",
        "CGVirtualDisplaySettings",
        "CGVirtualDisplayMode",
    };
    for (size_t i = 0; i < sizeof(required) / sizeof(required[0]); i++) {
        if (NSClassFromString(@(required[i])) == nil) {
            return NO;
        }
    }
    return YES;
}

_Static_assert(sizeof(ADDisplayModeDescription) == AD_DISPLAY_MODE_DESCRIPTION_SIZE,
               "ADDisplayModeDescription must stay 212 bytes or the window server "
               "will reject the length argument");

BOOL ADDisplayModeDescriptionIsSane(const ADDisplayModeDescription *description) {
    if (description == NULL) { return NO; }
    // Two independent anchors: the size the window server believes the struct
    // is, and a field it fills with a copy of one it already wrote. Both
    // landing where we expect means the offsets in between did too.
    if (description->structSize != AD_DISPLAY_MODE_DESCRIPTION_SIZE) { return NO; }
    if (description->modeNumberEcho != description->modeNumber) { return NO; }
    return YES;
}

#pragma mark - CoreBrightness

// Declared here rather than in the public header: these interfaces exist only
// to give the compiler method signatures. Instances always come from
// NSClassFromString, so no private class symbol is referenced at link time.

@interface ADBlueLightClient : NSObject
+ (BOOL)supportsBlueLightReduction;
- (BOOL)getBlueLightStatus:(ADNightShiftStatus *)status;
- (BOOL)setEnabled:(BOOL)enabled;
- (BOOL)getStrength:(float *)strength;
- (BOOL)setStrength:(float)strength commit:(BOOL)commit;
@end

@interface ADTrueToneClient : NSObject
- (BOOL)supported;
- (BOOL)available;
- (BOOL)enabled;
- (BOOL)setEnabled:(BOOL)enabled;
@end

/// Loads CoreBrightness once. Returns NO if the framework is not there.
static BOOL ADLoadCoreBrightness(void) {
    static BOOL loaded = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        loaded = dlopen(
            "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness",
            RTLD_LAZY | RTLD_LOCAL) != NULL;
    });
    return loaded;
}

/// Shared Night Shift client, or nil when unavailable.
static ADBlueLightClient *ADBlueLight(void) {
    static ADBlueLightClient *client = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!ADLoadCoreBrightness()) { return; }
        Class cls = NSClassFromString(@"CBBlueLightClient");
        if (cls == nil) { return; }
        client = [[cls alloc] init];
    });
    return client;
}

static ADTrueToneClient *ADTrueTone(void) {
    static ADTrueToneClient *client = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!ADLoadCoreBrightness()) { return; }
        Class cls = NSClassFromString(@"CBTrueToneClient");
        if (cls == nil) { return; }
        client = [[cls alloc] init];
    });
    return client;
}

BOOL ADNightShiftSupported(void) {
    if (!ADLoadCoreBrightness()) { return NO; }
    Class cls = NSClassFromString(@"CBBlueLightClient");
    if (cls == nil || ![cls respondsToSelector:@selector(supportsBlueLightReduction)]) {
        return NO;
    }
    return [(Class)cls supportsBlueLightReduction];
}

BOOL ADNightShiftGetStatus(ADNightShiftStatus *status) {
    if (status == NULL) { return NO; }
    memset(status, 0, sizeof(*status));
    ADBlueLightClient *client = ADBlueLight();
    if (![client respondsToSelector:@selector(getBlueLightStatus:)]) { return NO; }
    return [client getBlueLightStatus:status];
}

BOOL ADNightShiftSetEnabled(BOOL enabled) {
    ADBlueLightClient *client = ADBlueLight();
    if (![client respondsToSelector:@selector(setEnabled:)]) { return NO; }
    return [client setEnabled:enabled];
}

BOOL ADNightShiftGetStrength(float *strength) {
    if (strength == NULL) { return NO; }
    *strength = 0;
    ADBlueLightClient *client = ADBlueLight();
    if (![client respondsToSelector:@selector(getStrength:)]) { return NO; }
    return [client getStrength:strength];
}

BOOL ADNightShiftSetStrength(float strength, BOOL commit) {
    ADBlueLightClient *client = ADBlueLight();
    if (![client respondsToSelector:@selector(setStrength:commit:)]) { return NO; }
    return [client setStrength:strength commit:commit];
}

BOOL ADTrueToneSupported(void) {
    ADTrueToneClient *client = ADTrueTone();
    if (![client respondsToSelector:@selector(supported)]) { return NO; }
    if (![client supported]) { return NO; }
    if ([client respondsToSelector:@selector(available)] && ![client available]) { return NO; }
    return YES;
}

BOOL ADTrueToneGetEnabled(BOOL *enabled) {
    if (enabled == NULL) { return NO; }
    *enabled = NO;
    ADTrueToneClient *client = ADTrueTone();
    if (![client respondsToSelector:@selector(enabled)]) { return NO; }
    *enabled = [client enabled];
    return YES;
}

BOOL ADTrueToneSetEnabled(BOOL enabled) {
    ADTrueToneClient *client = ADTrueTone();
    if (![client respondsToSelector:@selector(setEnabled:)]) { return NO; }
    return [client setEnabled:enabled];
}

#pragma mark - OSD

@interface ADOSDManager : NSObject
+ (instancetype)sharedManager;
- (void)showImage:(long long)image
      onDisplayID:(CGDirectDisplayID)displayID
         priority:(unsigned int)priority
    msecUntilFade:(unsigned int)msec
   filledChiclets:(unsigned int)filled
    totalChiclets:(unsigned int)total
           locked:(BOOL)locked;
- (void)showImage:(long long)image
      onDisplayID:(CGDirectDisplayID)displayID
         priority:(unsigned int)priority
    msecUntilFade:(unsigned int)msec;
@end

/// Priority the system HUD itself uses for brightness and volume.
static const unsigned int ADOSDPriority = 0x1F4;
static const unsigned int ADOSDFadeMilliseconds = 1000;

static ADOSDManager *ADOSD(void) {
    static ADOSDManager *manager = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (dlopen("/System/Library/PrivateFrameworks/OSD.framework/OSD",
                   RTLD_LAZY | RTLD_LOCAL) == NULL) {
            return;
        }
        Class cls = NSClassFromString(@"OSDManager");
        if (![cls respondsToSelector:@selector(sharedManager)]) { return; }
        manager = [cls sharedManager];
    });
    return manager;
}

BOOL ADOSDAvailable(void) {
    return [ADOSD() respondsToSelector:@selector
            (showImage:onDisplayID:priority:msecUntilFade:filledChiclets:totalChiclets:locked:)];
}

BOOL ADOSDShowImage(long long image,
                    CGDirectDisplayID displayID,
                    unsigned int filled,
                    unsigned int total) {
    ADOSDManager *manager = ADOSD();
    SEL withChiclets = @selector
        (showImage:onDisplayID:priority:msecUntilFade:filledChiclets:totalChiclets:locked:);
    if (![manager respondsToSelector:withChiclets]) { return NO; }
    [manager showImage:image
           onDisplayID:displayID
              priority:ADOSDPriority
         msecUntilFade:ADOSDFadeMilliseconds
        filledChiclets:filled
         totalChiclets:total
                locked:NO];
    return YES;
}

BOOL ADOSDShowUnavailable(CGDirectDisplayID displayID) {
    ADOSDManager *manager = ADOSD();
    if (![manager respondsToSelector:@selector(showImage:onDisplayID:priority:msecUntilFade:)]) {
        return NO;
    }
    [manager showImage:ADOSDImageNoDisplay
          onDisplayID:displayID
             priority:ADOSDPriority
        msecUntilFade:ADOSDFadeMilliseconds];
    return YES;
}
