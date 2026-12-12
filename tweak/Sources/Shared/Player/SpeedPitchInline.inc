// Inline hooks see framework and tweak calls too. Until the complete lifecycle is installed,
// even Spotify calls pass through; a partially installed hook must not acquire an output.
// MSHookFunction may patch before returning its trampoline. During that window the operation
// fails explicitly: no wait, no false success and no call to the now-patched symbol (recursion).
static atomic_bool sg_inlineReady;
#define SG_INLINE_SPOTIFY (atomic_load_explicit(&sg_inlineReady, memory_order_acquire) && \
                          SGCalledFromMainExecutable(__builtin_return_address(0)))

static OSStatus inlineSetProperty(AudioUnit, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement, const void *, UInt32);
static OSStatus inlineStartOutput(AudioUnit);
static OSStatus inlineStopOutput(AudioUnit);
static OSStatus inlineDisposeUnit(AudioComponentInstance);
enum { kInlineStop, kInlineDispose, kInlineStart, kInlineProperty };
static SGInlineHook sg_inlineHooks[] = {
    {.function = (void *)AudioOutputUnitStop, .replacement = (void *)inlineStopOutput, .original = (void **)&sg_stopOutput},
    {.function = (void *)AudioComponentInstanceDispose, .replacement = (void *)inlineDisposeUnit, .original = (void **)&sg_dispose},
    {.function = (void *)AudioOutputUnitStart, .replacement = (void *)inlineStartOutput, .original = (void **)&sg_startOutput},
    {.function = (void *)AudioUnitSetProperty, .replacement = (void *)inlineSetProperty, .original = (void **)&sg_setProperty},
};

static OSStatus inlineSetProperty(AudioUnit unit, AudioUnitPropertyID property, AudioUnitScope scope,
                                  AudioUnitElement element, const void *data, UInt32 size) {
    SG_AUDIO_INLINE_ORIGINAL(original, &sg_inlineHooks[kInlineProperty], __typeof__(sg_setProperty));
    return SG_INLINE_SPOTIFY ? setProperty(unit, property, scope, element, data, size)
                            : original(unit, property, scope, element, data, size);
}

static OSStatus inlineStartOutput(AudioUnit unit) {
    SG_AUDIO_INLINE_ORIGINAL(original, &sg_inlineHooks[kInlineStart], __typeof__(sg_startOutput));
    return SG_INLINE_SPOTIFY ? startOutput(unit) : original(unit);
}

static OSStatus inlineStopOutput(AudioUnit unit) {
    SG_AUDIO_INLINE_ORIGINAL(original, &sg_inlineHooks[kInlineStop], __typeof__(sg_stopOutput));
    return SG_INLINE_SPOTIFY ? stopOutput(unit) : original(unit);
}

static OSStatus inlineDisposeUnit(AudioComponentInstance unit) {
    SG_AUDIO_INLINE_ORIGINAL(original, &sg_inlineHooks[kInlineDispose], __typeof__(sg_dispose));
    return SG_INLINE_SPOTIFY ? disposeUnit(unit) : original(unit);
}

static BOOL hookInline(void) {
    if (!SGHookFunctionsInline(sg_inlineHooks, kInlineProperty)) return NO;
    SGHookFunctionInline(&sg_inlineHooks[kInlineProperty]);
    atomic_store_explicit(&sg_inlineReady, true, memory_order_release);
    SGLog(@"audio: Spotify's output reached through the jailbreak's hooks (speed %@)", sg_setProperty ? @"too" : @"not");
    return YES;
}
