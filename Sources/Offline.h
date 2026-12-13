#import <Foundation/Foundation.h>
@interface RWOffline : NSObject
+ (instancetype)bundledModel;
- (instancetype)initWithURL:(NSURL *)url;
- (NSInteger)suggestion:(NSArray<NSString *> *)words context:(NSString *)context traditional:(BOOL)traditional;
@end
