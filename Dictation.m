#import "Dictation.h"
#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>

@implementation Dictation {
    NSUUID *_sessionID;
    AVAudioEngine *_engine;
    SFSpeechRecognizer *_recognizer;
    SFSpeechAudioBufferRecognitionRequest *_audio;
    SFSpeechRecognitionTask *_task;
    BOOL _tapInstalled;
}

- (BOOL)isActive {
    return _sessionID != nil;
}

- (void)startWithUpdate:(void (^)(NSString *, BOOL, NSString *))update {
    if (self.active) return;
    NSUUID *sessionID = [NSUUID UUID];
    _sessionID = sessionID;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL allowed) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![self->_sessionID isEqual:sessionID]) return;
            if (!allowed) {
                [self stop];
                update(nil, YES, @"Allow Sightread to use the microphone in System Settings.");
                return;
            }
            [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus status) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (![self->_sessionID isEqual:sessionID]) return;
                    if (status != SFSpeechRecognizerAuthorizationStatusAuthorized) {
                        [self stop];
                        update(nil, YES, @"Allow Sightread to use Speech Recognition in System Settings.");
                        return;
                    }
                    NSString *error = [self beginRecordingForSession:sessionID update:update];
                    if (error) {
                        [self stop];
                        update(nil, YES, error);
                    }
                });
            }];
        });
    }];
}

- (NSString *)beginRecordingForSession:(NSUUID *)sessionID
                                update:(void (^)(NSString *, BOOL, NSString *))update {
    _recognizer = [[SFSpeechRecognizer alloc] initWithLocale:NSLocale.currentLocale];
    if (!_recognizer.supportsOnDeviceRecognition || !_recognizer.available) {
        return @"On-device dictation is unavailable for your current language. You can use macOS Dictation in the question field.";
    }

    _engine = [AVAudioEngine new];
    AVAudioInputNode *input = _engine.inputNode;
    AVAudioFormat *format = [input outputFormatForBus:0];
    if (!format || format.sampleRate <= 0 || format.channelCount == 0) {
        return @"No microphone input is available. Check your Mac’s sound input.";
    }

    SFSpeechAudioBufferRecognitionRequest *audio = [SFSpeechAudioBufferRecognitionRequest new];
    audio.shouldReportPartialResults = YES;
    audio.requiresOnDeviceRecognition = YES;
    audio.taskHint = SFSpeechRecognitionTaskHintDictation;
    _audio = audio;

    [input installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buffer, AVAudioTime *time) {
        [audio appendAudioPCMBuffer:buffer];
    }];
    _tapInstalled = YES;
    [_engine prepare];
    if (![_engine startAndReturnError:NULL]) {
        return @"Couldn’t start the microphone. Check your Mac’s sound input.";
    }

    __weak Dictation *weakSelf = self;
    _task = [_recognizer recognitionTaskWithRequest:audio resultHandler:^(SFSpeechRecognitionResult *result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            Dictation *current = weakSelf;
            if (!current || ![current->_sessionID isEqual:sessionID]) return;
            BOOL finished = result.isFinal || error != nil;
            NSString *text = result.bestTranscription.formattedString;
            if (finished) [current stop];
            update(text, finished, error ? @"Dictation ended. Check the draft and tap the mic to continue." : nil);
        });
    }];
    return nil;
}

- (void)stop {
    _sessionID = nil;
    [_engine stop];
    if (_tapInstalled) {
        [_engine.inputNode removeTapOnBus:0];
        _tapInstalled = NO;
    }
    [_audio endAudio];
    [_task cancel];
    _task = nil;
    _audio = nil;
    _engine = nil;
    _recognizer = nil;
}
@end
