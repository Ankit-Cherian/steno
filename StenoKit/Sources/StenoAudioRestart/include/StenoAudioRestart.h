#import <AVFAudio/AVFAudio.h>
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// AVFAudio reports some failures by raising an Objective-C exception, which Swift can't catch and
/// which ends the app. That can happen when the hardware changes between reading a microphone's
/// format and using it. These functions report every failure as an error instead. They are in
/// Objective-C so that an exception never passes through Swift code.
FOUNDATION_EXPORT NSErrorDomain const StenoAudioRestartErrorDomain;

/// Installs a tap on bus 0.
FOUNDATION_EXPORT BOOL StenoInstallTap(AVAudioNode *node, AVAudioFrameCount bufferSize, AVAudioFormat *format,
                                       AVAudioNodeTapBlock block, NSError **error);

/// A new engine recording from `device`, or from the system input when it is
/// `kAudioObjectUnknown`. `block` receives the buffers in the microphone's current format.
FOUNDATION_EXPORT AVAudioEngine *_Nullable StenoStartInputEngine(AudioDeviceID device, AVAudioFrameCount bufferSize,
                                                                 AVAudioNodeTapBlock block, NSError **error);

NS_ASSUME_NONNULL_END
