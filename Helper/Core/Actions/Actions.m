//
// --------------------------------------------------------------------------
// Actions.m
// Created for Mac Mouse Fix (https://github.com/noah-nuebling/mac-mouse-fix)
// Created by Noah Nuebling in 2020
// Licensed under the MMF License (https://github.com/noah-nuebling/mac-mouse-fix/blob/master/License)
// --------------------------------------------------------------------------
//

#import "Actions.h"
#import "TouchSimulator.h"
#import "SharedUtility.h"
#import "ModificationUtility.h"
#import "HelperUtility.h"
#import "Modifiers.h"
#import "Remap.h"
#import "Constants.h"

#import "Logging.h"
/*
@import Carbon;
#import "CGSHotKeys.h"
*/
#import "SymbolicHotKeys.h"
#import <Carbon/Carbon.h>
#import "GlobalEventTapThread.h"

/// Forward declarations
static void setModifierHeld(CGEventFlags modifierFlags, BOOL down);

@implementation Actions

+ (void)executeActionArray:(NSArray *)actionArray phase:(MFActionPhase)phase {
    
    DDLogDebug(@"Executing action array: %@, phase: %@", actionArray, @(phase));

    for (NSDictionary *actionDict in actionArray) {

        MFStringConstant actionType = actionDict[kMFActionDictKeyType];

        if ([actionType isEqualToString:kMFActionDictTypeModifier]) {

            /// Hold a keyboard modifier (⌘ ⌥ ⌃ ⇧) down for as long as the button is held down.
            ///     This is the one action type that handles the button-down and button-up phases separately:
            ///     we press the modifier(s) on `kMFActionPhaseStart` and release them on `kMFActionPhaseEnd`.
            ///     (`Buttons.swift` guarantees a matching End phase for every Start phase – see its `onRelease` handling.)
            ///     For `kMFActionPhaseCombined` (which carries no separate release) we do a quick press-release so we never leave a key stuck down.

            CGEventFlags flags = (CGEventFlags)((NSNumber *)actionDict[kMFActionDictKeyModifierVariantModifierFlags]).unsignedLongLongValue;

            DDLogInfo(@"Modifier action: phase=%ld flags=%llu", (long)phase, (unsigned long long)flags);

            if (phase == kMFActionPhaseStart) {
                setModifierHeld(flags, true);
            } else if (phase == kMFActionPhaseEnd) {
                setModifierHeld(flags, false);
            } else if (phase == kMFActionPhaseCombined) {
                setModifierHeld(flags, true);
                setModifierHeld(flags, false);
            }

            continue;
        }

        /// Every other action type is a 'oneshot' effect: it fires on the start (or combined) phase and does nothing on release.
        if (phase == kMFActionPhaseEnd) {
            continue; /// TODO: Implement separate button-down/button-up handling for the other action types, too.
        }

        if ([actionType isEqualToString:kMFActionDictTypeSymbolicHotkey]) {
            
            MFSymbolicHotkey shk = ((NSNumber *)actionDict[kMFActionDictKeyGenericVariant]).intValue;
            [SymbolicHotKeys post:(CGSSymbolicHotKey)shk];
            
        } else if ([actionType isEqualToString:kMFActionDictTypeNavigationSwipe]) {
            
            /// Universal Back and Forward
            ///     See `Universal Back and Forward.md`
            ///     Implementation Notes:
            ///         - This is similar to the hack in Scroll.m where we zoom more for `org.chromium.Chromium` and other chromium browsers.
            ///         - HACK: [Aug 2025] We consider this a 'hack' since we're getting the bundleID of the app under the mouse pointer in a slow, hacky way without any caching, since we don't have a 'proper' way to doing app-specific stuff, yet. (Began working on that in the`app-specific` branch IIRC)
            ///     TODOs:
            ///         - TODO: Rename the kMF constants to reflect that this is about going Back and Forward, not about navigationSwipes.
            ///             [Aug 2025] Not doing that for the 3.0.6 hotfix, since it would require increasing the config-version, and I'm too lazy for that.
            ///     Bugs:
            ///         - macOS `Mouse Shortcuts` interfere if we simulate MB 4/5.
            ///             See: https://github.com/noah-nuebling/mac-mouse-fix/issues/1521
            ///             Solution Ideas: - Send at different eventTap - User feedback ala Swish - Simulate navigationSwipes where possible - Some other hacks to keep macOS from diverting the events.
            ///
            
            /// Dispatch to mainThread
            ///     [Aug 2025] Run on the mainThread since `MFEmulateNSMenuItemRemapping()` uses TIS API stuff which wants to run on the mainThread. (And this method is called by Buttons.swift which seems to call on the mainThread for some triggers (observed: .release), but calls on `com.nuebling.mac-mouse-fix.buttons` queue for other triggers (observed: .levelExpired))
            ///         Idea: Perhaps we could optimize by only dispatching to mainThread if we really end up calling TIS APIs.
            dispatch_async(dispatch_get_main_queue(), ^{
            
                #define fail() ({ assert(false); goto endof_universalBackForward; })       /** [Aug 2025] We'll catch the failures during development, so simple is fine */
                {
                    NSString *dirString = actionDict[kMFActionDictKeyGenericVariant];
                    BOOL isleft  = [dirString isEqualToString: kMFNavigationSwipeVariantLeft];
                    BOOL isright = [dirString isEqualToString: kMFNavigationSwipeVariantRight];
                
                    if (phase == kMFActionPhaseEnd)     fail(); /// [Aug 2025] We'll have to update this when we support separate handling of button-up and button-down events
                    if (!(isleft || isright))           fail(); /// [Aug 2025] `kMFNavigationSwipeVariantUp` and `kMFNavigationSwipeVariantDown` are no longer supported (and they were never used AFAIK. `kMFActionDictTypeNavigationSwipe` serves as 'Universal Back and Forward' now. (We should rename it.)
                    
                    /// Choose the `bfmethod`
                    ///     Mnemonic: (method) for going (b)ack and (f)orward
                    
                    NSString *bundleID = [HelperUtility appUnderMousePointerWithEvent: NULL].bundleIdentifier; /// [Aug 2025] Should we query frontmost app or app-under-mouse-pointer? I think navigation swipes only work when the app is frontmost *and* the mouse pointer is over the desired view. Meanwhile the keyboard shortcuts dont depend on mouse pointer position.
                    #define isbundle(bundleid)  [bundleID hasPrefix: @bundleid]                             /** [Aug 2025] Using `hasPrefix:` to also catch other release channels like "com.google.Chrome.canary", or maybe forks that didn't bother to change the bundleID. (?) */
                    {
                        /// Fallback if we can't retrieve a bundleID
                        ///     Note: [Aug 2025] Not sure when this occurs. Maybe non-app executables or certain cross-platform apps? `bfmethod_mouseButton` seems most useful.
                        if (bundleID == nil || bundleID.length == 0)    goto bfmethod_mouseButton;
                        
                        /// navigationSwipe overrides from linearmouse
                        ///     Note: linearmouse uses navigationSwipes for Firefox, but Firefox supports MB 4/5 now. (See `https://stackoverflow.com/a/68532003`). [Aug 2025]
                        if (isbundle("com.operasoftware.Opera"))        goto bfmethod_navigationSwipe;
                        if (isbundle("com.binarynights.ForkLift"))      goto bfmethod_navigationSwipe;
                        
                        /// From mac-mouse-fix issues
                        if (isbundle("org.zotero.zotero"))              goto bfmethod_commandBracket;   /// Behaves like `bfmethod_commandBracket` in Preview when viewing PDFs. [Aug 2025]
                        if (isbundle("com.apple.systempreferences"))    goto bfmethod_commandBracket;
                        if (isbundle("com.apple.AppStore"))             goto bfmethod_commandBracket;
                        if (isbundle("com.adobe.Acrobat.Pro"))          goto bfmethod_commandLeftRightArrow; /// In Acrobat, `bfmethod_commandLeftRightArrow` behaves like `bfmethod_commandBracket` in Preview. Seems pretty useful. [Aug 2025]
                        
                        /// Other
                        if (isbundle("dev.warp.Warp"))                  goto bfmethod_commandBracket;
                        
                        /// Other Apple
                        ///     Note: None of the modern Catalyst/SwiftUI Apple apps support navigationSwipes. Perhaps `bfmethod_commandBracket` should be the 'default' for them instead of `bfmethod_navigationSwipe`.
                        if (isbundle("com.apple.Music"))                goto bfmethod_commandBracket;
                        if (isbundle("com.apple.iCal"))                 goto bfmethod_commandLeftRightArrow;
                        if (isbundle("com.apple.AddressBook"))          goto bfmethod_commandBracket;
                        if (isbundle("com.apple.Notes"))                goto bfmethod_optionCommandBracket;
                        if (isbundle("com.apple.freeform"))             goto bfmethod_optionCommandBracket;
                        if (isbundle("com.apple.TV"))                   goto bfmethod_commandBracket;
                        if (isbundle("com.apple.iBooksX"))              goto bfmethod_commandBracket;
                        if (isbundle("com.apple.Preview"))              goto bfmethod_commandBracket;
                    
                        /// Default
                        if (isbundle("com.apple."))                     goto bfmethod_navigationSwipe; /// Default to navigation swipes for Apple apps
                        else                                            goto bfmethod_mouseButton;     /// Default to MB 4/5 simulation for non-apple apps
                    }
                    #undef isbundle
                    
                    /// Define the `bfmethods`
                    
                    #define bfmethod(bfmethod_label) \
                        goto endof_bfmethods; bfmethod_label: {}; DDLogDebug(@"Actions.m: NavigationSwipe: Posting " #bfmethod_label);
                    {
                        bfmethod(bfmethod_mouseButton) {
                            if (isleft)     [ModificationUtility postMouseButtonClicks: 4 nOfClicks: 1];
                            else            [ModificationUtility postMouseButtonClicks: 5 nOfClicks: 1];
                        }
                        bfmethod(bfmethod_navigationSwipe) {
                            if (isleft)     [TouchSimulator postNavigationSwipeEventWithDirection: kIOHIDSwipeLeft];
                            else            [TouchSimulator postNavigationSwipeEventWithDirection: kIOHIDSwipeRight];
                        }
                        bfmethod(bfmethod_commandBracket) {
                            MFVKCAndFlags *shortcut = MFEmulateNSMenuItemRemapping((isleft ? kVK_ANSI_LeftBracket : kVK_ANSI_RightBracket), kCGEventFlagMaskCommand);
                            postKeyboardShortcut(shortcut.vkc,  (CGSModifierFlags)shortcut.modifierMask);
                        }
                        bfmethod(bfmethod_commandLeftRightArrow) {
                            if (isleft)     postKeyboardShortcut(kVK_LeftArrow,  (CGSModifierFlags)kCGEventFlagMaskCommand);
                            else            postKeyboardShortcut(kVK_RightArrow, (CGSModifierFlags)kCGEventFlagMaskCommand);
                        }
                        bfmethod(bfmethod_optionCommandBracket) {
                            MFVKCAndFlags *shortcut  = MFEmulateNSMenuItemRemapping((isleft ? kVK_ANSI_LeftBracket : kVK_ANSI_RightBracket), (kCGEventFlagMaskAlternate|kCGEventFlagMaskCommand));
                            postKeyboardShortcut(shortcut.vkc,  (CGSModifierFlags)shortcut.modifierMask);
                        }
                    }
                    endof_bfmethods: {}
                    #undef bfmethod
                }
                endof_universalBackForward: {}
                #undef fail
            });
            
        } else if ([actionType isEqualToString:kMFActionDictTypeSmartZoom]) {
            
            [TouchSimulator postSmartZoomEvent];
            
        } else if ([actionType isEqualToString:kMFActionDictTypeKeyboardShortcut]) {
            
            NSNumber *keycode = actionDict[kMFActionDictKeyKeyboardShortcutVariantKeycode];
            NSNumber *flags = actionDict[kMFActionDictKeyKeyboardShortcutVariantModifierFlags];
            postKeyboardShortcut(keycode.intValue, flags.intValue);
            
        } else if ([actionType isEqualToString:kMFActionDictTypeSystemDefinedEvent]) {
            
            NSNumber *type = actionDict[kMFActionDictKeySystemDefinedEventVariantType];
            NSNumber *flags = actionDict[kMFActionDictKeySystemDefinedEventVariantModifierFlags];
            
            postSystemDefinedEvent(type.unsignedIntValue, flags.unsignedIntValue);
            
        } else if ([actionType isEqualToString:kMFActionDictTypeMouseButtonClicks]) {
            
            NSNumber *button = actionDict[kMFActionDictKeyMouseButtonClicksVariantButtonNumber];
            NSNumber *nOfClicks = actionDict[kMFActionDictKeyMouseButtonClicksVariantNumberOfClicks];
            [ModificationUtility postMouseButtonClicks:button.intValue nOfClicks:nOfClicks.intValue];
        
        } else if ([actionType isEqualToString:kMFActionDictTypeAddModeFeedback]) {
            NSMutableDictionary *payload = ((NSMutableDictionary *)actionDict.mutableCopy);
            [payload removeObjectForKey:kMFActionDictKeyType];
            /// ^ Payload has the kMFRemapsKeyTrigger and kMFRemapsKeyModificationPrecondition keys.
            /// It is almost a valid remaps table entry.
            /// All that the main app has to do with the payload in order to make it a valid entry of the remap table's
            ///  dataModel is to add the kMFRemapsKeyEffect key and corresponding values
            [Remap sendAddModeFeedback:payload];
            
        }
    }
}

#pragma mark - System defined events

static void postSystemDefinedEvent(MFSystemDefinedEventType type, NSEventModifierFlags modifierFlags) {
    /// The timestamps, and location, and even the keyUp event seem to be unnecessary. Just trying stuff to try and fix weird bug where music is louder for a few seconds after starting it with a systemDefinedEvent.
    ///     Edit: The bug where the music is too loud for a few seconds also happens when using the keyboard, so the issue is not on our end.
    
    CGEventTapLocation tapLoc = kCGSessionEventTap;
    
    NSPoint loc = NSEvent.mouseLocation;
    
    NSInteger data = 0;
    data = data | kMFSystemDefinedEventBase;
    data = data | (type << 16);
    
    NSInteger downData = data;
    NSInteger upData = data | kMFSystemDefinedEventPressedMask;
    
    /// Post key down
    
    NSTimeInterval ts = [ModificationUtility nsTimeStamp];
    NSEvent *e = [NSEvent otherEventWithType:14 location:loc modifierFlags:modifierFlags timestamp:ts windowNumber:-1 context:nil subtype:8 data1:downData data2:-1];
    
    CGEventPost(tapLoc, e.CGEvent); /// `.CGEvent` "Returns an autoreleased CGEvent" -> Make sure there's an autoreleasepool when calling this!
    
    /// Post key up
    ts = [ModificationUtility nsTimeStamp];
    e = [NSEvent otherEventWithType:14 location:loc modifierFlags:modifierFlags timestamp:ts windowNumber:-1 context:nil subtype:8 data1:upData data2:-1];
    
    CGEventPost(tapLoc, e.CGEvent);
}

#pragma mark - Keyboard shortcuts

static void postKeyboardShortcut(CGKeyCode keyCode, CGSModifierFlags modifierFlags) {
    
    DDLogDebug(@"postKeyboardShortcut: Posting shortcut with %@", vardesc(keyCode, modifierFlags));
    
    CGEventTapLocation tapLoc = kCGSessionEventTap;

    /// Create key events
    CGEventRef keyUp = CGEventCreateKeyboardEvent(NULL, keyCode, false);
    CGEventRef keyDown = CGEventCreateKeyboardEvent(NULL, keyCode, true);
    CGEventSetFlags(keyDown, (CGEventFlags)modifierFlags);
    CGEventSetFlags(keyUp, (CGEventFlags)modifierFlags);
    
    /// Fix up keyboard type [Aug 2025]
    ///     Explanation: [Aug 2025] When I attach 2 keyboards to my Mac, one ANSI, one JIS, then `CGEventCreateKeyboardEvent()` seems to not match the keyboard type retrieved any other way we know (MFKeyboardTypeCurrent(), LMGetKbdType(), LMGetKbdLast(), CGEventSourceCreate()).
    ///         Even when you pass a CGEventSource with the desired keyboardType, CGEventCreateKeyboardEvent() just overrides it. It seems like a bug in CoreGraphics.
    ///         In practise this messes up the 'Universal Back and Forward' feature we're building, cause `MFEmulateNSMenuItemRemapping()` assumes `MFKeyboardTypeCurrent()` when calculating the vkc that will trigger the shortcut.
    ///         Observed on: macOS 15.5, 2018 Mac Mini, [Aug 2025]
    ///
    ///     ! Keep this when merging with __EventLoggerForBrad__.
    CGEventSetIntegerValueField(keyDown, kCGKeyboardEventKeyboardType, MFKeyboardTypeCurrent()); /// Keep in sync with `MFEmulateNSMenuItemRemapping()` to make 'Universal Back and Forward' feature work [Aug 2025]
    CGEventSetIntegerValueField(keyUp,   kCGKeyboardEventKeyboardType, MFKeyboardTypeCurrent());
    
    /// Create modifier restore event
    ///  (Restoring original modifier state the way `postKeyboardEventsForSymbolicHotkey()` does leads to issues with triggering Spotlight)
    ///      (Sometimes triggered Siri instead)
//    CGEventFlags originalModifierFlags = CGEventGetFlags(CGEventCreate(NULL));
    CGEventRef modEvent = CGEventCreate(NULL);
//    CGEventSetFlags(modEvent, originalModifierFlags);
    
    /// Send key events
    CGEventPost(tapLoc, keyDown);
    CGEventPost(tapLoc, keyUp);
    CGEventPost(tapLoc, modEvent);
    
    CFRelease(keyDown);
    CFRelease(keyUp);
    CFRelease(modEvent);
}

#pragma mark - Modifier hold

/// 'Hold a modifier' implementation.
///     We hold a keyboard modifier (⌘ ⌥ ⌃ ⇧) down for as long as a mouse button is held, by intercepting keyboard events with an active event tap and OR-ing the held modifier flags into them.
///
///     Why intercept the events instead of just posting synthetic modifier-key events?
///         A CGEvent-injected modifier key does NOT update the global modifier state that the WindowServer stamps onto subsequent *physical* keystrokes (verified on macOS 26, at both the session tap and the HID tap). So a synthetic 'Option down' would not combine with the user's typing. Modifying the passing key events directly is the reliable approach – it's what keyboard remappers do.
///         (This is unlike `postKeyboardShortcut()`, which works by setting the flags *on the very key event it sends*, so it never depends on global modifier state.)

/// The set of modifier flags we are currently holding down.
///     Composes correctly across several buttons – e.g. releasing a button that holds ⌥ must not clear a ⌘ that another button is still holding.
///     Written on the button-input thread, read on `GlobalEventTapThread`. A stale read is harmless, so we don't lock.
static CGEventFlags _heldModifierFlags = 0;
static CFMachPortRef _modifierHoldEventTap = NULL;

static CGEventRef _Nullable modifierHoldEventTapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *userInfo) {

    /// Re-enable the tap if the system disabled it (e.g. after a timeout under heavy load)
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (_modifierHoldEventTap != NULL) {
            CGEventTapEnable(_modifierHoldEventTap, true);
        }
        return event;
    }

    /// Add our held modifier flags to the event.
    ///     E.g. while a button bound to 'Hold ⌘' is held down, a physical 'a' keypress becomes ⌘A.
    CGEventFlags held = _heldModifierFlags;
    if (held != 0) {
        CGEventSetFlags(event, CGEventGetFlags(event) | held);
    }
    return event;
}

static void setModifierHeld(CGEventFlags modifierFlags, BOOL down) {

    /// Update the set of held modifiers
    CGEventFlags relevantMask = kCGEventFlagMaskCommand | kCGEventFlagMaskShift | kCGEventFlagMaskAlternate | kCGEventFlagMaskControl;
    CGEventFlags change = modifierFlags & relevantMask;
    if (down) _heldModifierFlags |= change;
    else      _heldModifierFlags &= ~change;

    /// Lazily create the keyboard event tap.
    ///     We tap keyDown/keyUp/flagsChanged at the same location & placement as `ButtonInputReceiver` to avoid event-ordering issues, and run it on the `GlobalEventTapThread` like the other taps.
    if (_modifierHoldEventTap == NULL) {
        CGEventMask mask = CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventKeyUp) | CGEventMaskBit(kCGEventFlagsChanged);
        _modifierHoldEventTap = [ModificationUtility createEventTapWithLocation: kCGHIDEventTap
                                                                          mask: mask
                                                                        option: kCGEventTapOptionDefault
                                                                     placement: kCGHeadInsertEventTap
                                                                      callback: modifierHoldEventTapCallback
                                                                       runLoop: GlobalEventTapThread.runLoop];
    }

    /// Only run the tap while at least one modifier is held (no overhead otherwise)
    if (_modifierHoldEventTap != NULL) {
        CGEventTapEnable(_modifierHoldEventTap, _heldModifierFlags != 0);
    }

    DDLogInfo(@"setModifierHeld: flags=%llu down=%d heldNow=%llu tapEnabled=%d", (unsigned long long)modifierFlags, down, (unsigned long long)_heldModifierFlags, (int)(_heldModifierFlags != 0));
}

@end
