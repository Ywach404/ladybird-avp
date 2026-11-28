/*
 * ladybird-avp: the browser engine as the SwiftUI shell sees it.
 *
 * Objective-C, because Swift imports it as is; the implementation (LadybirdEngine.mm) is Objective-C++ and owns the
 * Ladybird side. Every method is called on the main thread and returns at once: the work is posted to the Hub's
 * thread, where Ladybird's view lives. Every delegate call arrives on the main thread.
 *
 * Positions and sizes are in points of the page view; the engine multiplies by the scale it was last given.
 */

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LBScrollPhase) {
    LBScrollPhaseChanged,
    LBScrollPhaseEnded,
    LBScrollPhaseMomentum,
};

typedef NS_ENUM(NSInteger, LBKey) {
    LBKeyBackspace,
    LBKeyReturn,
    LBKeyTab,
    LBKeyEscape,
    LBKeyLeft,
    LBKeyRight,
    LBKeyUp,
    LBKeyDown,
};

// One choice of a <select>, flattened: a group's label is a disabled entry of its own.
@interface LBSelectOption : NSObject
@property (nonatomic, readonly) NSInteger identifier;
@property (nonatomic, readonly, copy) NSString* label;
@property (nonatomic, readonly) BOOL isSelected;
@property (nonatomic, readonly) BOOL isEnabled;
@end

@protocol LBEngineDelegate <NSObject>
// The page's newest frame, already copied out of the backing store the Compositor paints into. Its pixels are
// `scale` per point.
- (void)engineDidPresentFrame:(CGImageRef)frame scale:(double)scale;
- (void)engineDidChangeURL:(NSString*)url;
- (void)engineDidChangeTitle:(NSString*)title;
- (void)engineDidChangeLoading:(BOOL)isLoading canGoBack:(BOOL)canGoBack canGoForward:(BOOL)canGoForward;
// Whether a field that takes text has focus in the page, which is when the system keyboard should be up.
- (void)engineDidChangeTextInputActive:(BOOL)isActive;
// The page's alert(), confirm() and prompt(). The page waits until the matching answer method is called.
- (void)engineRequestsAlert:(NSString*)message;
- (void)engineRequestsConfirm:(NSString*)message;
- (void)engineRequestsPrompt:(NSString*)message defaultText:(NSString*)defaultText;
// A <select> was opened. The page waits until answerSelect: is called.
- (void)engineRequestsSelect:(NSArray<LBSelectOption*>*)options;
@end

@interface LBEngine : NSObject

@property (class, nonatomic, readonly) LBEngine* shared;
@property (nonatomic, weak, nullable) id<LBEngineDelegate> delegate;

// Starts the Hub and its services on threads of their own, makes the one view, and loads the URL. The size is the
// page view's, in points; the scale is pixels per point.
- (void)startWithURL:(NSString*)url width:(double)width height:(double)height scale:(double)scale NS_SWIFT_NAME(start(url:width:height:scale:));

// Text typed in the address bar: a URL, a host, or words to search for.
- (void)loadInput:(NSString*)text;
- (void)goBack;
- (void)goForward;
- (void)reload;
- (void)stopLoading;
- (void)resizeToWidth:(double)width height:(double)height scale:(double)scale NS_SWIFT_NAME(resize(width:height:scale:));

- (void)clickAtX:(double)x y:(double)y NS_SWIFT_NAME(click(x:y:));
- (void)scrollByX:(double)deltaX y:(double)deltaY atX:(double)x y:(double)y phase:(LBScrollPhase)phase NS_SWIFT_NAME(scroll(deltaX:deltaY:x:y:phase:));
- (void)insertText:(NSString*)text;
- (void)pressKey:(LBKey)key NS_SWIFT_NAME(press(_:));

- (void)answerAlert;
- (void)answerConfirm:(BOOL)accepted;
- (void)answerPrompt:(nullable NSString*)text;
- (void)answerSelect:(NSInteger)identifier;
- (void)dismissSelect;

@end

// The C++ entry point (app_main.cpp) starts the SwiftUI app through this.
#ifdef __cplusplus
extern "C" {
#endif
int ladybird_avp_ui_main(int argc, char* _Nonnull* _Nonnull argv);
#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
