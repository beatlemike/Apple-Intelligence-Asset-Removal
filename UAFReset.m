// UAFReset
//
// Asks Apple's asset service to reset (remove) Apple Intelligence model sets.
// Usage: UAFReset <asset set> [asset set ...]
// Prints "<set>: ok" or "<set>: <error>" per set, exits 1 if any failed.
//
// Reset call based on RemoveMacAI's UAF.m (MIT License, Copyright (c) 2026 omlahore)

#import <Foundation/Foundation.h>
#import <dlfcn.h>

// The service's operation method (declared so the compiler builds the right block)
@protocol UAFOperation
- (oneway void)operationWithConfig:(NSDictionary *)configuration
                        completion:(void (^)(NSError *))completion;
@end

// Private class method on UAFXPCProxyServiceInterface
@interface NSObject (UAFPrivate)
+ (NSXPCInterface *)defaultInterface;
@end

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    // Need at least one asset set name
    if (argc < 2) {
      fprintf(stderr, "usage: UAFReset <asset set> [asset set ...]\n");
      return 2;
    }

    // Load Apple's asset framework and find the service interface
    dlopen("/System/Library/PrivateFrameworks/UnifiedAssetFramework.framework/UnifiedAssetFramework", RTLD_NOW);
    Class iface = NSClassFromString(@"UAFXPCProxyServiceInterface");
    if (![iface respondsToSelector:@selector(defaultInterface)]) {
      printf("asset service interface unavailable\n");
      return 1;
    }

    // Reset each set one at a time so one failure doesn't stop the rest
    int failures = 0;
    for (int i = 1; i < argc; i++) {
      NSString *set = @(argv[i]);

      NSXPCConnection *conn = [[NSXPCConnection alloc] initWithMachServiceName:@"com.apple.siri.uaf.subscription.service" options:0];
      conn.remoteObjectInterface = [iface defaultInterface];
      [conn resume];

      dispatch_semaphore_t done = dispatch_semaphore_create(0);
      __block NSError *failure = nil;

      id proxy = [conn remoteObjectProxyWithErrorHandler:^(NSError *e) {
        failure = e;
        dispatch_semaphore_signal(done);
      }];
      [proxy operationWithConfig:@{ @"Operation" : @"ResetAssetSets", @"AssetSets" : @[ set ] }
                      completion:^(NSError *e) {
                        failure = e;
                        dispatch_semaphore_signal(done);
                      }];

      // Wait up to 120 seconds for the service to answer
      if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC)) != 0) {
        printf("%s: no answer in 120 seconds\n", argv[i]);
        failures++;
      } else if (failure) {
        printf("%s: %s %ld: %s\n", argv[i], failure.domain.UTF8String, (long)failure.code, failure.localizedDescription.UTF8String);
        failures++;
      } else {
        printf("%s: ok\n", argv[i]);
      }

      [conn invalidate];
    }

    return failures ? 1 : 0;
  }
}
