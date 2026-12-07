// SBTweaker Lite: an app-injectable subset of SBTweaker with no settings.
// Inject this dylib into a sideloaded app; inside that app it applies:
//   - Fast Copy (instant copy/paste menu)
//   - Fast Page Transitions, 0.01 s
//   - Fast Sheets, 0.01 s
//   - Instant keyboard show/hide, 0.01 s
// The values are fixed at compile time (see the constants below). Built with
// Logos' internal generator, so it needs no CydiaSubstrate/ElleKit.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <stdint.h>
#import <stdbool.h>
#import <math.h>
#import <QuartzCore/QuartzCore.h>

// Same bit layout as SBTweaker's published app state, fixed here instead.
#define SBT_APP_FAST_COPY          (1ULL << 0)
#define SBT_APP_PAGE_TRANSITIONS   (1ULL << 3)
#define SBT_APP_SHEETS             (1ULL << 4)
#define SBT_APP_SLIDE_SHIFT        16
#define SBT_APP_SHEETS_SHIFT       32
#define SBT_PAGE_TRANSITION_MS     10ULL   // 0.01 s
#define SBT_SHEETS_MS              10ULL   // 0.01 s
#define SBT_KEYBOARD_ENABLED       1
static const double kSBTKeyboardDuration = 0.01;  // seconds
static const double kNSMinDuration = 0.01, kNSMaxDuration = 1.0;
static const uint64_t sbt_cached_app_state =
    SBT_APP_FAST_COPY | SBT_APP_PAGE_TRANSITIONS | SBT_APP_SHEETS |
    (SBT_PAGE_TRANSITION_MS << SBT_APP_SLIDE_SHIFT) |
    (SBT_SHEETS_MS << SBT_APP_SHEETS_SHIFT);

// ------------------------------------------------------------- Fast Copy
// The copy/paste callout appears without UIKit's built-in delay (iOS 15;
// the class is absent on later versions, where the CALayer hook below still
// makes the edit menu's own animations instant).
%group FastCopy
%hook UITextSelectionView
- (void)showCalloutBarAfterDelay:(double)arg1 {
    %orig((sbt_cached_app_state & SBT_APP_FAST_COPY) ? 0 : arg1);
}
%end
%end

// ------------------------------------------------ fast page transitions
// and fast sheets: the transition runs as stock, and the Core Animation
// animations added while it is set up are sped up to fit the duration.

static double ns_durationFor(uint64_t feature) {
    uint64_t state = sbt_cached_app_state;
    if (!(state & feature)) return 0;
    uint64_t ms = (state >> SBT_APP_SLIDE_SHIFT) & 0xFFFF;
    // A state published before Fast Sheets had its own duration leaves its
    // bits empty; it then shares the page transition one as it used to.
    uint64_t sheetsMs = (state >> SBT_APP_SHEETS_SHIFT) & 0xFFFF;
    if (feature == SBT_APP_SHEETS && sheetsMs) ms = sheetsMs;
    if (ms == 0) return 0;
    return MIN(kNSMaxDuration, MAX(kNSMinDuration, ms / 1000.0));
}

static double ns_targetDuration(void) {
    return ns_durationFor(SBT_APP_PAGE_TRANSITIONS);
}

// A page transition and a sheet can overlap, so every open window is kept
// with its duration: clamping lasts until the last one closes, at the
// duration of the newest still open.
static BOOL ns_clamping = NO;
static double ns_clampDuration = 0;
static NSUInteger ns_clampToken = 0;
static NSMutableDictionary<NSNumber *, NSNumber *> *ns_clampWindows;

static void ns_updateClamp(void) {
    NSNumber *newest = [ns_clampWindows.allKeys valueForKeyPath:@"@max.self"];
    ns_clamping = newest != nil;
    if (newest) ns_clampDuration = ns_clampWindows[newest].doubleValue;
}

static BOOL ns_clampable(CAAnimation *anim) {
    // Only plain finite timing animations (and groups of them). Anything
    // else — iOS 26 Liquid Glass "match" animations (infinite by design),
    // emitters, repeating spinners — is left alone; speeding those up breaks
    // controls.
    if (![anim isKindOfClass:[CABasicAnimation class]] &&
        ![anim isKindOfClass:[CAKeyframeAnimation class]] &&
        ![anim isKindOfClass:[CAAnimationGroup class]]) return NO;
    if (!isfinite(anim.duration) || anim.duration > 2.0 || anim.speed <= 0) return NO;
    if (anim.repeatCount > 0 || anim.repeatDuration > 0 || anim.autoreverses) return NO;
    return YES;
}

static void ns_clampAnimation(CAAnimation *anim, CFTimeInterval target) {
    if (!ns_clampable(anim)) return;
    // Speed the animation up to fit instead of cutting it short, so a spring
    // still settles naturally at longer configured durations.
    // A duration of 0 means Core Animation's default of 0.25 s, not instant;
    // those used to be skipped and ran at full length.
    CFTimeInterval duration = anim.duration > 0 ? anim.duration : 0.25;
    CFTimeInterval active = duration / anim.speed;
    if (active > target) anim.speed = (float)(duration / target);
    // Drop delays too. A delayed animation (e.g. a navigation bar fade that
    // starts a little after the slide) otherwise shows its from-state until
    // the delay runs out — a one-frame flash once everything else is quick.
    // Delays inside a group are scaled by the group's speed already.
    if (anim.beginTime > 0) anim.beginTime = 0;
    if (anim.timeOffset != 0) anim.timeOffset = 0;
}

// Fast Copy, part two: the copy/paste menu also appears and disappears
// without its fade/zoom. Rather than hooking the presentation methods, which
// differ per iOS version, any animation added to a layer inside the menu's
// own views is made instant: UICalloutBar (iOS 15), _UIEditMenuContainerView
// and _UIEditMenuListView (iOS 16+).
static BOOL sbt_layer_in_edit_menu(CALayer *layer) {
    static Class classes[3];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        classes[0] = objc_getClass("UICalloutBar");
        classes[1] = objc_getClass("_UIEditMenuContainerView");
        classes[2] = objc_getClass("_UIEditMenuListView");
    });
    int depth = 0;
    for (CALayer *l = layer; l && depth < 12; l = l.superlayer, depth++) {
        id view = l.delegate;
        if (![view isKindOfClass:[UIView class]]) continue;
        for (int i = 0; i < 3; i++)
            if (classes[i] && [view isKindOfClass:classes[i]]) return YES;
    }
    return NO;
}

static const CFTimeInterval kSBTMenuDuration = 0.01;

// One hook for both features; installed in SpringBoard and apps.
%group Layer
%hook CALayer
- (void)addAnimation:(CAAnimation *)anim forKey:(NSString *)key {
    // Never mutate the caller's animation. Apps re-add animations read back
    // with animationForKey:, which are read-only, and Core Animation refuses
    // property changes on an animation it already owns: the setter throws an
    // uncaught ObjC exception that aborts the host process (Signal, WhatsApp,
    // the App Store, PingID; Spotify from -[CALayer _display]).
    //
    // A fresh copy is always mutable, and addAnimation:forKey: copies the
    // animation itself, so no caller can depend on this object's identity.
    // The @try is belt and braces: this runs in every app, and a throw here
    // kills that app rather than just losing the optimisation.
    // With nothing switched on this is two reads; the walk up to the edit
    // menu is only made for an animation that could be changed at all.
    if (anim && (ns_clamping || (sbt_cached_app_state & SBT_APP_FAST_COPY)) && [NSThread isMainThread]) {
        CFTimeInterval target = 0;
        if (ns_clamping)
            target = ns_clampDuration;
        else if (ns_clampable(anim) && sbt_layer_in_edit_menu(self))
            target = kSBTMenuDuration;
        if (target > 0 && ns_clampable(anim)) {
            @try {
                CAAnimation *mutable_ = [anim copy];
                if (mutable_) {
                    ns_clampAnimation(mutable_, target);
                    anim = mutable_;
                }
            } @catch (__unused NSException *e) {
                static dispatch_once_t once;
                dispatch_once(&once, ^{
                    NSLog(@"[SBT:LAYER] animation refused mutation, left untouched");
                });
            }
        }
    }
    %orig(anim, key);
}
%end
%end

%group NoSlide

// Main thread only, like the layer hook that reads the state; 0 opens nothing.
static NSUInteger ns_startClamp(double duration) {
    if (![NSThread isMainThread]) return 0;
    if (!ns_clampWindows) ns_clampWindows = [NSMutableDictionary dictionary];
    NSUInteger token = ++ns_clampToken;
    ns_clampWindows[@(token)] = @(duration);
    ns_updateClamp();
    return token;
}

static void ns_endClamp(NSUInteger token) {
    if (!token || !ns_clampWindows[@(token)]) return;
    [ns_clampWindows removeObjectForKey:@(token)];
    ns_updateClamp();
}

static void ns_cancelClamps(void) {
    [ns_clampWindows removeAllObjects];
    ns_updateClamp();
}

// Called when a transition's animator actually runs. A swipe-back is
// interactive and is never touched, so it tracks the finger and can still be
// cancelled — that also cancels a window opened by the push/pop hooks.
// Otherwise clamping stays on at least for the rest of this run-loop turn,
// which covers the whole synchronous transition setup.
static void ns_beginClamp(id<UIViewControllerContextTransitioning> ctx) {
    if (!ctx) return;
    if ([ctx isInteractive]) { ns_cancelClamps(); return; }
    if (ns_clamping) return;
    double d = ns_targetDuration();
    if (d <= 0) return;
    NSUInteger token = ns_startClamp(d);
    dispatch_async(dispatch_get_main_queue(), ^{ ns_endClamp(token); });
}

static BOOL ns_gestureActive(UIGestureRecognizer *gr) {
    UIGestureRecognizerState st = gr.state;
    return st == UIGestureRecognizerStateBegan || st == UIGestureRecognizerStateChanged;
}

// App-agnostic window: from an animated push/pop until the navigation
// controller's transition completes. This catches transitions whose animator
// can't be hooked — WhatsApp returns its own animator through a forwarding
// delegate proxy. UIKit starts the transition a layout pass after push/pop
// returns, so a single run-loop turn would be too short here.
static void ns_clampNavTransition(UINavigationController *nc) {
    if (ns_gestureActive(nc.interactivePopGestureRecognizer)) return;
    id<UIViewControllerTransitionCoordinator> tc = nc.transitionCoordinator;
    if (!tc || !tc.isAnimated || tc.isInteractive) return;
    double d = ns_targetDuration();
    if (d <= 0) return;
    NSUInteger token = ns_startClamp(d);
    [tc animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> c) {
        ns_endClamp(token);
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((d + 1.0) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ ns_endClamp(token); });
}

static char kNSDecidedKey;

// The first time UIKit consults the stock transition decides.
static void ns_decide(id transition, id<UIViewControllerContextTransitioning> ctx) {
    if (objc_getAssociatedObject(transition, &kNSDecidedKey)) return;
    objc_setAssociatedObject(transition, &kNSDecidedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ns_beginClamp(ctx);
}

static NSTimeInterval ns_cappedDuration(NSTimeInterval d, id<UIViewControllerContextTransitioning> ctx) {
    if (!ctx || [ctx isInteractive]) return d;
    double target = ns_targetDuration();
    return target > 0 ? MIN(d, target) : d;
}

// ------------------------- app-provided transitions behind a real delegate
//
// Animator classes are only known at runtime, so they are hooked as they
// show up: first the navigation delegate's class, then every animator class
// it returns. Each replacement is a block that captures the exact original
// IMP of the class it was installed on, so subclass/superclass pairs that
// both get hooked and call super never recurse into each other.

static NSMutableSet<NSValue *> *ns_hooked;

static Class ns_definingClass(Class cls, SEL sel) {
    for (Class c = cls; c; c = class_getSuperclass(c)) {
        unsigned int n = 0;
        Method *list = class_copyMethodList(c, &n);
        BOOL found = NO;
        for (unsigned int i = 0; i < n && !found; i++)
            found = method_getName(list[i]) == sel;
        free(list);
        if (found) return c;
    }
    return Nil;
}

static void ns_hookOnce(Class cls, SEL sel, id (^makeBlock)(IMP orig)) {
    Class def = ns_definingClass(cls, sel);
    if (!def || def == objc_getClass("_UINavigationParallaxTransition")) return;
    NSValue *key = [NSValue valueWithPointer:(__bridge const void *)def];
    @synchronized (ns_hooked) {
        if ([ns_hooked containsObject:key]) return;
        [ns_hooked addObject:key];
    }
    Method m = class_getInstanceMethod(def, sel);
    method_setImplementation(m, imp_implementationWithBlock(makeBlock(method_getImplementation(m))));
}

static void ns_hookAnimatorClass(Class cls) {
    ns_hookOnce(cls, @selector(animateTransition:), ^id(IMP orig) {
        return ^(id me, id<UIViewControllerContextTransitioning> ctx) {
            ns_beginClamp(ctx);
            ((void (*)(id, SEL, id))orig)(me, @selector(animateTransition:), ctx);
        };
    });
    ns_hookOnce(cls, @selector(interruptibleAnimatorForTransition:), ^id(IMP orig) {
        return ^id(id me, id<UIViewControllerContextTransitioning> ctx) {
            ns_beginClamp(ctx);
            return ((id (*)(id, SEL, id))orig)(me, @selector(interruptibleAnimatorForTransition:), ctx);
        };
    });
    ns_hookOnce(cls, @selector(transitionDuration:), ^id(IMP orig) {
        return ^NSTimeInterval(id me, id<UIViewControllerContextTransitioning> ctx) {
            return ns_cappedDuration(((NSTimeInterval (*)(id, SEL, id))orig)(me, @selector(transitionDuration:), ctx), ctx);
        };
    });
}

static void ns_hookNavigationDelegateClass(Class cls) {
    SEL sel = @selector(navigationController:animationControllerForOperation:fromViewController:toViewController:);
    ns_hookOnce(cls, sel, ^id(IMP orig) {
        return ^id(id me, UINavigationController *nc, UINavigationControllerOperation op,
                   UIViewController *from, UIViewController *to) {
            id animator = ((id (*)(id, SEL, id, UINavigationControllerOperation, id, id))orig)(me, sel, nc, op, from, to);
            if (animator) ns_hookAnimatorClass(object_getClass(animator));
            return animator;
        };
    });
}

%hook UINavigationController
- (void)setDelegate:(id<UINavigationControllerDelegate>)delegate {
    %orig;
    if (delegate) ns_hookNavigationDelegateClass(object_getClass(delegate));
}
- (void)pushViewController:(UIViewController *)vc animated:(BOOL)animated {
    %orig;
    if (animated) ns_clampNavTransition(self);
}
- (UIViewController *)popViewControllerAnimated:(BOOL)animated {
    UIViewController *r = %orig;
    if (animated) ns_clampNavTransition(self);
    return r;
}
- (NSArray *)popToViewController:(UIViewController *)vc animated:(BOOL)animated {
    NSArray *r = %orig;
    if (animated) ns_clampNavTransition(self);
    return r;
}
- (NSArray *)popToRootViewControllerAnimated:(BOOL)animated {
    NSArray *r = %orig;
    if (animated) ns_clampNavTransition(self);
    return r;
}
- (void)setViewControllers:(NSArray *)vcs animated:(BOOL)animated {
    %orig;
    if (animated) ns_clampNavTransition(self);
}
%end

// UIKit's stock push/pop animator. iOS 15-17 size the slide and the
// navigation bar animation from transitionDuration:.
%hook _UINavigationParallaxTransition
- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)ctx {
    NSTimeInterval original = %orig;
    return ns_cappedDuration(original, ctx);
}
- (void)animateTransition:(id<UIViewControllerContextTransitioning>)ctx {
    ns_decide(self, ctx);
    %orig;
}
- (id<UIViewImplicitlyAnimating>)interruptibleAnimatorForTransition:(id<UIViewControllerContextTransitioning>)ctx {
    ns_decide(self, ctx);
    return %orig;
}
- (void)animationEnded:(BOOL)completed {
    objc_setAssociatedObject(self, &kNSDecidedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig;
}
%end

// ------------------------------------------------ fast sheets
//
// Modal presentations — the share sheet and the AirDrop page it opens,
// compose screens, alerts, full-screen modals — slide up and down through
// presentViewController:/dismissViewControllerAnimated:. The same clamp window
// as a page transition covers them: from the call until UIKit runs the
// completion (3 s at most, which also spans the wait while iOS starts the
// share sheet process). Swipe-to-dismiss is interactive and never goes through
// dismissViewControllerAnimated:, so it is untouched.

static void (^ns_clampedCompletion(void (^completion)(void)))(void) {
    double d = ns_durationFor(SBT_APP_SHEETS);
    if (d <= 0) return nil;
    NSUInteger token = ns_startClamp(d);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ ns_endClamp(token); });
    return ^{
        ns_endClamp(token);
        if (completion) completion();
    };
}

%hook UIViewController
- (void)presentViewController:(UIViewController *)vc animated:(BOOL)animated completion:(void (^)(void))completion {
    // UIKit refuses (without calling completion) while this controller is
    // already presenting something that is not on its way out.
    UIViewController *current = self.presentedViewController;
    BOOL willPresent = vc && (!current || current.isBeingDismissed);
    void (^wrapped)(void) = (animated && willPresent) ? ns_clampedCompletion(completion) : nil;
    %orig(vc, animated, wrapped ?: completion);
}

- (void)dismissViewControllerAnimated:(BOOL)animated completion:(void (^)(void))completion {
    // Only when there is something to dismiss: presented by us, or presented.
    BOOL willDismiss = self.presentedViewController || self.presentingViewController;
    void (^wrapped)(void) = (animated && willDismiss) ? ns_clampedCompletion(completion) : nil;
    %orig(animated, wrapped ?: completion);
}
%end

%end // NoSlide

static double sbt_keyboard_duration(void) {
    return SBT_KEYBOARD_ENABLED ? kSBTKeyboardDuration : 0;
}

// ------------------------------------------------ fast keyboard
//
// The keyboard's slide is a set of spring animations UIKit adds in the app's
// process (on UIInputSetHostView in the keyboard window, and on the
// placeholder in the text effects window), a few milliseconds before the
// keyboard notifications are posted. Two things make it fast:
//
// - The window that starts a keyboard animation opens the same clamp window
//   as a page transition before UIKit adds anything: every
//   UIInputViewAnimationStyle launchAnimation:... (the base class and the
//   subclasses that replace it, which differ per iOS version) and the window
//   controller's moveFromPlacement:... (UIInputWindowController up to iOS 18,
//   UITrackingElementWindowController later). Only classes that implement the
//   method themselves are hooked, and only the ones that exist.
// - UIInputViewAnimationStyle's duration is capped, which is also the
//   duration the keyboard notifications report, so apps that move their own
//   views along (a chat's input bar) use it too.
//
// The window stays open until DidShow/DidHide/DidChangeFrame, or 1 s, so
// what the app animates from the notifications is sped up as well. An
// interactive dismissal (dragging the keyboard down in a scroll view) still
// tracks the finger.

%group Keyboard
%hook UIInputViewAnimationStyle
- (double)duration {
    double original = %orig;
    double d = sbt_keyboard_duration();
    return (d > 0 && original > d) ? d : original;
}
%end
%end

static NSUInteger sbt_keyboard_token = 0;

static void sbt_keyboard_end(void) {
    ns_endClamp(sbt_keyboard_token);
    sbt_keyboard_token = 0;
}

static void sbt_keyboard_begin(void) {
    if (sbt_keyboard_token) return;  // one window per show/hide
    double d = sbt_keyboard_duration();
    if (d <= 0) return;
    NSUInteger token = ns_startClamp(d);
    sbt_keyboard_token = token;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ns_endClamp(token);
        if (sbt_keyboard_token == token) sbt_keyboard_token = 0;
    });
}

static BOOL sbt_class_defines(Class cls, SEL sel) {
    unsigned int n = 0;
    Method *list = class_copyMethodList(cls, &n);
    BOOL found = NO;
    for (unsigned int i = 0; i < n && !found; i++) found = method_getName(list[i]) == sel;
    free(list);
    return found;
}

typedef void (*sbt_launch_imp)(id, SEL, id, id, id, id, BOOL);
typedef void (*sbt_move_imp)(id, SEL, id, id, id, id);

static void sbt_hook_keyboard_launch(const char *className) {
    Class cls = objc_getClass(className);
    SEL sel = @selector(launchAnimation:afterStarted:completion:forHost:fromCurrentPosition:);
    if (!cls || !sbt_class_defines(cls, sel)) return;
    Method m = class_getInstanceMethod(cls, sel);
    sbt_launch_imp orig = (sbt_launch_imp)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(
        ^(id me, id animations, id afterStarted, id completion, id host, BOOL fromCurrent) {
            sbt_keyboard_begin();
            orig(me, sel, animations, afterStarted, completion, host, fromCurrent);
        }));
}

static void sbt_hook_keyboard_move(const char *className) {
    Class cls = objc_getClass(className);
    SEL sel = @selector(moveFromPlacement:toPlacement:starting:completion:);
    if (!cls || !sbt_class_defines(cls, sel)) return;
    Method m = class_getInstanceMethod(cls, sel);
    sbt_move_imp orig = (sbt_move_imp)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(
        ^(id me, id from, id to, id starting, id completion) {
            sbt_keyboard_begin();
            orig(me, sel, from, to, starting, completion);
        }));
}

static void sbt_watch_keyboard(void) {
    sbt_hook_keyboard_launch("UIInputViewAnimationStyle");
    sbt_hook_keyboard_launch("_UIViewControllerKeyboardAnimationStyle");
    sbt_hook_keyboard_launch("_UIKeyboardAnimatorAnimationStyle");
    sbt_hook_keyboard_move("UIInputWindowController");
    sbt_hook_keyboard_move("UITrackingElementWindowController");

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    // WillChangeFrame comes first (before WillShow/WillHide), and apps often
    // animate from it.
    for (NSNotificationName n in @[UIKeyboardWillChangeFrameNotification,
                                   UIKeyboardWillShowNotification,
                                   UIKeyboardWillHideNotification])
        [nc addObserverForName:n object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            sbt_keyboard_begin();
        }];
    for (NSNotificationName n in @[UIKeyboardDidShowNotification, UIKeyboardDidHideNotification,
                                   UIKeyboardDidChangeFrameNotification])
        [nc addObserverForName:n object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            // After this turn, so animations started by later observers of
            // the same notification are still caught.
            dispatch_async(dispatch_get_main_queue(), ^{ sbt_keyboard_end(); });
        }];
}

%ctor {
    if (![[NSBundle mainBundle] bundleIdentifier]) return;
    %init(FastCopy);
    %init(Layer);
    ns_hooked = [NSMutableSet set];
    %init(NoSlide);
    %init(Keyboard);
    sbt_watch_keyboard();
}
