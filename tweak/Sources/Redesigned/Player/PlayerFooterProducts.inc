static NSString *remoteSymbol(id entity) {
    if (![entity respondsToSelector:@selector(deviceType)]) return nil;
    if ([entity respondsToSelector:@selector(isGroup)] && ((BOOL (*)(id, SEL))objc_msgSend)(entity, @selector(isGroup)))
        return @"hifispeaker.2.fill";
    // ConnectAggregatorEntityDeviceType declaration order.
    static NSString *const types[] = {@"hifispeaker.fill", @"laptopcomputer", @"ipad", @"iphone", @"hifispeaker.fill",
        @"tv", @"tv.and.hifispeaker.fill", @"tv.and.mediabox", @"hifispeaker.fill", @"gamecontroller.fill",
        @"tv", @"hifispeaker.fill", @"car.fill", @"applewatch"};
    NSUInteger type = ((NSUInteger (*)(id, SEL))objc_msgSend)(entity, @selector(deviceType));
    return type < sizeof(types) / sizeof(*types) ? types[type] : types[0];
}

static BOOL bluetoothPort(NSString *port) {
    return [port isEqual:AVAudioSessionPortBluetoothA2DP] || [port isEqual:AVAudioSessionPortBluetoothLE] ||
           [port isEqual:AVAudioSessionPortBluetoothHFP];
}

static NSString *drawable(NSArray<NSString *> *names);
static NSString *portSymbol(NSString *port) {
    if (bluetoothPort(port)) return @"hifispeaker.fill";
    if ([port isEqual:AVAudioSessionPortHeadphones]) return @"headphones";
    // CarPlay's own glyph, which the system's route lookup also gives: the quick answer matches it, so a tap shows no car.
    if ([port isEqual:AVAudioSessionPortCarAudio]) return drawable(@[@"carplay", @"car.fill"]) ?: @"car.fill";
    if ([port isEqual:AVAudioSessionPortHDMI] || [port isEqual:AVAudioSessionPortDisplayPort]) return @"tv";
    if ([port isEqual:AVAudioSessionPortUSBAudio] || [port isEqual:AVAudioSessionPortLineOut]) return @"cable.connector";
    return kConnectSymbol;
}

// The output's own glyph, as the Music app's player shows it: AirPods and Beats by their model, a HomePod, a car.
// Which of the system's answers carries the model differs between iOS versions, and the active route often reaches
// this app without it (iOS then names a generic Bluetooth speaker), so every source is asked, each only if this iOS
// has it: the routes, the system's output devices, Apple's Bluetooth product ID, and last the device's name.
static id sendTo(id target, NSString *selector, id argument) {
    SEL sel = NSSelectorFromString(selector);
    if (![target respondsToSelector:sel]) return nil;
    return argument ? ((id (*)(id, SEL, id))objc_msgSend)(target, sel, argument) : ((id (*)(id, SEL))objc_msgSend)(target, sel);
}

static BOOL askFlag(id target, NSString *selector) {
    SEL sel = NSSelectorFromString(selector);
    return [target respondsToSelector:sel] && ((BOOL (*)(id, SEL))objc_msgSend)(target, sel);
}

static NSString *drawable(NSArray<NSString *> *names) {
    for (NSString *name in names) if ([name isKindOfClass:NSString.class] && SGSymbolImage(name)) return name;
    return nil;
}

// A glyph that names the kind of device, not the generic speaker iOS falls back to. Apple's own devices the Music app's
// player draws by their model are here too (EarPods, AirPods as a hearing aid, an iPhone, iPad, Mac or Studio Display
// played to), so the Connect sheet gets them as it gets AirPods.
static BOOL namesDevice(NSString *name) {
    if (![name isKindOfClass:NSString.class]) return NO;
    NSString *lower = name.lowercaseString;
    for (NSString *kind in @[@"airpods", @"beats", @"homepod", @"appletv", @"earbuds", @"car", @"tv", @"vision", @"earpods",
                             @"hearingdevice", @"iphone", @"ipad", @"macbook", @"macmini", @"macstudio", @"macpro", @"imac", @"display"])
        if ([lower containsString:kind]) return YES;
    return NO;
}

// Apple's Bluetooth product ID in "0x2014", "76,8212", "Device1,8212" or "8212".
static NSUInteger appleProduct(id text) {
    if (![text isKindOfClass:NSString.class]) return 0;
    NSString *string = text;
    for (NSString *prefix in @[@"76,", @"Device1,"])
        if ([string hasPrefix:prefix]) { string = [string substringFromIndex:prefix.length]; break; }
    BOOL hex = [string.lowercaseString hasPrefix:@"0x"];
    if (hex) string = [string substringFromIndex:2];
    NSCharacterSet *digits = [NSCharacterSet characterSetWithCharactersInString:hex ? @"0123456789abcdefABCDEF" : @"0123456789"];
    if (!string.length || [string rangeOfCharacterFromSet:digits.invertedSet].location != NSNotFound) return 0;
    unsigned long value = strtoul(string.UTF8String, NULL, hex ? 16 : 10);
    return value >= 0x2000 && value <= 0x20FF ? value : 0;
}

// Only for an iOS whose own table (bluetoothSymbol) lacks a model: newest symbol name first, older names after it for
// the iOS versions that lack it, and only names this iOS draws are used. A new model is one more case: its Bluetooth
// product ID (the log's "Bluetooth LE ... product" line) and its names, listed before iOS ships them if they are known.
static NSArray<NSString *> *productSymbols(NSUInteger product) {
    switch (product) {
        case 0x2002: return @[@"airpods"];
        case 0x200F: return @[@"airpods.gen2", @"airpods"];
        case 0x2013: return @[@"airpods.gen3", @"airpods"];
        case 0x2019: case 0x201B: case 0x201C: return @[@"airpods.gen4", @"airpods.gen3", @"airpods"];
        case 0x200E: case 0x2014: case 0x2024: case 0x2027: return @[@"airpods.pro", @"airpodspro"];
        case 0x200A: case 0x201F: return @[@"airpods.max", @"airpodsmax"];
        case 0x200B: return @[@"beats.powerbeatspro", @"beats.powerbeats", @"beats.earphones"];
        case 0x2003: return @[@"beats.powerbeats3", @"beats.powerbeats", @"beats.earphones"];
        case 0x200D: return @[@"powerbeats", @"beats.headphones"];
        case 0x2011: case 0x2016: return @[@"beats.studiobuds", @"beats.earphones"];
        case 0x2012: return @[@"beats.fitpro", @"beats.earphones"];
        case 0x2005: case 0x2010: return @[@"beats.earphones"];
        case 0x2006: case 0x2009: case 0x2017: return @[@"beats.headphones", @"headphones"];
    }
    return nil;
}

// The device's name, which this app can read when the system keeps the model from it: iOS names AirPods "Kim's
// AirPods Pro", and a name given in Korean says 에어팟. Its generation is the first number after the product's name
// ("AirPods 4th gen", "에어팟 프로 3"), and the glyph that generation's or the newest older one this iOS draws, so a
// future "AirPods 5" draws airpods.gen5 once iOS has it and AirPods 4 until then. A name without one draws plain AirPods.
static NSArray<NSString *> *generations(NSString *format, NSString *rest, NSInteger oldest, NSArray<NSString *> *then) {
    NSScanner *scanner = [NSScanner scannerWithString:rest];
    [scanner scanUpToCharactersFromSet:NSCharacterSet.decimalDigitCharacterSet intoString:nil];
    NSInteger generation = 0;
    [scanner scanInteger:&generation];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSInteger n = MIN(generation, 20); n >= oldest; n--) [names addObject:[NSString stringWithFormat:format, (long)n]];
    [names addObjectsFromArray:then];
    return names;
}

static NSString *nameSymbol(NSString *name) {
    if (![name isKindOfClass:NSString.class]) return nil;
    NSString *lower = name.lowercaseString;
    NSRange product = [lower rangeOfString:@"airpods"];
    if (product.location == NSNotFound) product = [lower rangeOfString:@"에어팟"];
    if (product.location != NSNotFound) {
        NSString *rest = [lower substringFromIndex:NSMaxRange(product)];
        if ([rest containsString:@"max"] || [rest containsString:@"맥스"]) return drawable(productSymbols(0x200A));
        if ([rest containsString:@"pro"] || [rest containsString:@"프로"])
            return drawable(generations(@"airpods.pro.gen%ld", rest, 3, @[@"airpods.pro", @"airpodspro"]));
        return drawable(generations(@"airpods.gen%ld", rest, 2, @[@"airpods"]));
    }
    if ([lower containsString:@"powerbeats"]) return drawable(productSymbols(0x200B));
    if ([lower containsString:@"beats fit pro"]) return drawable(productSymbols(0x2012));
    if ([lower containsString:@"beats"]) return drawable(@[@"beats.headphones", @"headphones"]);
    return nil;
}

static NSString *modelSymbol(Class controller, id product, NSString *byProduct) {
    if (![product isKindOfClass:NSString.class] || ![product length]) return nil;
    NSString *name = sendTo(controller, byProduct, product);
    if ((namesDevice(name) || [name isEqual:@"desktopcomputer"]) && drawable(@[name])) return name;
    return drawable(productSymbols(appleProduct(product)));
}

static NSString *routeSymbol(Class controller, id route) {
    for (NSString *name in @[sendTo(controller, @"_symbolNameForRoutes:", @[route]) ?: @"",
                             sendTo(controller, @"_symbolNameForRoute:", route) ?: @""])
        if (namesDevice(name) && drawable(@[name])) return name;
    return modelSymbol(controller, sendTo(route, @"productIdentifier", nil), @"_symbolNameForProductIdentifier:");
}

// Only the kind of device, not its generation: the last guess before the name.
static NSString *flagSymbol(id route) {
    if (askFlag(route, @"isAirpodsRoute")) return drawable(@[@"airpods"]);
    if (askFlag(route, @"isPowerbeatsRoute")) return drawable(productSymbols(0x200B));
    if (askFlag(route, @"isBeatsXRoute")) return drawable(@[@"beats.earphones"]);
    if (askFlag(route, @"isBeatsRoute") || askFlag(route, @"isBeatsSoloRoute") || askFlag(route, @"isBeatsStudioRoute") ||
        askFlag(route, @"isBeatsStudioProRoute") || askFlag(route, @"isBeatsLegacyRoute"))
        return drawable(@[@"beats.headphones", @"headphones"]);
    return nil;
}

static NSString *outputDevicesSymbol(Class controller) {
    id system = sendTo(NSClassFromString(@"AVOutputContext"), @"sharedSystemAudioContext", nil);
    NSArray *devices = sendTo(system, @"outputDevices", nil);
    for (id device in [devices isKindOfClass:NSArray.class] ? devices : @[]) {
        NSString *name = modelSymbol(controller, sendTo(device, @"modelID", nil), @"_symbolNameForModelID:")
                      ?: modelSymbol(controller, sendTo(device, @"productID", nil), @"_symbolNameForProductIdentifier:");
        if (name) return name;
    }
    return nil;
}

static void addDevices(NSMutableArray *into, id devices) {
    if ([devices isKindOfClass:NSArray.class]) [into addObjectsFromArray:devices];
    else if (devices) [into addObject:devices];
}

// MediaRemote's own records of the devices behind a route, whichever kind of route this iOS hands back: the device
// it is about to play to first, else every device it plays to.
static NSArray *mediaRemoteDevices(id route) {
    NSMutableArray *devices = [NSMutableArray array];
    id endpoint = sendTo(route, @"endpointObject", nil);
    addDevices(devices, sendTo(endpoint, @"predictedOutputDevice", nil));
    if (!devices.count) addDevices(devices, sendTo(endpoint, @"outputDevices", nil));
    if (!devices.count) addDevices(devices, sendTo(sendTo(route, @"predictedOutputDevice", nil), @"outputDevices", nil));
    if (!devices.count) addDevices(devices, sendTo(route, @"outputDevices", nil));
    if (!devices.count) addDevices(devices, sendTo(route, @"outputDevice", nil));
    return devices;
}

// The glyph MediaRemote draws for those devices. It knows each by its model and Bluetooth identity, not by its name,
// so renamed AirPods still draw as their own generation, as they do in the Music app's player. Each device's model
// is asked too, for an iOS whose MediaRemote has no such answer.
static NSString *mediaRemoteSymbol(Class controller, NSArray *devices) {
    if (!devices.count) return nil;
    NSString *name = sendTo(NSClassFromString(@"MRAVOutputDeviceSymbolProvider"), @"symbolNameForOutputDevices:", devices);
    if (namesDevice(name) && drawable(@[name])) return name;
    for (id device in devices) {
        name = sendTo(NSClassFromString(@"MRAVOutputDeviceSymbolProvider"), @"symbolNameForOutputDevice:", device);
        if (namesDevice(name) && drawable(@[name])) return name;
        name = modelSymbol(controller, sendTo(device, @"modelID", nil), @"_symbolNameForModelID:");
        if (name) return name;
    }
    return nil;
}

// The accessory's product as it reports it over Bluetooth LE, looked up in the system's own table of Apple's and
// Beats' products ("76,<product>"), so every model has its glyph, as the Music app's player shows it.
NSString *SGRPlayerBluetoothProductSymbol(NSUInteger product) {
    NSString *name = sendTo(NSClassFromString(@"MPAVRoutingController"), @"_symbolNameForProductIdentifier:",
                            [NSString stringWithFormat:@"76,%lu", (unsigned long)product]);
    if (namesDevice(name) && drawable(@[name])) return name;
    NSString *fallback = drawable(productSymbols(product));
    return [fallback isEqual:@"headphones"] ? nil : fallback;
}

static NSString *directSymbol(Class controller, id route) {
    return mediaRemoteSymbol(controller, mediaRemoteDevices(route)) ?: routeSymbol(controller, route);
}

static NSString *deviceSymbol(id active, AVAudioSessionPortDescription *device, ProductSource *source) {
    Class controller = NSClassFromString(@"MPAVRoutingController");
    NSString *name;
    *source = DirectSource;
    if (active && (name = directSymbol(controller, active))) return name;
    BOOL bluetooth = bluetoothPort(device.portType);
    if (bluetooth && (name = SGRAppleProductSymbolForUID(device.UID))) { *source = BLESource; return name; }
    if ((name = outputDevicesSymbol(controller))) { *source = AVOutputSource; return name; }
    id system = sendTo(controller, @"systemRoute", nil);
    if (bluetooth && askFlag(system, @"isDeviceSpeakerRoute")) system = nil;
    if (system && system != active && (name = directSymbol(controller, system))) { *source = SystemRouteSource; return name; }
    if (bluetooth && (name = SGRAppleKnownProductSymbol(device.UID))) { *source = StoredSource; return name; }
    if ((name = nameSymbol(device.portName))) { *source = NameSource; return name; }
    NSMutableArray *routes = [NSMutableArray array];
    if (active) [routes addObject:active];
    if (system && system != active) [routes addObject:system];
    for (id route in routes) if ((name = flagSymbol(route))) { *source = FlagSource; return name; }
    *source = PortSource;
    for (id route in routes) {
        name = sendTo(controller, @"_symbolNameForRoute:", route);
        if ([name isKindOfClass:NSString.class] && ![name isEqual:kConnectSymbol] && ![name isEqual:@"airplay.audio"] && drawable(@[name])) return name;
    }
    return portSymbol(device.portType);
}

static NSString *quickProduct(AVAudioSessionPortDescription *device, ProductSource *source) {
    NSString *port = device.portType;
    if ([port isEqual:AVAudioSessionPortBuiltInSpeaker] || [port isEqual:AVAudioSessionPortBuiltInReceiver]) return nil;
    NSString *name = bluetoothPort(port) ? SGRAppleProductSymbolForUID(device.UID) : nil;
    if (name) { *source = BLESource; return name; }
    name = bluetoothPort(port) ? SGRAppleKnownProductSymbol(device.UID) : nil;
    if (name) { *source = StoredSource; return name; }
    name = nameSymbol(device.portName);
    if (name) *source = NameSource;
    return name;
}
