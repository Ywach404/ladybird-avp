/*
 * ladybird-avp: the browser engine as the SwiftUI shell sees it.
 *
 * Objective-C, because Swift imports it as is; the implementation (LadybirdEngine.mm) is Objective-C++ and owns the
 * Ladybird side. Every method is called on the main thread and returns at once: the work is posted to the Hub's
 * thread, where Ladybird's views live. Every delegate call arrives on the main thread.
 *
 * Each view (LBEngineView) is a tab of its own: it has its own WebContent thread, with its own JavaScript heap, and
 * destroying the view ends that thread. LBEngine's own page methods drive the first view, the one startWithURL: makes,
 * which is what the single window uses.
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

// The focused field as the engine tells input methods about it (WebContent's update_input_method_state): the caret
// and the selection's other end as offsets in the field's whole text, in UTF-16 code units, and up to 1024 code units
// of that text either side of the caret. All of it is the page's to choose, so its reader checks it (PageTextInput.swift).
@interface LBTextInputState : NSObject
@property (nonatomic, readonly) BOOL isEnabled;
@property (nonatomic, readonly) NSInteger cursor;
@property (nonatomic, readonly) NSInteger anchor;
@property (nonatomic, readonly, copy) NSString* textBeforeCursor;
@property (nonatomic, readonly, copy) NSString* textAfterCursor;
// The caret, in the page view's device pixels, if the engine knows where it is.
@property (nonatomic, readonly) BOOL hasCaretRect;
@property (nonatomic, readonly) CGRect caretRect;
@end

NS_SWIFT_UI_ACTOR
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
// The page's zoom, 1 for 100%: after the zoom controls, a pinch, or a navigation to a host with a zoom of its own.
- (void)engineDidChangeZoomLevel:(double)zoomLevel;
@optional
// The view's WebContent thread ended without the view being destroyed (it was lost). The view shows nothing more
// until it loads a page again, which starts a new one.
- (void)engineDidLoseWebContent;
// The page opened a window (a target=_blank link, window.open()) that went to this URL. A delegate that answers this
// opens it in a view and window of its own; without it, the URL loads in this view instead. The new view does not
// reach its opener (as with noopener).
- (void)engineRequestsNewWindowWithURL:(NSString*)url;
// The page's icon, or nil when the page has none (the tab shows a placeholder).
- (void)engineDidChangeFavicon:(nullable CGImageRef)favicon;
// The focused field's text and selection changed, or focus moved: after every edit an input method makes, and after
// typing, clicks and the page's own changes.
- (void)engineDidChangeTextInputState:(LBTextInputState*)state NS_SWIFT_NAME(engineDidChangeTextInputState(_:));
@end

// One page with a WebContent thread of its own. Made and destroyed through LBEngine; a view that was destroyed ignores
// every call.
NS_SWIFT_UI_ACTOR
@interface LBEngineView : NSObject

// Unique for the life of the app, never reused.
@property (nonatomic, readonly) NSInteger identifier;
@property (nonatomic, weak, nullable) id<LBEngineDelegate> delegate;
// Whether start has been called, and whether unload has ended its WebContent since.
@property (nonatomic, readonly) BOOL isStarted;
@property (nonatomic, readonly) BOOL isUnloaded;
// The size the page was last given (start or resize), in points: what its viewport is laid out for.
@property (nonatomic, readonly) double lastWidth;
@property (nonatomic, readonly) double lastHeight;

// Makes the view's page and WebContent thread and loads the URL; once only. The size is in points.
- (void)startWithURL:(NSString*)url width:(double)width height:(double)height scale:(double)scale NS_SWIFT_NAME(start(url:width:height:scale:));
// Ends the view's WebContent thread to give its memory back, while the view object, its identifier and its delegate
// stay; calls meanwhile are dropped. restore makes a new page and WebContent at the URL, at the view's last size.
- (void)unload;
- (void)restoreWithURL:(NSString*)url NS_SWIFT_NAME(restore(url:));
// Whether the page is on screen: a tab in the background is hidden, as a desktop browser's is, so its page stops its
// rendering updates and reads document.visibilityState as "hidden".
- (void)setVisible:(BOOL)visible NS_SWIFT_NAME(setVisible(_:));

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
// An input method's composition, through the engine's own input method calls, in the order they are made: marked
// text replaces the marked text (or the selection) and stays marked; a commit replaces the marked text, or with a
// replacement, the code units from start (relative to the caret, negative before it) for length, and ends the
// composition; unmark keeps the marked text as typed text. Text is passed as UTF-16 code units, as it was given.
- (void)setMarkedText:(NSString*)text NS_SWIFT_NAME(setMarkedText(_:));
- (void)commitText:(NSString*)text replacementStart:(NSInteger)start length:(NSInteger)length NS_SWIFT_NAME(commit(_:replacementStart:length:));
- (void)unmarkText;

- (void)answerAlert;
- (void)answerConfirm:(BOOL)accepted;
- (void)answerPrompt:(nullable NSString*)text;
- (void)answerSelect:(NSInteger)identifier;
- (void)dismissSelect;

// Ladybird's own page zoom, as Cmd+ and Cmd- are on the desktop: the page lays out again at the new size, so text
// stays sharp. Each change is kept for the page's host, as the desktop keeps it.
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)setZoomLevel:(double)zoomLevel NS_SWIFT_NAME(setZoom(_:));
// Scrolls the page's own viewport by a distance in CSS pixels, with no wheel event: what the page's wheel listeners
// and nested scrollers must not see, such as keeping a pinch's focus still across a zoom (patches/ladybird/0051).
- (void)scrollViewportByX:(double)deltaX y:(double)deltaY NS_SWIFT_NAME(scrollViewport(byX:y:));

// Runs a function body in the top-level document, through the path DevTools' console uses, and hands back what it
// returns, as a string. nil if it threw, or if no answer came within a few seconds (a page that navigated away, or
// one busy for that long). The completion runs on the main thread. Answers are matched by view and tag, so a page in
// one view cannot answer for another.
- (void)evaluateFunctionBody:(NSString*)body completion:(void (^)(NSString* _Nullable result))completion
    NS_SWIFT_NAME(evaluate(functionBody:completion:));

@end

NS_SWIFT_UI_ACTOR
@interface LBEngine : NSObject

@property (class, nonatomic, readonly) LBEngine* shared;
@property (nonatomic, weak, nullable) id<LBEngineDelegate> delegate;

// Starts the Hub and its services on threads of their own, makes the first view, and loads the URL. The size is the
// page view's, in points; the scale is pixels per point. The first view's delegate is the engine's.
- (void)startWithURL:(NSString*)url width:(double)width height:(double)height scale:(double)scale NS_SWIFT_NAME(start(url:width:height:scale:));

// Makes another view, with a WebContent thread of its own, and loads the URL in it; starts the Hub first if need be.
- (LBEngineView*)createViewWithURL:(NSString*)url width:(double)width height:(double)height scale:(double)scale delegate:(nullable id<LBEngineDelegate>)delegate NS_SWIFT_NAME(createView(url:width:height:scale:delegate:));
// Closes the view's page and ends its WebContent thread. Its delegate hears nothing more.
- (void)destroyView:(LBEngineView*)view;
// Every view not yet destroyed, the first one included, in the order they were made.
@property (nonatomic, readonly) NSArray<LBEngineView*>* views;
// A view that is not started yet, which its owner starts once it knows its size (startWithURL:...).
- (LBEngineView*)makeViewWithDelegate:(nullable id<LBEngineDelegate>)delegate NS_SWIFT_NAME(makeView(delegate:));

// The process's footprint, as the system counts it against the app's memory limit, and what the system says the app
// may still allocate before it reaches that limit (os_proc_available_memory), both in MB. Any thread.
@property (class, nonatomic, readonly) double footprintMegabytes;
@property (class, nonatomic, readonly) double availableMemoryMegabytes;
// How many WebContent threads run now, from start to end. Any thread.
@property (class, nonatomic, readonly) NSInteger webContentThreadCount;
// How many threads of the named service (WebContent, MediaServer, AudioServer, ...) run now. Any thread.
+ (NSInteger)runningServiceCount:(NSString*)name;
// How many threads the process has now, leaving out the process-wide pools that start once, when first needed, and
// stay (LibGC's "GC marker" threads and its "DecommitWorker"), so that a count taken before a page's first collection
// compares with one after it.
@property (class, nonatomic, readonly) NSInteger processThreadCount;
// The process's threads by name, "name xcount" each, for a log line.
@property (class, nonatomic, readonly) NSString* processThreadNames;
// The process's threads by name with the share of a core each used lately (the kernel's decaying average), busiest
// first, those under 1 percent left out.
@property (class, nonatomic, readonly) NSString* processThreadCPU;

// The calls below drive the first view.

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

// Ladybird's own page zoom, as Cmd+ and Cmd- are on the desktop: the page lays out again at the new size, so text
// stays sharp. Each change is kept for the page's host, as the desktop keeps it.
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;
- (void)setZoomLevel:(double)zoomLevel NS_SWIFT_NAME(setZoom(_:));
// Scrolls the page's own viewport by a distance in CSS pixels, with no wheel event: what the page's wheel listeners
// and nested scrollers must not see, such as keeping a pinch's focus still across a zoom (patches/ladybird/0051).
- (void)scrollViewportByX:(double)deltaX y:(double)deltaY NS_SWIFT_NAME(scrollViewport(byX:y:));

// Runs a function body in the top-level document, through the path DevTools' console uses, and hands back what it
// returns, as a string. nil if it threw, or if no answer came within a few seconds (a page that navigated away, or
// one busy for that long). The completion runs on the main thread. Answers are matched by view and tag, so a page in
// one view cannot answer for another.
- (void)evaluateFunctionBody:(NSString*)body completion:(void (^)(NSString* _Nullable result))completion
    NS_SWIFT_NAME(evaluate(functionBody:completion:));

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
