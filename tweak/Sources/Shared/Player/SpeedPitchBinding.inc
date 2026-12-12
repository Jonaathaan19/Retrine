static void rebind(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mach_timebase_info_data_t timebase;
        mach_timebase_info(&timebase);
        sg_secondsPerTick = (double)timebase.numer / timebase.denom / 1e9;
        sg_outputsQueue = dispatch_queue_create("spotifyglass.outputs", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        // Choose one installation mechanism, so a writable speed slot cannot take over before
        // a read-only lifecycle slot fails. Non-jailbroken installs keep the original rebind path.
        if (SGJailbroken()) {
            sg_reachable = hookInline();
            sg_observesDisposal = sg_reachable; // disposal is one of the required lifecycle hooks
            if (!sg_reachable) SGLog(@"audio: the jailbreak's output hooks did not all take, its output cannot be reached");
            else if (!sg_setProperty) SGLog(@"redesign speed: AudioUnitSetProperty could not be hooked, the menu offers pitch only");
            else SGMixerLimitInstall();
            return;
        }
        if (!SGRebindImport("AudioUnitSetProperty", setProperty, (void **)&sg_setProperty) || !sg_setProperty) {
            sg_setProperty = NULL;
            SGLog(@"redesign speed: Spotify does not import AudioUnitSetProperty, the menu offers pitch only");
        }
        sg_reachable = SGRebindImport("AudioOutputUnitStart", startOutput, (void **)&sg_startOutput) && sg_startOutput;
        if (!sg_reachable) {
            SGLog(@"audio: Spotify does not import AudioOutputUnitStart, its output cannot be reached");
            return;
        }
        if (!SGRebindImport("AudioOutputUnitStop", stopOutput, (void **)&sg_stopOutput) || !sg_stopOutput) sg_stopOutput = AudioOutputUnitStop;
        sg_observesDisposal = SGRebindImport("AudioComponentInstanceDispose", disposeUnit, (void **)&sg_dispose) && sg_dispose;
        if (!sg_observesDisposal) {
            sg_dispose = AudioComponentInstanceDispose;
            SGLog(@"audio: Spotify does not import AudioComponentInstanceDispose, a disposed output is not seen");
        }
        if (sg_setProperty) SGMixerLimitInstall();
    });
}
