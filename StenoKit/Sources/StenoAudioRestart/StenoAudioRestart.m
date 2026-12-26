#import "StenoAudioRestart.h"

#import <AudioToolbox/AudioToolbox.h>

NSErrorDomain const StenoAudioRestartErrorDomain = @"StenoAudioRestart";

static NSError *StenoFailure(NSInteger code, NSString *reason) {
    return [NSError errorWithDomain:StenoAudioRestartErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey : reason}];
}

BOOL StenoInstallTap(AVAudioNode *node, AVAudioFrameCount bufferSize, AVAudioFormat *format,
                     AVAudioNodeTapBlock block, NSError **error) {
    @try {
        [node installTapOnBus:0 bufferSize:bufferSize format:format block:block];
        return YES;
    } @catch (NSException *exception) {
        if (error) *error = StenoFailure(1, exception.reason ?: exception.name);
        return NO;
    }
}

AVAudioEngine *StenoStartInputEngine(AudioDeviceID device, AVAudioFrameCount bufferSize,
                                     AVAudioNodeTapBlock block, NSError **error) {
    @try {
        AVAudioEngine *engine = [[AVAudioEngine alloc] init];
        AVAudioInputNode *input = engine.inputNode;
        if (device != kAudioObjectUnknown) {
            AudioUnit unit = input.audioUnit;
            OSStatus status = unit == NULL
                ? kAudioUnitErr_Uninitialized
                : AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &device, sizeof(device));
            if (status != noErr) {
                if (error) *error = StenoFailure(status, @"The microphone couldn't be selected.");
                return nil;
            }
        }
        AVAudioFormat *format = [input outputFormatForBus:0];
        if (format.sampleRate <= 0 || format.channelCount == 0) {
            if (error) *error = StenoFailure(2, @"The microphone has no format.");
            return nil;
        }
        if (!StenoInstallTap(input, bufferSize, format, block, error)) return nil;
        [engine prepare];
        return [engine startAndReturnError:error] ? engine : nil;
    } @catch (NSException *exception) {
        if (error) *error = StenoFailure(1, exception.reason ?: exception.name);
        return nil;
    }
}
