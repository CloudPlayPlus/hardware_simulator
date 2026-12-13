#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <errno.h>
#include <limits.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#ifdef CPP_LOG_AVAILABLE
#import <cpp_log/cpp_log_apple.h>
#else
#define CPPLOGM_WARN(...) do {} while (0)
#endif

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width
                       height:(unsigned int)height
                  refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(nonatomic) unsigned int hiDPI;
@property(nonatomic, retain) NSArray *modes;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property(nonatomic, retain) NSString *name;
@property(nonatomic) unsigned int vendorID;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int serialNum;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) CGPoint whitePoint;
@property(nonatomic) CGPoint redPrimary;
@property(nonatomic) CGPoint greenPrimary;
@property(nonatomic) CGPoint bluePrimary;
@property(nonatomic, copy) void (^terminationHandler)(void *, uintptr_t);
- (void)setDispatchQueue:(dispatch_queue_t)queue;
@end

@interface CGVirtualDisplay : NSObject
@property(readonly, nonatomic) unsigned int displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

static NSSet<NSArray<NSNumber *> *> *g_allowedModes = nil;
static CGVirtualDisplaySettings *g_lastSettings = nil;
static BOOL g_initialSelection = YES;
static _Atomic(sig_atomic_t) g_should_exit = 0;

// 私有回调的两个参数都不使用。proxyGone 时第二个值可能是整数，
// 将其声明为 id 会让 ARC 在进入回调时尝试 retain 非对象地址。
static void installTerminationHandler(CGVirtualDisplayDescriptor *descriptor) {
  descriptor.terminationHandler = ^(__unused void *sender, __unused uintptr_t reason) {
    g_should_exit = 1;
  };
}

static void handleSignal(int signo) {
  (void)signo;
  // 信号处理器不能调用 dispatch_async。由独立的监视队列唤醒主循环。
  g_should_exit = 1;
}

static BOOL parsePositiveInt(const char *text, int *outValue) {
  if (text == NULL || outValue == NULL) return NO;
  char *end = NULL;
  long value = strtol(text, &end, 10);
  if (end == text || *end != '\0' || value <= 0 || value > INT_MAX) {
    return NO;
  }
  *outValue = (int)value;
  return YES;
}

// 普通屏也只提交一个当前目标，目录只决定预留空间。折叠屏另保留允许的三元组。
static BOOL validTarget(int w, int h, int hz) {
  return w >= 640 && w <= 7680 && h >= 480 && h <= 4320 && hz > 0 && hz <= 240;
}

static BOOL readModeCatalog(const char **args, int count, BOOL restricted,
                            int *maxWidth, int *maxHeight) {
  if (count % 3 || (restricted && !count)) return NO;
  NSMutableSet *allowed = [NSMutableSet set];
  for (int i = 0; i < count; i += 3) {
    int w = 0, h = 0, hz = 0;
    if (!parsePositiveInt(args[i], &w) || !parsePositiveInt(args[i+1], &h) ||
        !parsePositiveInt(args[i+2], &hz) || !validTarget(w, h, hz) ||
        (restricted && (w % 2 || h % 2))) {
      if (restricted) return NO;
      continue;
    }
    *maxWidth = MAX(*maxWidth, w);
    *maxHeight = MAX(*maxHeight, h);
    if (restricted) [allowed addObject:@[@(w), @(h), @(hz)]];
  }
  g_allowedModes = restricted ? [allowed copy] : nil;
  return YES;
}

static BOOL allowedTarget(int w, int h, int hz) {
  return validTarget(w, h, hz) && (!g_allowedModes ||
      [g_allowedModes containsObject:@[@(w), @(h), @(hz)]]);
}

static unsigned int productForSerial(int serial) {
  // WindowServer 用 vendor + product 保存偏好。同一槽位跨连接复用身份。
  return 0x5600u + ((unsigned int)serial & 0xffu);
}

static BOOL parentIsAlive(pid_t parentPID) {
  if (parentPID <= 1) return YES;
  return kill(parentPID, 0) == 0 || errno == EPERM;
}

static CGVirtualDisplaySettings *targetModeSettings(int width,
                                                    int height,
                                                    int refreshRate,
                                                    BOOL useHiDPI) {
  int modeWidth = useHiDPI ? width / 2 : width;
  int modeHeight = useHiDPI ? height / 2 : height;
  CGVirtualDisplayMode *mode =
      [[CGVirtualDisplayMode alloc] initWithWidth:(unsigned int)modeWidth
                                           height:(unsigned int)modeHeight
                                      refreshRate:(double)refreshRate];
  if (mode == nil) return nil;

  CGVirtualDisplaySettings *settings =
      [[CGVirtualDisplaySettings alloc] init];
  settings.hiDPI = useHiDPI ? 1 : 0;
  settings.modes = @[ mode ];
  return settings;
}

static BOOL matchesTargetMode(CGDisplayModeRef mode, int width, int height,
                              BOOL useHiDPI, int refreshRate) {
  return CGDisplayModeIsUsableForDesktopGUI(mode) &&
         (int)CGDisplayModeGetWidth(mode) == (useHiDPI ? width / 2 : width) &&
         (int)CGDisplayModeGetHeight(mode) == (useHiDPI ? height / 2 : height) &&
         (int)CGDisplayModeGetPixelWidth(mode) == width &&
         (int)CGDisplayModeGetPixelHeight(mode) == height &&
         (!refreshRate || fabs(CGDisplayModeGetRefreshRate(mode) - refreshRate) < 0.01);
}

static BOOL displayHasTargetMode(CGDirectDisplayID displayID, int width,
                                 int height, BOOL useHiDPI, int refreshRate) {
  CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displayID);
  if (mode == NULL) return NO;
  BOOL matches = matchesTargetMode(mode, width, height, useHiDPI, refreshRate);
  CGDisplayModeRelease(mode);
  return matches;
}

// 接管 selected 引用；调用返回前不能确认 mode 或开始下一次 applySettings。
static BOOL waitForModeSelection(CGDirectDisplayID displayID,
                                 CGDisplayModeRef selected,
                                 dispatch_time_t deadline) {
  dispatch_semaphore_t completed = dispatch_semaphore_create(0);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    (void)CGDisplaySetDisplayMode(displayID, selected, NULL);
    CFRelease(selected);
    dispatch_semaphore_signal(completed);
  });
  if (dispatch_semaphore_wait(completed, deadline) == 0) return YES;

  // 无法取消阻塞的 CoreGraphics 调用。退出持有显示器的进程，防止旧请求
  // 在 1× 回退或后续 SET 成功后覆盖 mode；父进程回收，不重建。
  g_should_exit = 1;
  return NO;
}

static BOOL selectTargetMode(CGDirectDisplayID displayID,
                             int width,
                             int height,
                             BOOL useHiDPI, int refreshRate,
                             BOOL waitForPublication, NSTimeInterval end) {
  if (displayHasTargetMode(displayID, width, height, useHiDPI, refreshRate)) return YES;
  NSDictionary *options =
      @{(NSString *)kCGDisplayShowDuplicateLowResolutionModes : @YES};
  CGDisplayModeRef selected = NULL;
  for (int attempt = 0; attempt < (waitForPublication ? 20 : 1) && !selected; attempt++) {
    if (g_should_exit || NSProcessInfo.processInfo.systemUptime >= end) return NO;
    CFArrayRef modes = CGDisplayCopyAllDisplayModes(
        displayID, (__bridge CFDictionaryRef)options);
    if (modes != NULL) {
      CFIndex count = CFArrayGetCount(modes);
      for (CFIndex i = 0; i < count; i++) {
        CGDisplayModeRef mode =
            (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
        if (matchesTargetMode(mode, width, height, useHiDPI, refreshRate)) {
          selected = (CGDisplayModeRef)CFRetain(mode);
          break;
        }
      }
      CFRelease(modes);
    }
    if (selected == NULL && waitForPublication) usleep(50000);
  }
  if (selected == NULL) return NO;

  NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
  NSTimeInterval deadline = MIN(now + 2.0, end);
  if (g_should_exit || deadline - now < 0.1) {
    CFRelease(selected);
    return NO;
  }
  if (!waitForModeSelection(displayID, selected, dispatch_time(
          DISPATCH_TIME_NOW, (int64_t)((deadline - now) * NSEC_PER_SEC)))) {
    return NO;
  }
  // 返回值可能为 1001，但 WindowServer 仍会异步完成切换；核验实际 mode。
  while (!g_should_exit && NSProcessInfo.processInfo.systemUptime < deadline) {
    if (displayHasTargetMode(displayID, width, height, useHiDPI, refreshRate)) return YES;
    usleep(50000);
  }
  return displayHasTargetMode(displayID, width, height, useHiDPI, refreshRate);
}

// 初次 SET 只核验已提交的目标。换方向时先查现有桌面模式，缺失时
// 在同一对象上单独发布目标；系统可能先落在 1×，等 2× 发布再选择。
static BOOL applyTargetMode(CGVirtualDisplay *display, int width, int height, int hz) {
  if (display == nil || g_should_exit || !allowedTarget(width, height, hz)) return NO;
  CGDirectDisplayID uid = display.displayID;
  BOOL even = width % 2 == 0 && height % 2 == 0;
  CGVirtualDisplaySettings *previous = g_lastSettings;
  CGDisplayModeRef original = CGDisplayCopyDisplayMode(uid);
  BOOL applied = NO;
  BOOL initial = g_initialSelection;
  g_initialSelection = NO;
  // 两个缩放候选共享预算，给回滚和管道回复留余量。
  NSTimeInterval end = NSProcessInfo.processInfo.systemUptime + (initial ? 5.0 : 3.5);
  int first = even && (!initial || previous.hiDPI) ? 0 : 1;
  for (int attempt = first; attempt < 2 && !g_should_exit; attempt++) {
    BOOL retina = attempt == 0;
    BOOL published = initial && (BOOL)previous.hiDPI == retina;
    if (selectTargetMode(uid, width, height, retina, hz, published, end)) {
      applied = YES;
      break;
    }
    if (g_should_exit || NSProcessInfo.processInfo.systemUptime >= end) break;
    if (published) continue;
    CGVirtualDisplaySettings *next = targetModeSettings(width, height, hz, retina);
    if (!next) continue;
    if (![display applySettings:next]) continue;
    g_lastSettings = next;
    if (selectTargetMode(uid, width, height, retina, hz, YES, end)) {
      applied = YES;
      break;
    }
  }
  if (!initial && !applied && !g_should_exit && previous && previous != g_lastSettings) {
    // 最多回滚一次。不要重用已被 WindowServer 替换的 CGDisplayMode 引用。
    if ([display applySettings:previous]) {
      g_lastSettings = previous;
      if (original && CGDisplayModeIsUsableForDesktopGUI(original)) {
        int w = (int)CGDisplayModeGetPixelWidth(original);
        int h = (int)CGDisplayModeGetPixelHeight(original);
        BOOL retina = (int)CGDisplayModeGetWidth(original) * 2 == w;
        (void)selectTargetMode(uid, w, h, retina,
                               (int)lround(CGDisplayModeGetRefreshRate(original)),
                               YES, NSProcessInfo.processInfo.systemUptime + 1.0);
      }
    }
  }
  if (original) CGDisplayModeRelease(original);
  return applied;
}

static void handleCommandLine(CGVirtualDisplay *display, NSString *line) {
  NSArray<NSString *> *rawParts =
      [line componentsSeparatedByCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
  NSMutableArray<NSString *> *parts = [NSMutableArray array];
  for (NSString *part in rawParts) {
    if (part.length > 0) [parts addObject:part];
  }

  int width = 0;
  int height = 0;
  int refreshRate = 0;
  BOOL valid = parts.count == 4 && [parts[0] isEqualToString:@"SET"] &&
               parsePositiveInt([parts[1] UTF8String], &width) &&
               parsePositiveInt([parts[2] UTF8String], &height) &&
               parsePositiveInt([parts[3] UTF8String], &refreshRate);
  BOOL applied = valid && applyTargetMode(display, width, height, refreshRate);
  if (applied) {
    fprintf(stdout, "OK %u\n", display.displayID);
  } else {
    fprintf(stdout, "ERR\n");
  }
  fflush(stdout);
}

static void forceExtended(CGDirectDisplayID displayID) {
  CGDisplayConfigRef config = NULL;
  if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess ||
      config == NULL) {
    return;
  }
  CGConfigureDisplayMirrorOfDisplay(config, displayID, kCGNullDirectDisplay);
  CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly);

  config = NULL;
  if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess ||
      config == NULL) {
    return;
  }
  CGDirectDisplayID mainDisplay = CGMainDisplayID();
  CGRect mainBounds = CGDisplayBounds(mainDisplay);
  CGConfigureDisplayOrigin(config,
                           displayID,
                           (int32_t)CGRectGetMaxX(mainBounds),
                           0);
  CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly);
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc < 5 || NSClassFromString(@"CGVirtualDisplay") == Nil) {
      fprintf(stdout, "0\n");
      fflush(stdout);
      return 1;
    }

    int width = 0;
    int height = 0;
    int refreshRate = 0;
    int parentPIDInt = 0;
    int serialNum = 0x43505601;
    if (!parsePositiveInt(argv[1], &width) ||
        !parsePositiveInt(argv[2], &height) ||
        !parsePositiveInt(argv[3], &refreshRate) ||
        !parsePositiveInt(argv[4], &parentPIDInt)) {
      fprintf(stdout, "0\n");
      fflush(stdout);
      return 1;
    }
    if (argc >= 6 && !parsePositiveInt(argv[5], &serialNum)) {
      fprintf(stdout, "0\n");
      fflush(stdout);
      return 1;
    }

    int maxWidth = width, maxHeight = height;
    BOOL restricted = argc > 6 && strcmp(argv[6], "--retain-modes") == 0;
    int first = restricted ? 7 : MIN(argc, 6);
    if (!readModeCatalog(argv + first, argc - first, restricted, &maxWidth, &maxHeight) ||
        !allowedTarget(width, height, refreshRate)) return 1;
    NSApplication *app = [NSApplication sharedApplication];
    [app setActivationPolicy:NSApplicationActivationPolicyProhibited];
    signal(SIGTERM, handleSignal);
    signal(SIGINT, handleSignal);
    signal(SIGHUP, handleSignal);
    signal(SIGPIPE, SIG_IGN);

    __attribute__((objc_precise_lifetime)) CGVirtualDisplayDescriptor *descriptor =
        [[CGVirtualDisplayDescriptor alloc] init];
    descriptor.name = @"CloudPlayPlus Virtual Display";
    descriptor.vendorID = 0x4350;
    descriptor.productID = productForSerial(serialNum);
    descriptor.serialNum = (unsigned int)serialNum;
    // 上限可能被系统选作初始分辨率，发布后必须显式选中并验证实际目标。
    descriptor.maxPixelsWide = (unsigned int)maxWidth;
    descriptor.maxPixelsHigh = (unsigned int)maxHeight;
    // Match the declared physical size to Retina density. A fixed 27-inch
    // descriptor makes 2448x1848 look like a low-DPI panel and macOS prefers
    // its 1x mode even when hiDPI is enabled.
    double targetPPI = (width % 2 == 0 && height % 2 == 0) ? 220.0 : 110.0;
    descriptor.sizeInMillimeters =
        CGSizeMake(width * 25.4 / targetPPI, height * 25.4 / targetPPI);
    descriptor.whitePoint = CGPointMake(0.3127, 0.3290);
    descriptor.redPrimary = CGPointMake(0.64, 0.33);
    descriptor.greenPrimary = CGPointMake(0.30, 0.60);
    descriptor.bluePrimary = CGPointMake(0.15, 0.06);
    [descriptor setDispatchQueue:dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,
                                                           0)];
    installTerminationHandler(descriptor);

    CGVirtualDisplaySettings *initialSettings =
        targetModeSettings(width, height, refreshRate,
                           width % 2 == 0 && height % 2 == 0);
    __block CGVirtualDisplay *display = nil;
    __block BOOL settingsApplied = NO;
    dispatch_semaphore_t created = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      display = [[CGVirtualDisplay alloc] initWithDescriptor:descriptor];
      if (display != nil) {
        settingsApplied = initialSettings != nil && [display applySettings:initialSettings];
        if (!settingsApplied && initialSettings.hiDPI) {
          CGVirtualDisplaySettings *fallback =
              targetModeSettings(width, height, refreshRate, NO);
          settingsApplied = fallback != nil && [display applySettings:fallback];
          if (settingsApplied) g_lastSettings = fallback;
        }
      }
      dispatch_semaphore_signal(created);
    });

    if (dispatch_semaphore_wait(created,
                                dispatch_time(DISPATCH_TIME_NOW,
                                              8LL * NSEC_PER_SEC)) != 0) {
      CPPLOGM_WARN("VIRTUAL_DISPLAY", @"Create timed out");
      fprintf(stdout, "0\n");
      fflush(stdout);
      return 1;
    }

    if (display == nil || !settingsApplied || display.displayID == 0) {
      CPPLOGM_WARN("VIRTUAL_DISPLAY", @"Create failed (applied=%d)", settingsApplied);
      fprintf(stdout, "0\n");
      fflush(stdout);
      return 1;
    }

    if (!g_lastSettings) g_lastSettings = initialSettings;
    CGDirectDisplayID displayID = display.displayID;

    // 初始 ID 仅表示对象已分配。主进程等待发布后发送首次 SET，
    // 由命令处理统一选择缩放并核验；避免后台选择与后续 SET 并发修改 mode。
    fprintf(stdout, "%u\n", displayID);
    fflush(stdout);

    // WindowServer 发布新模式时，主循环需要处理 CoreGraphics 的变更通知。
    // 解除镜像和 SET 仍串行执行，等待模式生效时不阻塞主循环。
    dispatch_queue_t commands =
        dispatch_queue_create("com.cloudplayplus.vd.commands", DISPATCH_QUEUE_SERIAL);
    dispatch_async(commands, ^{
      if (!g_should_exit && CGDisplayIsInMirrorSet(displayID)) forceExtended(displayID);
    });

    NSFileHandle *inputHandle = [NSFileHandle fileHandleWithStandardInput];
    __block NSMutableData *inputBuffer = [NSMutableData data];
    inputHandle.readabilityHandler = ^(NSFileHandle *handle) {
      NSData *chunk = handle.availableData;
      dispatch_async(commands, ^{
        if (chunk.length == 0) {
          g_should_exit = 1;
          return;
        }
        [inputBuffer appendData:chunk];
        while (!g_should_exit) {
          const void *bytes = inputBuffer.bytes;
          const void *newline = memchr(bytes, '\n', inputBuffer.length);
          if (newline == NULL) break;
          NSUInteger lineLength =
              (const uint8_t *)newline - (const uint8_t *)bytes;
          NSData *lineData = [inputBuffer subdataWithRange:NSMakeRange(0, lineLength)];
          [inputBuffer replaceBytesInRange:NSMakeRange(0, lineLength + 1)
                                 withBytes:NULL
                                    length:0];
          NSString *line = [[NSString alloc] initWithData:lineData
                                                 encoding:NSUTF8StringEncoding];
          if (line != nil) handleCommandLine(display, line);
        }
      });
    };

    pid_t parentPID = (pid_t)parentPIDInt;
    dispatch_source_t timer = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW,
                              NSEC_PER_MSEC * 200, NSEC_PER_MSEC * 50);
    dispatch_source_set_event_handler(timer, ^{
      // 父进程异常退出时即使主线程卡在私有 API 里，也不能留下孤儿屏。
      if (!parentIsAlive(parentPID)) _exit(0);
      if (g_should_exit) {
        dispatch_async(dispatch_get_main_queue(), ^{
          [NSApp stop:nil];
          // stop: 在下一次事件后返回，无窗口的 helper 需主动唤醒。
          NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                             location:NSZeroPoint modifierFlags:0
                                            timestamp:0 windowNumber:0 context:nil
                                              subtype:0 data1:0 data2:0];
          [NSApp postEvent:wake atStart:YES];
        });
      }
    });
    dispatch_resume(timer);

    if (!g_should_exit) [app run];

    dispatch_source_cancel(timer);
    inputHandle.readabilityHandler = nil;
    return 0;
  }
}
