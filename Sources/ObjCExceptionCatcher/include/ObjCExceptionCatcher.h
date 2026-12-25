#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs the block and returns the exception it raised, if any. Swift cannot catch one: it ends the app.
NSException *_Nullable GlideTry(void (NS_NOESCAPE ^block)(void));

NS_ASSUME_NONNULL_END
