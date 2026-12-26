#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@protocol CPPHostBackend <NSObject>
- (int)moveAbsolute:(double)x y:(double)y display:(uint32_t)display;
- (void)moveRelative:(double)x y:(double)y display:(uint32_t)display;
- (void)button:(int)button down:(BOOL)down session:(int)session display:(uint32_t)display;
- (void)key:(int)code down:(BOOL)down;
- (void)scroll:(double)x y:(double)y precise:(BOOL)precise phase:(int)phase momentum:(BOOL)momentum;
- (int)createPad:(void (^)(uint8_t, uint8_t))rumble;
- (BOOL)updatePad:(int)device buttons:(uint16_t)buttons lt:(uint8_t)lt rt:(uint8_t)rt
               lx:(int16_t)lx ly:(int16_t)ly rx:(int16_t)rx ry:(int16_t)ry;
- (BOOL)removePad:(int)device;
@end

FOUNDATION_EXPORT int CPPOpenHostInput(id<CPPHostBackend> backend, BOOL coalesce);
FOUNDATION_EXPORT BOOL CPPHostInputExists(int handle);
FOUNDATION_EXPORT void cpp_host_disconnect_v1(int64_t handle);
NS_ASSUME_NONNULL_END
