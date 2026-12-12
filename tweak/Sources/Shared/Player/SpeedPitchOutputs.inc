#pragma mark - the outputs (sg_outputsLock)

static BOOL isRemoteIO(AudioUnit unit) {
    AudioComponentDescription description = {0};
    if (!unit || AudioComponentGetDescription(AudioComponentInstanceGetComponent(unit), &description) != noErr) return NO;
    return description.componentType == kAudioUnitType_Output && description.componentSubType == kAudioUnitSubType_RemoteIO;
}

static Output *outputOf(AudioUnit unit) {
    for (int i = 0; unit && i < kMaxOutputs; i++) if (atomic_load(&sg_outputs[i].unit) == unit) return &sg_outputs[i];
    return NULL;
}

static Output *outputFor(AudioUnit unit) {
    Output *output = outputOf(unit);
    for (int i = 0; !output && i < kMaxOutputs; i++) {
        if (atomic_load(&sg_outputs[i].unit)) continue;
        output = &sg_outputs[i];
        atomic_store(&output->source, NULL);
        atomic_store(&output->taken, false);
        atomic_store(&output->running, false);
        atomic_store(&output->chunk, 1024);
        atomic_store(&output->loudAt, 0);
        output->sourceTime = 0;
        output->outputSettings = (SGOutputSettings){1, INFINITY, 0};
        output->outputEnvelope = (SGOutputEnvelope){1, 1};
        output->sleepGain = 1;
        atomic_store(&output->sleepStarting, true);
        output->musicBuffer = NO;
        output->filledMusic = NO;
        output->controlledMusic = NO;
        output->settledControlGen = 0;
        output->settledMusic = NO;
        SGOutputPublish(&output->outputPublication, output->outputSettings);
        output->event = (OutputEvent){0};
        output->baseRunning = false;
        output->pending = NULL;
        atomic_fetch_add(&output->unitGeneration, 1);
        output->listened = output->runningListened = output->runningCheckDeferred = output->notified = output->notifyAttempted = output->needsConnection = NO;
        atomic_store(&output->unit, unit);
        bumpControlGen();
    }
    if (!output) {
        static int logged;
        if (logged++ < 3) SGLog(@"audio: more than %d outputs at once, %p is left as Spotify made it", kMaxOutputs, unit);
    }
    return output;
}

// Waits for the output's render in progress, if any, to end.
static void waitFor(Output *output) {
    for (int i = 0; i < 400 && atomic_load(&output->busy); i++) usleep(250);
}
