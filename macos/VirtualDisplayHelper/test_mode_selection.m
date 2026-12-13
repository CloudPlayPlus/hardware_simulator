// 模拟 CoreGraphics 调用持续阻塞，验证回退前已结束旧请求或退出 helper。
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <assert.h>

static dispatch_semaphore_t allowSelection;
static dispatch_semaphore_t selectionReturned;
static BOOL blockSelection = NO;
static BOOL currentModeUsable = NO;
static size_t pixelsWide = 1848, pixelsHigh = 992, density = 2;
static int submissions = 0;
static BOOL rejectRetina = NO, rejectAll = NO;

static CGDisplayModeRef testCopyDisplayMode(CGDirectDisplayID displayID) {
  (void)displayID;
  return (CGDisplayModeRef)CFRetain(CFSTR("current mode"));
}
static size_t testModeWidth(CGDisplayModeRef mode) { (void)mode; return pixelsWide / density; }
static size_t testModeHeight(CGDisplayModeRef mode) { (void)mode; return pixelsHigh / density; }
static size_t testPixelWidth(CGDisplayModeRef mode) { (void)mode; return pixelsWide; }
static size_t testPixelHeight(CGDisplayModeRef mode) { (void)mode; return pixelsHigh; }
static bool testModeUsable(CGDisplayModeRef mode) { (void)mode; return currentModeUsable; }
static double testRefreshRate(CGDisplayModeRef mode) { (void)mode; return 60; }
static void testModeRelease(CGDisplayModeRef mode) { CFRelease(mode); }

static CGError testSetDisplayMode(CGDirectDisplayID displayID,
                                  CGDisplayModeRef mode,
                                  CFDictionaryRef options) {
  (void)displayID;
  (void)mode;
  (void)options;
  if (blockSelection) {
    dispatch_semaphore_wait(allowSelection, DISPATCH_TIME_FOREVER);
  }
  dispatch_semaphore_signal(selectionReturned);
  return kCGErrorIllegalArgument;
}

static CFArrayRef testCopyAllModes(CGDirectDisplayID displayID, CFDictionaryRef options) {
  (void)displayID;
  (void)options;
  return NULL;
}

// 替换所有私有类，连 mode 和 settings 也不实例化系统对象。
#define CGVirtualDisplay FakeDisplay
#define CGVirtualDisplayMode FakeMode
#define CGVirtualDisplayDescriptor FakeDescriptor
#define CGVirtualDisplaySettings FakeSettings
#define CGDisplayCopyAllDisplayModes testCopyAllModes
#define CGDisplaySetDisplayMode testSetDisplayMode
#define CGDisplayCopyDisplayMode testCopyDisplayMode
#define CGDisplayModeGetWidth testModeWidth
#define CGDisplayModeGetHeight testModeHeight
#define CGDisplayModeGetPixelWidth testPixelWidth
#define CGDisplayModeGetPixelHeight testPixelHeight
#define CGDisplayModeIsUsableForDesktopGUI testModeUsable
#define CGDisplayModeGetRefreshRate testRefreshRate
#define CGDisplayModeRelease testModeRelease
#define main virtualDisplayHelperMain
#import "CloudPlayPlusVirtualDisplayHelper.m"
#undef main
#undef CGDisplaySetDisplayMode

@implementation FakeDescriptor
- (void)setDispatchQueue:(dispatch_queue_t)queue { (void)queue; }
@end
@implementation FakeSettings
@end
@implementation FakeMode {
  unsigned int _w, _h;
}
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height
                  refreshRate:(double)refreshRate {
  self = [super init];
  _w = width;
  _h = height;
  (void)refreshRate;
  return self;
}
- (void)publish:(size_t)scale {
  pixelsWide = _w * scale;
  pixelsHigh = _h * scale;
  density = scale;
}
@end
@implementation FakeDisplay
- (instancetype)initWithDescriptor:(FakeDescriptor *)descriptor {
  (void)descriptor;
  return [super init];
}
- (unsigned int)displayID { return 7; }
- (BOOL)applySettings:(FakeSettings *)settings {
  assert(settings.modes.count == 1);
  submissions++;
  if (rejectAll || (rejectRetina && settings.hiDPI)) return NO;
  [(FakeMode *)settings.modes.firstObject publish:settings.hiDPI ? 2 : 1];
  currentModeUsable = YES;
  return YES;
}
@end

int main(void) {
  @autoreleasepool {
    // macOS 26.7.2 的 proxyGone 路径传过 0x114，不能按 Objective-C 对象持有。
    FakeDescriptor *descriptor = [FakeDescriptor new];
    installTerminationHandler(descriptor);
    descriptor.terminationHandler(NULL, 0x114);
    assert(g_should_exit);
    g_should_exit = 0;

    // 尺寸匹配但不可用于桌面的当前模式，不能被快速路径接受。
    assert(!displayHasTargetMode(1, 1848, 992, YES, 60));
    currentModeUsable = YES;
    assert(displayHasTargetMode(1, 1848, 992, YES, 60));
    assert(!displayHasTargetMode(1, 1848, 992, NO, 60));
    assert(!displayHasTargetMode(1, 1848, 992, YES, 120));

    // 候选仅用于授权与预留，不能让任意 SET 扩大模式集合。
    int w = 1398, h = 2034;
    const char *args[] = {"1398", "2034", "60", "2176", "1812", "60",
                          "1812", "2176", "60", "2034", "1398", "60", "1812", "1022", "60"};
    assert(readModeCatalog(args, 15, YES, &w, &h));
    assert(w == 2176 && h == 2176);
    assert(allowedTarget(1398, 2034, 60));
    assert(allowedTarget(1812, 1022, 60));
    assert(!allowedTarget(1398, 2034, 120));
    assert(!allowedTarget(904, 2316, 60));
    FakeDisplay *display = [[FakeDisplay alloc] initWithDescriptor:nil];
    g_lastSettings = targetModeSettings(1398, 2034, 60, YES);
    assert([display applySettings:g_lastSettings]);
    assert(applyTargetMode(display, 1398, 2034, 60));
    assert(submissions == 1);
    assert(!applyTargetMode(display, 904, 2316, 60));
    assert(!applyTargetMode(display, 1398, 2034, 120));
    assert(submissions == 1);
    assert(applyTargetMode(display, 2176, 1812, 60));
    assert(submissions == 2 && display.displayID == 7);
    rejectRetina = YES;
    assert(applyTargetMode(display, 1812, 1022, 60));
    assert(density == 1 && pixelsHigh == 1022);
    rejectRetina = NO;
    assert(applyTargetMode(display, 1398, 2034, 60));
    assert(density == 2 && pixelsWide == 1398);
    rejectAll = YES;
    assert(!applyTargetMode(display, 2034, 1398, 60));
    assert(pixelsWide == 1398 && display.displayID == 7);
    assert(!readModeCatalog(args, 14, YES, &w, &h));
    assert(readModeCatalog(args, 15, NO, &w, &h));
    assert(allowedTarget(1920, 1080, 120));
    assert(!allowedTarget(8000, 4320, 60));
    assert(!allowedTarget(1920, 1080, 0));
    assert(productForSerial(0x43505601) != productForSerial(0x43505602));
    rejectAll = NO;
    assert(applyTargetMode(display, 1920, 1080, 60));
    assert(display.displayID == 7 && pixelsWide == 1920);

    allowSelection = dispatch_semaphore_create(0);
    selectionReturned = dispatch_semaphore_create(0);
    // fake setter 不访问 mode 内容；生产函数接管这一份引用。
    CGDisplayModeRef marker = (CGDisplayModeRef)CFRetain(CFSTR("test mode"));
    assert(waitForModeSelection(1, marker, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)));
    assert(g_should_exit == 0);
    assert(dispatch_semaphore_wait(selectionReturned, DISPATCH_TIME_NOW) == 0);

    blockSelection = YES;
    marker = (CGDisplayModeRef)CFRetain(CFSTR("blocked mode"));
    assert(!waitForModeSelection(1, marker, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC)));
    assert(g_should_exit != 0);
    assert(dispatch_semaphore_wait(selectionReturned, DISPATCH_TIME_NOW) != 0);
    // 测试释放阻塞调用；真实 helper 此时退出，不再应用回退或处理后续命令。
    dispatch_semaphore_signal(allowSelection);
    assert(dispatch_semaphore_wait(selectionReturned, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) == 0);
    puts("PASS: mode selection completes before fallback, or helper exits on timeout");
  }
  return 0;
}
