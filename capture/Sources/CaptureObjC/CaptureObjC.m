#import "CaptureObjC.h"

#if !__has_feature(objc_arc)
#error "CaptureObjC needs ARC"
#endif

NSErrorDomain const CCTapErrorDomain = @"com.transcribeer.capture.tap";

NSError *_Nullable CCInstallTap(
    AVAudioNode *node,
    AVAudioNodeBus bus,
    AVAudioFrameCount bufferSize,
    AVAudioFormat *_Nullable format,
    AVAudioNodeTapBlock block
) {
    // The @try wraps the Objective-C call itself: an exception that unwinds
    // through Swift frames is undefined behaviour and aborts the app.
    @try {
        [node installTapOnBus:bus bufferSize:bufferSize format:format block:block];
        return nil;
    } @catch (NSException *exception) {
        NSString *reason = exception.reason ?: exception.name;
        return [NSError errorWithDomain:CCTapErrorDomain
                                   code:1
                               userInfo:@{
                                   NSLocalizedDescriptionKey: reason,
                                   @"exceptionName": exception.name,
                               }];
    }
}
