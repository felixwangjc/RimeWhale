#import <Cocoa/Cocoa.h>

@interface RWUpdates : NSObject
+ (void)configure:(id)sender;
+ (void)check:(NSButton *)sender;
+ (NSURL *)latestInDirectory:(NSURL *)directory version:(NSString **)version error:(NSError **)error;
+ (NSURL *)parseManifest:(NSData *)data version:(NSString **)version;
@end
