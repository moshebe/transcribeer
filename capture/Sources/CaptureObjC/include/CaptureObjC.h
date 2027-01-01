#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Error domain for a tap that AVFoundation refused with an exception.
FOUNDATION_EXPORT NSErrorDomain const CCTapErrorDomain;

/// Calls `installTapOnBus:bufferSize:format:block:` and returns the
/// Objective-C exception it raises as an error, or nil on success.
///
/// AVAudioEngine raises an exception, not an error, when the format no
/// longer matches the hardware (a Bluetooth headset switched profile).
/// Swift cannot catch it, so the app would abort.
FOUNDATION_EXPORT NSError *_Nullable CCInstallTap(
    AVAudioNode *node,
    AVAudioNodeBus bus,
    AVAudioFrameCount bufferSize,
    AVAudioFormat *_Nullable format,
    AVAudioNodeTapBlock block
) NS_SWIFT_NAME(installTapCatchingException(on:bus:bufferSize:format:block:));

NS_ASSUME_NONNULL_END
