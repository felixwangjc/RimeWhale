#import <Foundation/Foundation.h>
@interface RWOffline : NSObject
+ (instancetype)installedModel;
+ (void)releaseIfRemoved;
- (instancetype)initWithURL:(NSURL *)url;
- (NSInteger)suggestion:(NSArray<NSString *> *)words context:(NSString *)context traditional:(BOOL)traditional;
- (NSInteger)suggestion:(NSArray<NSString *> *)words context:(NSString *)context traditional:(BOOL)traditional prediction:(NSInteger *)prediction;
@end
