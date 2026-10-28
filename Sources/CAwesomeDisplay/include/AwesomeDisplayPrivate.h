//
//  AwesomeDisplayPrivate.h
//
//  Declarations for Apple APIs that ship in the OS but have no public header.
//  Nothing here is implemented by us: these are interface descriptions so the
//  Swift side can talk to classes and structs that already exist at runtime.
//
//  Two different mechanisms live in this file:
//
//    * Objective-C classes (CGVirtualDisplay and friends) are declared as
//      @interface. They are exported by CoreGraphics, so the linker resolves
//      them like any other class. `ADPrivateClassesAvailable()` checks at
//      runtime whether they are still there before we touch them.
//
//    * C structs (CGSDisplayModeDescription) are layout descriptions only.
//      The functions that consume them are resolved with dlsym on the Swift
//      side, so a removed symbol degrades to "unavailable" instead of
//      refusing to launch.
//

#ifndef AWESOME_DISPLAY_PRIVATE_H
#define AWESOME_DISPLAY_PRIVATE_H

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - CoreGraphics virtual displays

/// One entry in a virtual display's mode list.
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width
                       height:(NSUInteger)height
                  refreshRate:(double)refreshRate;
@property(readonly) NSUInteger width;
@property(readonly) NSUInteger height;
@property(readonly) double refreshRate;
@end

/// The immutable identity of a virtual display: how macOS sees it in the
/// display list, and how large it is allowed to get.
@interface CGVirtualDisplayDescriptor : NSObject
/// Queue the termination handler is delivered on. Must be set before use.
@property(nullable, retain) dispatch_queue_t queue;
@property(nullable, copy) NSString *name;
/// Physical panel size. macOS divides pixels by this to decide the DPI, which
/// is what makes a display eligible for HiDPI backing scale.
@property CGSize sizeInMillimeters;
@property uint32_t maxPixelsWide;
@property uint32_t maxPixelsHigh;
@property uint32_t serialNum;
@property uint32_t productID;
@property uint32_t vendorID;
/// Called when the display goes away (e.g. the owning object was released).
@property(nullable, copy) void (^terminationHandler)(id _Nullable arg1, id _Nullable arg2);
@end

/// The mutable part of a virtual display: its mode list and HiDPI switch.
@interface CGVirtualDisplaySettings : NSObject
@property(nullable, retain) NSArray<CGVirtualDisplayMode *> *modes;
/// 1 enables a 2x backing store for every mode in `modes`.
@property uint32_t hiDPI;
@property uint32_t rotation;
@end

/// A live virtual display. Releasing this object disconnects the screen, so
/// hold a strong reference for as long as the display should exist.
@interface CGVirtualDisplay : NSObject
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property(readonly) CGDirectDisplayID displayID;
@property(readonly) uint32_t vendorID;
@property(readonly) uint32_t productID;
@property(readonly) uint32_t serialNum;
@property(readonly) CGSize sizeInMillimeters;
@property(readonly) uint32_t maxPixelsWide;
@property(readonly) uint32_t maxPixelsHigh;
@property(readonly) uint32_t hiDPI;
@property(nullable, readonly) NSArray<CGVirtualDisplayMode *> *modes;
@end

/// YES when every CGVirtualDisplay class we need is present in this macOS
/// build. Checked through the runtime, so it is safe on an OS that dropped
/// them.
extern BOOL ADPrivateClassesAvailable(void);

#pragma mark - SkyLight display modes

/// Layout of the buffer `CGSGetDisplayModeDescriptionOfLength` fills in.
///
/// This is the all-modes list, including resolutions the public
/// `CGDisplayCopyAllDisplayModes` never returns. The layout was recovered by
/// dumping the buffer and cross-checking every field against the public API on
/// macOS 26: `flags` matches `CGDisplayModeGetIOFlags`, `modeNumber` matches
/// `CGDisplayModeGetIODisplayModeID`, and `width`/`height`/`refreshRate` match
/// their `CGDisplayModeGet*` counterparts.
///
/// The function writes exactly `sizeof(ADDisplayModeDescription)` bytes and
/// validates the length argument against its own idea of the size, so the
/// padding fields have to stay even though we never read them.
/// `ADDisplayModeDescriptionIsSane` re-checks the layout at runtime.
typedef struct {
    uint32_t modeNumber;  ///< IODisplayModeID; what CGSConfigureDisplayMode wants
    uint32_t flags;       ///< kDisplayMode*Flag bits from IOGraphicsTypes.h
    uint32_t width;       ///< logical width in points
    uint32_t height;      ///< logical height in points
    uint32_t depth;       ///< depth index, not bits
    uint32_t bytesPerRow;
    uint32_t bitsPerPixel;
    uint32_t bitsPerSample;
    uint32_t samplesPerPixel;
    uint32_t refreshRate;  ///< whole Hz
    uint32_t dpiHorizontal;
    uint32_t dpiVertical;
    uint32_t pixelEncoding[8];  ///< FourCC strings such as '--------BGRA'
    uint32_t reserved[26];
    uint32_t structSize;  ///< the struct echoes its own size here
    uint32_t reserved2;
    /// The same bits as `flags`, but with kDisplayModeSafeFlag forced on. The
    /// window server appears to use it as the "would run this" view; we keep
    /// it only as a layout anchor.
    uint32_t flagsWithSafe;
    uint32_t modeNumberEcho;  ///< exact copy of `modeNumber`
    uint32_t pixelWidth;      ///< backing store width; 2x `width` on a HiDPI mode
    uint32_t pixelHeight;     ///< backing store height
    float density;            ///< backing scale factor: 1.0 native, 2.0 HiDPI
} ADDisplayModeDescription;

/// The size the window server agrees on. A mismatch means the layout above has
/// drifted and every field after it would be garbage.
#define AD_DISPLAY_MODE_DESCRIPTION_SIZE 212

/// Re-checks the recovered layout against what the window server just wrote:
/// the struct's own size field, and the two echoed fields at the tail. Cheap
/// enough to call before trusting a mode list.
extern BOOL ADDisplayModeDescriptionIsSane(const ADDisplayModeDescription *description);

#pragma mark - OSD

//
// `OSDManager` is the system brightness/volume HUD. Like CoreBrightness it
// lives in an unlinked private framework, so it is reached by name and wrapped
// in C here.
//

/// NO when OSD.framework or `OSDManager` is not present. Draws nothing.
extern BOOL ADOSDAvailable(void);

/// Draw the system HUD on `displayID`.
///
/// `filled`/`total` draw the segmented bar; pass 0 for `total` to show the
/// image alone. Returns NO when OSD.framework is unavailable.
extern BOOL ADOSDShowImage(long long image,
                           CGDirectDisplayID displayID,
                           unsigned int filled,
                           unsigned int total);

/// Draw the "no DDC control" slashed-display glyph.
extern BOOL ADOSDShowUnavailable(CGDirectDisplayID displayID);

/// Image identifiers accepted by `showImage:`.
typedef NS_ENUM(long long, ADOSDImage) {
    ADOSDImageBrightness = 1,
    ADOSDImageVolume = 3,
    ADOSDImageMuted = 4,
    ADOSDImageNoDisplay = 21,
    ADOSDImageContrast = 23,
};

#pragma mark - CoreBrightness

//
// Night Shift and True Tone live in CoreBrightness, which is not linked into
// this process. The classes are therefore reached by name through the runtime
// and the calls are wrapped in plain C below, so nothing here creates a
// link-time dependency on a private class symbol.
//

/// Night Shift state. Zero-initialise before passing in; only the first two
/// fields are read back.
typedef struct {
    BOOL active;   ///< currently tinting the screen
    BOOL enabled;  ///< switched on (may be inactive if outside its schedule)
    uint8_t reserved[62];
} ADNightShiftStatus;

/// NO when this Mac cannot do Night Shift at all.
extern BOOL ADNightShiftSupported(void);
extern BOOL ADNightShiftGetStatus(ADNightShiftStatus *status);
extern BOOL ADNightShiftSetEnabled(BOOL enabled);
/// Warmth from 0 (none) to 1 (maximum). `commit` writes it through to the
/// stored preference rather than previewing.
extern BOOL ADNightShiftGetStrength(float *strength);
extern BOOL ADNightShiftSetStrength(float strength, BOOL commit);

extern BOOL ADTrueToneSupported(void);
extern BOOL ADTrueToneGetEnabled(BOOL *enabled);
extern BOOL ADTrueToneSetEnabled(BOOL enabled);

NS_ASSUME_NONNULL_END

#endif /* AWESOME_DISPLAY_PRIVATE_H */
