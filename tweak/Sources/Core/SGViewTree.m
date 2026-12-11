#import "SGViewTree.h"
#import "SGGlass.h"
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <os/lock.h>

static NSString *fileprivateKey(const char *name) {
    const char *marker = strstr(name, "P33_");
    if (!marker) return nil;
    const char *hash = marker + strlen("P33_");
    if (strspn(hash, "0123456789abcdefABCDEF") < 32 || hash[32] < '0' || hash[32] > '9') return nil;
    return [NSString stringWithFormat:@"%.*s%s", (int)(hash - name), name, hash + 32];
}

static BOOL inherits(Class cls, Class base) {
    for (Class ancestor = cls; ancestor; ancestor = class_getSuperclass(ancestor))
        if (ancestor == base) return YES;
    return NO;
}

Class SGFileprivateViewClass(const char *exactName, Class base) {
    Class cls = objc_lookUpClass(exactName);
    if (cls) return inherits(cls, base) ? cls : Nil;
    // All these Swift views live in Spotify's main executable. Do not realize the
    // system's classes or rescan the image for each hook that needs the fallback.
    static NSDictionary<NSString *, NSArray<NSString *> *> *index;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *names = [NSMutableDictionary dictionary];
        unsigned count = 0;
        const char **list = objc_copyClassNamesForImage(_dyld_get_image_name(0), &count);
        for (unsigned i = 0; i < count; ++i) {
            NSString *key = fileprivateKey(list[i]);
            if (!key) continue;
            if (!names[key]) names[key] = [NSMutableArray array];
            [names[key] addObject:@(list[i])];
        }
        free(list);
        index = names;
    });
    // Same-named classes can sit in other files; only one of the expected kind may stand in.
    Class found = Nil;
    for (NSString *name in index[fileprivateKey(exactName)]) {
        Class candidate = objc_lookUpClass(name.UTF8String);
        if (!inherits(candidate, base)) continue;
        if (found) return Nil;
        found = candidate;
    }
    return found;
}

void SGForEachView(UIView *view, void (^fn)(UIView *)) {
    fn(view);
    for (UIView *sub in view.subviews) SGForEachView(sub, fn);
}

CGRect SGFrameIn(UIView *view, UIView *target) {
    return [view.superview convertRect:view.frame toView:target];
}

UITableView *SGTableIn(UIView *view, NSInteger remainingDepth) {
    if ([view isKindOfClass:UITableView.class]) return (UITableView *)view;
    if (remainingDepth < 0) return nil;
    for (UIView *child in view.subviews) {
        UITableView *table = SGTableIn(child, remainingDepth - 1);
        if (table) return table;
    }
    return nil;
}

BOOL SGIsInside(UIView *view, UIView *root) {
    if (!root) return NO;
    for (UIView *v = view; v; v = v.superview) {
        if (SGIsGlassSurface(v)) return NO;
        if (v == root) return YES;
    }
    return NO;
}

BOOL SGShownUnder(UIView *view, UIView *root) {
    for (UIView *v = view; v && v != root; v = v.superview) {
        if (v.hidden) return NO;
    }
    return YES;
}

BOOL SGIsRow(UIView *view) {
    return [view isKindOfClass:UIStackView.class] && view.bounds.size.width > 200 && ((UIStackView *)view).arrangedSubviews.count >= 2;
}

UIView *SGFirstView(UIView *view, BOOL (^match)(UIView *view)) {
    if (!view) return nil;
    if (match(view)) return view;
    for (UIView *sub in view.subviews) {
        UIView *found = SGFirstView(sub, match);
        if (found) return found;
    }
    return nil;
}

UIStackView *SGRowIn(UIView *host) {
    return (UIStackView *)SGFirstView(host, ^BOOL(UIView *v) { return SGIsRow(v); });
}

typedef NS_ENUM(NSUInteger, SGNameTest) { SGContains, SGEndsWith, SGEquals, SGStartsWith, SGNameTestCount };

static BOOL classAnswer(Class cls, NSString *marker, SGNameTest test) {
    if (!cls || !marker) return NO;
    static CFMutableDictionaryRef caches[SGNameTestCount];
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    const void *key = (__bridge const void *)marker, *type = (__bridge const void *)cls;
    os_unfair_lock_lock(&lock);
    CFMutableDictionaryRef cache = caches[test];
    if (!cache) caches[test] = cache = CFDictionaryCreateMutable(NULL, 0, NULL, &kCFTypeDictionaryValueCallBacks);
    CFMutableDictionaryRef answers = (CFMutableDictionaryRef)CFDictionaryGetValue(cache, key);
    if (!answers) {
        answers = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
        CFDictionarySetValue(cache, key, answers);
        CFRelease(answers);
    }
    const void *answer = CFDictionaryGetValue(answers, type);
    os_unfair_lock_unlock(&lock);
    if (answer) return answer == kCFBooleanTrue;

    // Class realization and string operations may run arbitrary ObjC code; never hold the lock for them.
    NSString *name = NSStringFromClass(cls);
    BOOL matches = test == SGContains ? [name containsString:marker] :
                   test == SGEndsWith ? [name hasSuffix:marker] :
                   test == SGEquals ? [name isEqualToString:marker] : [name hasPrefix:marker];
    os_unfair_lock_lock(&lock);
    CFDictionarySetValue(answers, type, matches ? kCFBooleanTrue : kCFBooleanFalse);
    os_unfair_lock_unlock(&lock);
    return matches;
}

BOOL SGClassNamed(Class cls, NSString *marker) { return classAnswer(cls, marker, SGContains); }
BOOL SGClassEndsWith(Class cls, NSString *suffix) { return classAnswer(cls, suffix, SGEndsWith); }
BOOL SGClassIs(Class cls, NSString *name) { return classAnswer(cls, name, SGEquals); }
BOOL SGClassStartsWith(Class cls, NSString *prefix) { return classAnswer(cls, prefix, SGStartsWith); }

BOOL SGHasClass(UIView *root, NSString *marker) {
    return SGFirstView(root, ^BOOL(UIView *v) { return SGClassNamed(v.class, marker); }) != nil;
}

@interface SGWeakBox : NSObject
@property (nonatomic, weak) UIView *value;
@end

@implementation SGWeakBox
@end

UIView *SGFindRemembered(UIView *root, const void *key, BOOL (^match)(UIView *view)) {
    if (!root) return nil;
    SGWeakBox *box = objc_getAssociatedObject(root, key);
    UIView *cached = box.value;
    if (cached && match(cached) && [cached isDescendantOfView:root]) return cached;
    UIView *found = SGFirstView(root, match);
    if (!found) return nil;
    if (!box) {
        box = [SGWeakBox new];
        objc_setAssociatedObject(root, key, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    box.value = found;
    return found;
}

UIView *SGFindIdentifier(UIView *root, NSString *prefix, const void *key) {
    return SGFindRemembered(root, key, ^BOOL(UIView *v) { return [v.accessibilityIdentifier hasPrefix:prefix]; });
}

BOOL SGKeepsColor(UIView *view) {
    return [view isKindOfClass:UIImageView.class] || [view isKindOfClass:UILabel.class] || view.bounds.size.height <= 4;
}

static void stripBackgrounds(UIView *view) {
    if (SGIsGlassSurface(view)) return;
    Class cls = view.class;
    // The karaoke views paint nothing to strip and hold a label for every word in sight.
    if (SGClassNamed(cls, @"SGRKaraoke")) return;
    if (!SGKeepsColor(view)) view.layer.backgroundColor = NULL;
    if ([view.layer isKindOfClass:CAGradientLayer.class] || SGClassNamed(cls, @"GradientView")) view.hidden = YES;
    for (CALayer *layer in view.layer.sublayers) {
        if ([layer isKindOfClass:CAGradientLayer.class]) layer.hidden = YES;
    }
    for (UIView *sub in view.subviews) stripBackgrounds(sub);
}

void SGStripBackgrounds(UIView *view) {
    if (SGIsGlassPane(view.superview)) return;
    stripBackgrounds(view);
}

BOOL SGIsVisibleColor(CGColorRef color) {
    if (!color || CGColorGetAlpha(color) < 0.05) return NO;
    const CGFloat *c = CGColorGetComponents(color);
    size_t n = CGColorGetNumberOfComponents(color);
    CGFloat brightest = 0;
    for (size_t i = 0; i + 1 < n; i++) brightest = MAX(brightest, c[i]);
    return brightest > 0.08;
}

BOOL SGIsLightColor(CGColorRef color) {
    if (!color || CGColorGetAlpha(color) < 0.5) return NO;
    const CGFloat *c = CGColorGetComponents(color);
    size_t n = CGColorGetNumberOfComponents(color);
    for (size_t i = 0; i + 1 < n; i++) if (c[i] < 0.85) return NO;
    return YES;
}

// Lighter grays (#1F1F1F placeholders, #292929 cards) and translucent paint stay.
BOOL SGIsBaseSurface(CGColorRef color) {
    if (!color || CFGetTypeID(color) != CGColorGetTypeID() || CGColorGetAlpha(color) < 0.95) return NO;
    const CGFloat *c = CGColorGetComponents(color);
    size_t n = CGColorGetNumberOfComponents(color);
    if (n == 2) return c[0] <= 0.10;
    if (n < 3) return NO;
    return c[0] <= 0.10 && fabs(c[0] - c[1]) < 0.02 && fabs(c[1] - c[2]) < 0.02;
}

BOOL SGLooksLikeCard(UIView *view, CGColorRef color) {
    CGSize size = view.bounds.size;
    return size.height >= 40 && size.height <= 140 && size.width >= 200 && SGIsVisibleColor(color);
}

NSNotificationName const SGSceneActivityDidChangeNotification = @"spotifyglass.sceneActivityDidChange";

static char kDeferredRefreshesKey;
static BOOL sg_sceneAppInactive;
static NSHashTable *sg_inactiveScenes;
static NSHashTable<UIView *> *sg_deferredHosts;

static id sceneOfWindow(UIWindow *window) {
    return [window respondsToSelector:@selector(windowScene)] ? window.windowScene : nil;
}

static void flushAllOnHost(UIView *host) {
    if (!host || !SGViewForegroundActive(host)) return;
    NSMutableDictionary<NSValue *, void (^)(UIView *)> *pending = objc_getAssociatedObject(host, &kDeferredRefreshesKey);
    if (!pending.count) return;
    NSArray<void (^)(UIView *)> *blocks = pending.allValues;
    objc_setAssociatedObject(host, &kDeferredRefreshesKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [sg_deferredHosts removeObject:host];
    for (void (^refresh)(UIView *) in blocks) {
        if (!SGViewForegroundActive(host)) break;
        refresh(host);
    }
}

static void flushDeferredForScene(id scene) {
    if (!SGAppForegroundActive()) return;
    for (UIView *host in [sg_deferredHosts.allObjects copy]) {
        if (scene && sceneOfWindow(host.window) != scene) continue;
        flushAllOnHost(host);
    }
}

static void ensureSceneActivityObservers(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sg_inactiveScenes = [NSHashTable weakObjectsHashTable];
        sg_deferredHosts = [NSHashTable weakObjectsHashTable];
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        NSArray<NSNotificationName> *appEvents = @[
            UIApplicationWillResignActiveNotification,
            UIApplicationDidEnterBackgroundNotification,
            UIApplicationDidBecomeActiveNotification,
        ];
        for (NSNotificationName name in appEvents) {
            [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                BOOL active = [note.name isEqualToString:UIApplicationDidBecomeActiveNotification];
                dispatch_block_t apply = ^{
                    sg_sceneAppInactive = !active;
                    if (active) flushDeferredForScene(nil);
                    [NSNotificationCenter.defaultCenter postNotificationName:SGSceneActivityDidChangeNotification object:nil];
                };
                if (NSThread.isMainThread) apply();
                else dispatch_async(dispatch_get_main_queue(), apply);
            }];
        }
        NSArray<NSNotificationName> *sceneEvents = @[
            UISceneWillDeactivateNotification,
            UISceneDidEnterBackgroundNotification,
            UISceneDidDisconnectNotification,
            UISceneDidActivateNotification,
        ];
        for (NSNotificationName name in sceneEvents) {
            [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                id scene = note.object;
                if (!scene) return;
                BOOL active = [note.name isEqualToString:UISceneDidActivateNotification];
                dispatch_block_t apply = ^{
                    if (active) [sg_inactiveScenes removeObject:scene];
                    else [sg_inactiveScenes addObject:scene];
                    if (active) flushDeferredForScene(scene);
                    [NSNotificationCenter.defaultCenter postNotificationName:SGSceneActivityDidChangeNotification object:scene];
                };
                if (NSThread.isMainThread) apply();
                else dispatch_async(dispatch_get_main_queue(), apply);
            }];
        }
    });
}

__attribute__((constructor)) static void sgSceneActivityStart(void) {
    ensureSceneActivityObservers();
}

BOOL SGAppForegroundActive(void) {
    ensureSceneActivityObservers();
    UIApplication *app = UIApplication.sharedApplication;
    return !sg_sceneAppInactive && (!app || app.applicationState == UIApplicationStateActive);
}

BOOL SGViewForegroundActive(UIView *view) {
    ensureSceneActivityObservers();
    if (!view) return NO;
    UIWindow *window = view.window;
    if (!window || !SGAppForegroundActive()) return NO;
    id scene = sceneOfWindow(window);
    if (!scene) return YES;
    if ([sg_inactiveScenes containsObject:scene]) return NO;
    if ([scene respondsToSelector:@selector(activationState)] &&
        [(UIScene *)scene activationState] != UISceneActivationStateForegroundActive) return NO;
    return YES;
}

void SGViewDeferRefresh(UIView *host, const void *key, void (^refresh)(UIView *host)) {
    ensureSceneActivityObservers();
    if (!host || !key || !refresh) return;
    NSMutableDictionary<NSValue *, void (^)(UIView *)> *pending = objc_getAssociatedObject(host, &kDeferredRefreshesKey);
    if (!pending) {
        pending = [NSMutableDictionary dictionaryWithCapacity:2];
        objc_setAssociatedObject(host, &kDeferredRefreshesKey, pending, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    pending[[NSValue valueWithPointer:key]] = [refresh copy];
    [sg_deferredHosts addObject:host];
}

void SGViewClearPendingRefresh(UIView *host, const void *key) {
    if (!host || !key) return;
    NSMutableDictionary<NSValue *, void (^)(UIView *)> *pending = objc_getAssociatedObject(host, &kDeferredRefreshesKey);
    if (!pending.count) return;
    [pending removeObjectForKey:[NSValue valueWithPointer:key]];
    if (!pending.count) {
        objc_setAssociatedObject(host, &kDeferredRefreshesKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [sg_deferredHosts removeObject:host];
    }
}

void SGViewFlushPendingRefresh(UIView *host, const void *key) {
    ensureSceneActivityObservers();
    if (!host || !key || !SGViewForegroundActive(host)) return;
    NSMutableDictionary<NSValue *, void (^)(UIView *)> *pending = objc_getAssociatedObject(host, &kDeferredRefreshesKey);
    if (!pending.count) return;
    NSValue *box = [NSValue valueWithPointer:key];
    void (^refresh)(UIView *) = pending[box];
    if (!refresh) return;
    [pending removeObjectForKey:box];
    if (!pending.count) {
        objc_setAssociatedObject(host, &kDeferredRefreshesKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [sg_deferredHosts removeObject:host];
    }
    refresh(host);
}

static char kRedactsDiagnosticTextKey;

void SGViewSetRedactsDiagnosticText(UIView *view, BOOL redact) {
    if (!view) return;
    objc_setAssociatedObject(view, &kRedactsDiagnosticTextKey, redact ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

BOOL SGViewRedactsDiagnosticText(UIView *view) {
    return view ? [objc_getAssociatedObject(view, &kRedactsDiagnosticTextKey) boolValue] : NO;
}
