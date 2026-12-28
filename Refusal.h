#pragma once
#import <Foundation/Foundation.h>

// Some Apple calls, such as tapping a microphone that is just changing, raise an Objective-C exception instead of
// returning an error. Swift can't catch one, so it would end the whole app. This gives back what was wrong, or nil.
static inline NSString *_Nullable FlickRefusal(void (NS_NOESCAPE ^_Nonnull work)(void)) {
    @try { work(); return nil; }
    @catch (NSException *e) { return e.reason ?: e.name; }
}
