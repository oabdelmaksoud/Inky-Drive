#import "SkydiveAudio.h"
#import "Waveform.h"
#import <AVFoundation/AVFoundation.h>
#import <stdatomic.h>

// The audio unit converts the active hardware format to the mono PCM format agreed
// with WebRTC. All buffers and blocks are prepared before the first callback.
enum { Rate = 48000, Capacity = 8192 };
@implementation SkydiveAudio {
    AudioUnit _unit;
    id<RTCAudioDeviceDelegate> _delegate;
    RTCAudioDeviceDeliverRecordedDataBlock _deliver;
    RTCAudioDeviceGetPlayoutDataBlock _play;
    BOOL _inputReady, _outputReady;
    atomic_bool _recording, _playing, _sharing, _signal;
    atomic_bool _voiceProcessing;
    atomic_bool _silenceOutput;
    atomic_ulong _received, _sent, _nonzero;
    atomic_int _status;
    Waveform _wave;
    _Atomic(uint64_t) _snapshot;
    int16_t _pcm[Capacity];
}

static OSStatus capture(void *context, AudioUnitRenderActionFlags *flags,
                        const AudioTimeStamp *time, UInt32 bus, UInt32 count, AudioBufferList *unused) {
    __unsafe_unretained SkydiveAudio *d = (__bridge SkydiveAudio *)context;
    if (!atomic_load(&d->_sharing) || count == 0) return noErr;
    if (count > Capacity) { atomic_store(&d->_status,kAudioUnitErr_TooManyFramesToProcess); return noErr; }
    AudioBufferList input = { .mNumberBuffers = 1, .mBuffers = {{1,count*2,d->_pcm}} };
    OSStatus rc = AudioUnitRender(d->_unit,flags,time,1,count,&input);
    if (rc != noErr) { atomic_store(&d->_status,rc); return noErr; }
    atomic_fetch_add(&d->_received,count);
    atomic_store_explicit(&d->_snapshot,waveformAppend(&d->_wave,d->_pcm,count),memory_order_relaxed);
    // Keep the startup threshold, but count even +/-1 as live PCM after startup.
    UInt32 nonzero = 0;
    bool audible = false;
    for (UInt32 i = 0; i < count; i++) {
        int16_t sample = d->_pcm[i];
        nonzero += sample != 0;
        audible |= sample > 3 || sample < -3;
    }
    if (nonzero) atomic_fetch_add_explicit(&d->_nonzero,nonzero,memory_order_relaxed);
    if (audible) atomic_store(&d->_signal,true);
    if (atomic_load(&d->_sharing) && atomic_load(&d->_recording)) {
        rc = d->_deliver(flags,time,1,count,&input,NULL,nil);
        if (rc == noErr) atomic_fetch_add(&d->_sent,count);
        else atomic_store(&d->_status,rc);
    }
    return noErr;
}

static OSStatus playback(void *context, AudioUnitRenderActionFlags *flags,
                         const AudioTimeStamp *time, UInt32 bus, UInt32 count, AudioBufferList *output) {
    __unsafe_unretained SkydiveAudio *d = (__bridge SkydiveAudio *)context;
    if (atomic_load(&d->_sharing) && atomic_load(&d->_playing)) {
        // Always drain incoming audio, even when muted. Never replay a backlog.
        OSStatus status = d->_play(flags,time,bus,count,output);
        if (!atomic_load(&d->_silenceOutput)) return status;
    }
    for (UInt32 i=0;i<output->mNumberBuffers;i++)
        memset(output->mBuffers[i].mData,0,output->mBuffers[i].mDataByteSize);
    *flags |= kAudioUnitRenderAction_OutputIsSilence;
    return noErr;
}

- (BOOL)startCapture {
    [self stopCapture];
    // Frame counts span every resume and retry in this one call.
    atomic_store(&_signal,false);
    atomic_store(&_status,0);
    id<RTCAudioDeviceDelegate> delegate;
    @synchronized (self) { delegate = _delegate; }
    if (!delegate) { atomic_store(&_status,kAudioUnitErr_Uninitialized); return NO; }
    // Never wait on the WebRTC worker while holding the lifecycle lock.
    [delegate dispatchSync:^{
        [delegate notifyAudioInputInterrupted];
        [delegate notifyAudioOutputInterrupted];
        [delegate notifyAudioInputParametersChange];
        [delegate notifyAudioOutputParametersChange];
    }];
    @synchronized (self) {
        if (_delegate != delegate) { atomic_store(&_status,kAudioUnitErr_Uninitialized); return NO; }
        // Use Apple's echo reference for speaker playback. Keep RemoteIO for the
        // measurement/record-only recovery route and devices that reject voice I/O.
        AVAudioSession *audio = AVAudioSession.sharedInstance;
        if ([audio.category isEqualToString:AVAudioSessionCategoryPlayAndRecord] &&
            [audio.mode isEqualToString:AVAudioSessionModeVoiceChat]) {
            if ([self openUnit:delegate voiceProcessing:YES]) return YES;
            [self closeUnit];
            atomic_store(&_status,0);
        }
        return [self openUnit:delegate voiceProcessing:NO];
    }
}
- (BOOL)openUnit:(id<RTCAudioDeviceDelegate>)delegate voiceProcessing:(BOOL)process {
    _deliver = delegate.deliverRecordedData;
    _play = delegate.getPlayoutData;
    if (!_deliver || !_play) return NO;
    OSType subtype = process ? kAudioUnitSubType_VoiceProcessingIO : kAudioUnitSubType_RemoteIO;
    AudioComponentDescription desc = {kAudioUnitType_Output,subtype,kAudioUnitManufacturer_Apple,0,0};
    AudioComponent component = AudioComponentFindNext(NULL,&desc);
    if (!component) return NO;
    AudioStreamBasicDescription format = { Rate,kAudioFormatLinearPCM,
        kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
        2,1,2,1,16,0 };
    BOOL inputOnly = [AVAudioSession.sharedInstance.category isEqualToString:AVAudioSessionCategoryRecord];
    UInt32 enabled = 1, disabled = 0, maximum = Capacity;
    AURenderCallbackStruct in = {capture,(__bridge void *)self}, out = {playback,(__bridge void *)self};
    OSStatus result = AudioComponentInstanceNew(component,&_unit);
    if (!result && process) {
        AUVoiceIOOtherAudioDuckingConfiguration duck = {true,kAUVoiceIOOtherAudioDuckingLevelMax};
        // Duck during speech, without changing system volume. Echo cancellation
        // remains useful even on routes that do not support dynamic ducking.
        AudioUnitSetProperty(_unit,kAUVoiceIOProperty_OtherAudioDuckingConfiguration,
                             kAudioUnitScope_Global,0,&duck,sizeof(duck));
    }
    if (!result) result = AudioUnitSetProperty(_unit,kAudioOutputUnitProperty_EnableIO,kAudioUnitScope_Input,1,&enabled,sizeof(enabled));
    if (!result) result = AudioUnitSetProperty(_unit,kAudioUnitProperty_StreamFormat,kAudioUnitScope_Output,1,&format,sizeof(format));
    if (!result && inputOnly) result = AudioUnitSetProperty(_unit,kAudioOutputUnitProperty_EnableIO,kAudioUnitScope_Output,0,&disabled,sizeof(disabled));
    if (!result && !inputOnly) result = AudioUnitSetProperty(_unit,kAudioUnitProperty_StreamFormat,kAudioUnitScope_Input,0,&format,sizeof(format));
    if (!result) result = AudioUnitSetProperty(_unit,kAudioOutputUnitProperty_SetInputCallback,kAudioUnitScope_Global,1,&in,sizeof(in));
    if (!result && !inputOnly) result = AudioUnitSetProperty(_unit,kAudioUnitProperty_SetRenderCallback,kAudioUnitScope_Input,0,&out,sizeof(out));
    if (!result) result = AudioUnitSetProperty(_unit,kAudioUnitProperty_MaximumFramesPerSlice,kAudioUnitScope_Global,0,&maximum,sizeof(maximum));
    if (!result) result = AudioUnitInitialize(_unit);
    if (!result) {
        atomic_store(&_sharing,true);
        result = AudioOutputUnitStart(_unit);
    }
    if (result) { atomic_store(&_status,result); [self closeUnit]; }
    else atomic_store(&_voiceProcessing,process);
    return result == noErr;
}
- (void)stopCapture {
    @synchronized (self) { [self closeUnit]; }
}
- (void)closeUnit {
    atomic_store(&_sharing,false);
    atomic_store(&_voiceProcessing,false);
    if (_unit) {
        AudioOutputUnitStop(_unit);
        AudioUnitUninitialize(_unit);
        AudioComponentInstanceDispose(_unit);
        _unit = NULL;
    }
    _deliver = nil;
    _play = nil;
    _wave = (Waveform){0};
    atomic_store(&_snapshot,0);
    memset(_pcm,0,sizeof(_pcm));
}
- (void)dealloc { [self stopCapture]; }
- (BOOL)voiceProcessingActive { return atomic_load(&_voiceProcessing); }
- (BOOL)silenceOutput { return atomic_load(&_silenceOutput); }
- (void)setSilenceOutput:(BOOL)value { atomic_store(&_silenceOutput,value); }
- (uint64_t)waveformSnapshot { return atomic_load_explicit(&_snapshot,memory_order_relaxed); }
- (NSUInteger)inputFrames { return atomic_load(&_received); }
- (NSUInteger)deliveredFrames { return atomic_load(&_sent); }
- (NSUInteger)nonzeroFrames { return atomic_load_explicit(&_nonzero,memory_order_relaxed); }
- (BOOL)hasSignal { return atomic_load(&_signal); }
- (int32_t)lastStatus { return atomic_load(&_status); }
- (double)deviceInputSampleRate { return Rate; }
- (double)deviceOutputSampleRate { return Rate; }
- (NSTimeInterval)inputIOBufferDuration { return AVAudioSession.sharedInstance.IOBufferDuration ?: 0.01; }
- (NSTimeInterval)outputIOBufferDuration { return self.inputIOBufferDuration; }
- (NSInteger)inputNumberOfChannels { return 1; }
- (NSInteger)outputNumberOfChannels { return 1; }
- (NSTimeInterval)inputLatency { return AVAudioSession.sharedInstance.inputLatency; }
- (NSTimeInterval)outputLatency { return AVAudioSession.sharedInstance.outputLatency; }
- (BOOL)isInitialized { @synchronized (self) { return _delegate != nil; } }
- (BOOL)initializeWithDelegate:(id<RTCAudioDeviceDelegate>)delegate { @synchronized (self) { _delegate = delegate; return YES; } }
- (BOOL)terminateDevice {
    atomic_store(&_recording,false);
    atomic_store(&_playing,false);
    _inputReady = _outputReady = NO;
    @synchronized (self) { [self closeUnit]; _delegate = nil; }
    return YES;
}
- (BOOL)isPlayoutInitialized { return _outputReady; }
- (BOOL)initializePlayout { return _outputReady = YES; }
- (BOOL)isPlaying { return atomic_load(&_playing); }
- (BOOL)startPlayout { atomic_store(&_playing,true); return YES; }
- (BOOL)stopPlayout { atomic_store(&_playing,false); return YES; }
- (BOOL)isRecordingInitialized { return _inputReady; }
- (BOOL)initializeRecording { return _inputReady = YES; }
- (BOOL)isRecording { return atomic_load(&_recording); }
- (BOOL)startRecording { atomic_store(&_recording,true); return YES; }
- (BOOL)stopRecording { atomic_store(&_recording,false); return YES; }
@end
