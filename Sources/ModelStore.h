#import <Foundation/Foundation.h>

// Only the settings helper and installer may write to the shared model directory.
@interface RWModelStore : NSObject
+ (NSURL *)pgDirectory;
+ (long long)managedBytes:(NSString *)key;
+ (NSError *)removeModel:(NSString *)key defaults:(NSUserDefaults *)defaults;
+ (NSURL *)installed:(NSString *)key;
+ (NSString *)title:(NSString *)title key:(NSString *)key;
+ (BOOL)prepareWithProgress:(NSString *)key;
+ (int)installPack:(NSString *)folder;
+ (int)migrateFrom:(NSString *)resources;
+ (int)fetch:(NSString *)key;
@end
