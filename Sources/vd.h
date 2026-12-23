// CGVirtualDisplay: CoreGraphics classes that make an extra display with no hardware. Private, not in the SDK headers.
// Open-source apps that use the same classes: DeskPad, BetterDisplay. No SIP change, no entitlement.
#import <Cocoa/Cocoa.h>
#import <libproc.h>
#include <zlib.h>

@class CGVirtualDisplay;

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(CGFloat)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (retain, nonatomic) NSArray<CGVirtualDisplayMode *> *modes;
@property (nonatomic) unsigned int hiDPI;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property (retain, nonatomic) dispatch_queue_t queue;
@property (retain, nonatomic) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int vendorID;
@end

@interface CGVirtualDisplay : NSObject
@property (readonly, nonatomic) CGDirectDisplayID displayID;
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

// A layer tree of its own, committed from its own thread, shown inside another one (Hand.swift). Private, not in the SDK headers; Chromium shows its pages this way.
@interface CAContext : NSObject
+ (nullable instancetype)contextWithCGSConnection:(unsigned int)connection options:(nullable NSDictionary *)options;
@property (readonly) unsigned int contextId;
@property (retain, nullable) CALayer *layer;
@end
@interface CALayerHost : CALayer
@property unsigned int contextId;
@end
extern unsigned int CGSMainConnectionID(void);

static inline BOOL chukkiTryObjC(void (^_Nonnull block)(void)) {
    @try {
        block();
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}
