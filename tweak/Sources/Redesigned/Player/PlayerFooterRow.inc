#pragma mark - the row

static UIView *connectGlyphIn(UIView *holder) {
    return SGFirstView(holder, ^BOOL(UIView *view) {
        return [view isKindOfClass:UIImageView.class] && ![view isKindOfClass:SGRGlyphView.class] &&
               view.bounds.size.width > 0 && view.bounds.size.width <= kGlyphMaxWidth;
    });
}

// Connect is Spotify's control as wide as the device's name, with the glyph near its leading edge. With the
// name hidden and the glyph in the middle, its touches would reach far past the glyph, over the queue, and
// hardly before it. So the row's view that holds it takes touches only in a square over the glyph, the size
// of the row's other two; Spotify's own views inside still handle them. The square is kept on that view, and
// its class answers from it, as it does for every other view of the class.
static char kConnectHitKey;
static NSMutableDictionary<NSString *, NSValue *> *sg_origPointInside;   // class name -> original IMP

static BOOL connectPointInside(UIView *self, SEL _cmd, CGPoint point, UIEvent *event) {
    NSValue *square = objc_getAssociatedObject(self, &kConnectHitKey);
    if (square) return CGRectContainsPoint(square.CGRectValue, point);
    // The nearest hooked class up the chain holds the original this view would have run.
    for (Class cls = self.class; cls; cls = class_getSuperclass(cls)) {
        NSValue *orig = sg_origPointInside[NSStringFromClass(cls)];
        // A subclass hooked after its parent got the parent's hook as its original; that one is skipped.
        if (orig && orig.pointerValue != (void *)connectPointInside)
            return ((BOOL (*)(UIView *, SEL, CGPoint, UIEvent *))orig.pointerValue)(self, _cmd, point, event);
    }
    return NO;
}

void SGRPlayerCoverConnect(UIView *arranged, UIView *glyph) {
    if (!arranged || !glyph) return;
    // The ordinary footer and the DJ's can hand over views of different classes; each class is hooked once.
    if (!sg_origPointInside) sg_origPointInside = [NSMutableDictionary new];
    NSString *name = NSStringFromClass(arranged.class);
    if (!sg_origPointInside[name]) {
        IMP orig = NULL;
        _logos_register_hook(arranged.class, @selector(pointInside:withEvent:), (IMP)connectPointInside, &orig);
        sg_origPointInside[name] = [NSValue valueWithPointer:(void *)orig];
    }
    CGRect drawn = [glyph convertRect:glyph.bounds toView:arranged];
    CGRect square = CGRectMake(CGRectGetMidX(drawn) - 22, CGRectGetMidY(drawn) - 22, 44, 44);
    objc_setAssociatedObject(arranged, &kConnectHitKey, [NSValue valueWithCGRect:square], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Connect's glyph, ready to be moved: Connect laid out first, since the glyph is unsized until it is (the first time the
// player opens), and its device name hidden. The name is a MarqueeLabel on the phone's speaker and a plain Encore label
// on AirPods; Connect holds nothing else that draws text. With no glyph yet the caller leaves Connect where Spotify put
// it, and `host` looks again on the next turn of the run loop.
// Bluetooth headphones iOS does not identify to apps: AirPods 2 and older answer no Bluetooth LE read, and a renamed
// pair's name says nothing either (no other source names the model to a third-party app on iOS 27.2.1, checked on
// device). Held, the output button lists the models; the one the person picks is kept by the output's UID like a read
// one. The list shows only when no source found the device: a fresh read, the system's route, the name or the route's
// kind flags each draw their own glyph and are never second-guessed. Its glyph is then the port's, or a stored product
// (one named before, so it can be changed).
// Product names, the same in every language: not SGL strings.
static const struct { NSUInteger product; const char *name; } kModelChoices[] = {
    {0x2002, "AirPods"}, {0x200F, "AirPods 2"}, {0x2013, "AirPods 3"}, {0x2019, "AirPods 4"},
    {0x200E, "AirPods Pro"}, {0x2014, "AirPods Pro 2"}, {0x2027, "AirPods Pro 3"}, {0x200A, "AirPods Max"},
    {0x200B, "Powerbeats Pro"}, {0x2012, "Beats Fit Pro"}, {0x2011, "Beats Studio Buds"},
};

static AVAudioSessionPortDescription *eligibleModelOutput(void) {
    if (!routeActive() || !SGEnabled(SGRKeyPlayerMusicIcons) || SGRConnectIsPlayingRemotely()) return nil;
    AVAudioSessionPortDescription *device = AVAudioSession.sharedInstance.currentRoute.outputs.firstObject;
    NSString *uid = device.UID;
    if (!bluetoothPort(device.portType) || !uid.length || SGRAppleProductSymbolForUID(uid) || ![sg_portID isEqual:uid] ||
        (sg_portSource != PortSource && sg_portSource != StoredSource)) return nil;
    return device;
}

static void chooseModel(NSString *uid, NSNumber *product) {
    NSUInteger epoch = SGRAppleProductsEpoch();
    if ([eligibleModelOutput().UID isEqual:uid]) SGRAppleProductChooseForEpoch(uid, product, epoch);
}

static UIMenu *modelMenu(void) {
    AVAudioSessionPortDescription *device = eligibleModelOutput();
    if (!device) return nil;
    NSString *uid = [device.UID copy];
    NSNumber *chosen = SGRAppleKnownProduct(uid);
    NSUInteger selected = chosen.unsignedIntegerValue;
    if (selected == 0x201B || selected == 0x201C) selected = 0x2019;
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
    for (size_t i = 0; i < sizeof kModelChoices / sizeof *kModelChoices; i++) {
        NSUInteger product = kModelChoices[i].product;
        NSString *symbol = SGRPlayerBluetoothProductSymbol(product);
        if (!symbol) continue;
        UIAction *action = [UIAction actionWithTitle:@(kModelChoices[i].name) image:SGSymbolImage(symbol) identifier:nil
                                             handler:^(__kindof UIAction *a) {
            chooseModel(uid, @(product));
        }];
        if (selected == product) action.state = UIMenuElementStateOn;
        [items addObject:action];
    }
    if (chosen) {
        UIAction *forget = [UIAction actionWithTitle:SGL(@"settings.player.model.forget", @"Don't Specify")
                                               image:SGSymbolImage(@"arrow.uturn.backward") identifier:nil
                                             handler:^(__kindof UIAction *a) {
            chooseModel(uid, nil);
        }];
        [items addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[forget]]];
    }
    NSString *title = [NSString stringWithFormat:SGL(@"settings.player.model.title", @"Model of %@"), device.portName ?: @""];
    return [UIMenu menuWithTitle:title children:items];
}

@interface SGRModelMenu : NSObject <UIContextMenuInteractionDelegate>
@end

@implementation SGRModelMenu
- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                         configurationForMenuAtLocation:(CGPoint)location {
    UIMenu *menu = modelMenu();
    if (!menu) return nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) { return menu; }];
}
@end

static void attachModelMenu(UIView *connect) {
    if (!connect || objc_getAssociatedObject(connect, &kModelMenuKey)) return;
    SGRModelMenu *menu = [SGRModelMenu new];
    // The interaction holds its delegate weakly.
    objc_setAssociatedObject(connect, &kModelMenuKey, menu, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [connect addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:menu]];
}

UIView *SGRPlayerConnectGlyphIn(UIView *host, UIView *connect) {
    attachModelMenu(connect);
    [connect layoutIfNeeded];
    UIView *glyph = connectGlyphIn(connect);
    static NSUInteger lookedAgain;   // a Connect with no glyph at all is left alone after this many
    if (glyph) lookedAgain = 0;
    if (connect && !glyph && routeActive() && lookedAgain++ < 20) {
        __weak UIView *weakHost = host;
        dispatch_async(dispatch_get_main_queue(), ^{ if (routeActive()) [weakHost setNeedsLayout]; });
    }
    SGForEachView(connect, ^(UIView *view) {
        if ([view isKindOfClass:UILabel.class] || [NSStringFromClass(view.class) containsString:@"MarqueeLabel"]) {
            if ([view respondsToSelector:@selector(text)]) {
                NSString *text = ((UILabel *)view).text, *last = objc_getAssociatedObject(view, &kConnectNameKey);
                if (text != last && ![text isEqual:last]) {
                    objc_setAssociatedObject(view, &kConnectNameKey, text, OBJC_ASSOCIATION_COPY_NONATOMIC);
                    dispatch_async(dispatch_get_main_queue(), ^{ updateRemote(); });
                }
            }
            SGRVanish(view);
        }
    });
    if (glyph) standInForConnect((UIImageView *)glyph);
    return glyph;
}
