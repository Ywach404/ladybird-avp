/*
 * ladybird-avp: the browser engine behind the SwiftUI shell. See LadybirdEngine.h.
 *
 * Threads. The main thread is UIKit's and SwiftUI's, and has no Core::EventLoop; nothing here calls into Ladybird
 * from it. The Hub runs on a thread of its own, as the main thread of upstream's headless mode, and owns every view
 * (VisionWebView below), each of which the Hub gives a WebContent thread of its own. The main thread reaches the Hub
 * by queueing a closure and waking the Hub's event loop; the Hub reaches the main thread with dispatch_async,
 * carrying only Objective-C objects and plain values across, since AK's reference counts are not atomic. A view is
 * named across threads by its identifier, never by a pointer: the main thread may destroy it while work for it is
 * still queued, and that work then finds no view and is dropped.
 *
 * Frames. The Compositor paints into backing stores that the view hands back to it as soon as the next frame is shown,
 * so the main thread must never read one. Each presented frame is copied on the Hub's thread into a CGImage of its
 * own, and only the newest copy that the main thread has not yet taken is kept.
 */

#import "LadybirdEngine.h"

#include "../ServiceThreads.h"

#include <AK/Format.h>
#include <AK/HashMap.h>
#include <AK/LexicalPath.h>
#include <AK/StringBuilder.h>
#include <AK/Utf16String.h>
#include <AK/Utf8View.h>
#include <Hub/Application.h>
#include <LibCore/EventLoop.h>
#include <LibGfx/Bitmap.h>
#include <LibGfx/SharedImageBuffer.h>
#include <LibGfx/SystemTheme.h>
#include <LibMain/Main.h>
#include <LibThreading/Thread.h>
#include <LibURL/URL.h>
#include <LibWebCommon/HTML/SelectItem.h>
#include <LibWebCommon/Page/InputEvent.h>
#include <LibWebCommon/WebView/Debugger.h>
#include <LibWebView/Application.h>
#include <LibWebView/HeadlessWebView.h>
#include <LibWebView/PageBackingStores.h>
#include <LibWebView/SearchEngine.h>
#include <LibWebView/URL.h>
#include <LibWebView/Utilities.h>

#include <dispatch/dispatch.h>
#include <os/proc.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>

#include <functional>
#include <mutex>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

@interface LBSelectOption ()
- (instancetype)initWithIdentifier:(NSInteger)identifier label:(NSString*)label selected:(BOOL)selected enabled:(BOOL)enabled;
@end

@interface LBTextInputState ()
- (instancetype)initWithEnabled:(BOOL)enabled cursor:(NSInteger)cursor anchor:(NSInteger)anchor before:(NSString*)before after:(NSString*)after hasCaretRect:(BOOL)hasCaretRect caretRect:(CGRect)caretRect;
@end

@interface LBEngineView ()
- (instancetype)initWithIdentifier:(NSInteger)identifier;
- (void)openWindowFromPage:(NSString*)url;
- (void)finishScript:(u64)tag result:(nullable NSString*)result;
- (void)abandonScripts;
@property (nonatomic) BOOL usesEngineDelegate;
@property (nonatomic) BOOL isDestroyed;
@property (nonatomic, readonly) double lastScale;
@property (nonatomic, readwrite) BOOL isStarted;
@property (nonatomic, readwrite) BOOL isUnloaded;
@end

@interface LBEngine ()
- (nullable id<LBEngineDelegate>)delegateForView:(u64)identifier;
- (void)requestHubViewFor:(LBEngineView*)view url:(NSString*)url;
- (void)finishScript:(u64)tag ofView:(u64)viewIdentifier result:(nullable NSString*)result;
@end

@implementation LBTextInputState
- (instancetype)initWithEnabled:(BOOL)enabled cursor:(NSInteger)cursor anchor:(NSInteger)anchor before:(NSString*)before after:(NSString*)after hasCaretRect:(BOOL)hasCaretRect caretRect:(CGRect)caretRect
{
    if ((self = [super init])) {
        _isEnabled = enabled;
        _cursor = cursor;
        _anchor = anchor;
        _textBeforeCursor = [before copy];
        _textAfterCursor = [after copy];
        _hasCaretRect = hasCaretRect;
        _caretRect = caretRect;
    }
    return self;
}
@end

@implementation LBSelectOption
- (instancetype)initWithIdentifier:(NSInteger)identifier label:(NSString*)label selected:(BOOL)selected enabled:(BOOL)enabled
{
    if ((self = [super init])) {
        _identifier = identifier;
        _label = [label copy];
        _isSelected = selected;
        _isEnabled = enabled;
    }
    return self;
}
@end

namespace {

using LadybirdAVP::launch_clock;
using Web::UIEvents::KeyCode;
using Web::UIEvents::KeyModifier;
using Web::UIEvents::MouseButton;

NSString* to_ns_string(StringView string)
{
    return [[NSString alloc] initWithBytes:string.characters_without_null_termination() length:string.length() encoding:NSUTF8StringEncoding] ?: @"";
}

NSString* to_ns_string(Utf16String const& string)
{
    auto utf8 = string.to_utf8();
    return to_ns_string(utf8.bytes_as_string_view());
}

// UTF-16 code unit for code unit, a lone surrogate included: the field's offsets are counted in code units, and a
// round trip through UTF-8 would replace a lone surrogate and shift every offset after it.
NSString* to_ns_string_exact(Utf16String const& string)
{
    auto view = string.utf16_view();
    auto length = view.length_in_code_units();
    if (length == 0)
        return @"";
    std::vector<unichar> units(length);
    for (size_t i = 0; i < length; ++i)
        units[i] = view.code_unit_at(i);
    return [NSString stringWithCharacters:units.data() length:length];
}

Utf16String to_utf16_exact(NSString* string)
{
    auto length = string.length;
    // An empty vector's data() may be null, which a Utf16View does not take.
    if (length == 0)
        return {};
    std::vector<unichar> units(length);
    [string getCharacters:units.data() range:NSMakeRange(0, length)];
    return Utf16String::from_utf16(Utf16View { reinterpret_cast<char16_t const*>(units.data()), length });
}

Utf16String to_utf16(std::string const& string)
{
    return Utf16String::from_utf8(StringView { string.data(), string.size() });
}

double milliseconds_since(u64 mach_start)
{
    static mach_timebase_info_data_t timebase = [] {
        mach_timebase_info_data_t info {};
        mach_timebase_info(&info);
        return info;
    }();
    auto elapsed = mach_absolute_time() - mach_start;
    return static_cast<double>(elapsed) * timebase.numer / timebase.denom / 1e6;
}

// The process's own footprint, as the system counts it against the app's memory limit.
double footprint_megabytes()
{
    task_vm_info_data_t info {};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) != KERN_SUCCESS)
        return -1;
    return static_cast<double>(info.phys_footprint) / (1024.0 * 1024.0);
}

// Frame timings, kept on the main thread and logged once per batch, so that a log of a browsing session says what
// presenting cost without a line per frame.
struct FrameStatistics {
    int frames { 0 };
    double copy_ms_total { 0 };
    double copy_ms_max { 0 };
    double delivery_ms_total { 0 };
    double delivery_ms_max { 0 };
    int frames_replaced_before_delivery { 0 };

    void add(double copy_ms, double delivery_ms)
    {
        ++frames;
        copy_ms_total += copy_ms;
        copy_ms_max = max(copy_ms_max, copy_ms);
        delivery_ms_total += delivery_ms;
        delivery_ms_max = max(delivery_ms_max, delivery_ms);
    }
};

// For each view, the newest frame copied on the Hub's thread that the main thread has not taken yet.
struct PendingFrame {
    CGImageRef image { nullptr };
    double scale { 1 };
    double copy_ms { 0 };
    u64 presented_at { 0 };
    bool delivery_scheduled { false };
    int replaced { 0 };
};

std::mutex s_frame_mutex;
std::unordered_map<u64, PendingFrame> s_pending_frames;

class VisionWebView;

// What the main thread asks of the Hub, waiting for the Hub's thread to run it.
std::mutex s_queue_mutex;
std::vector<std::function<void()>> s_queue;
RefPtr<Core::WeakEventLoopReference> s_hub_event_loop;

// The Hub's thread only: every view not yet destroyed, by identifier, and the theme each new one is given.
HashMap<u64, NonnullOwnPtr<VisionWebView>>& hub_views()
{
    static HashMap<u64, NonnullOwnPtr<VisionWebView>> views;
    return views;
}
Optional<Core::AnonymousBuffer> s_theme;

void run_queued_work();

void post_to_hub(std::function<void()> work)
{
    std::lock_guard lock { s_queue_mutex };
    s_queue.push_back(move(work));
    if (!s_hub_event_loop)
        return;
    auto event_loop = s_hub_event_loop->take();
    if (event_loop.is_alive())
        event_loop->deferred_invoke([] { run_queued_work(); });
}

// Work for one view, dropped if the view is destroyed before the Hub's thread gets to it.
void post_to_view(u64 view_id, std::function<void(VisionWebView&)> work)
{
    post_to_hub([view_id, work = move(work)] {
        if (auto view = hub_views().get(view_id); view.has_value())
            work(*view.value());
    });
}

void on_main_thread(u64 view_id, void (^block)(id<LBEngineDelegate> delegate))
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (auto delegate = [LBEngine.shared delegateForView:view_id])
            block(delegate);
    });
}

CGBitmapInfo bitmap_info(CGBitmapInfo byte_order, CGImageAlphaInfo alpha)
{
    return byte_order | static_cast<CGBitmapInfo>(alpha);
}

Optional<CGBitmapInfo> bitmap_info_for(Gfx::Bitmap const& bitmap)
{
    auto premultiplied = bitmap.alpha_type() == Gfx::AlphaType::Premultiplied;
    switch (bitmap.format()) {
    case Gfx::BitmapFormat::BGRA8888:
        return bitmap_info(kCGBitmapByteOrder32Little, premultiplied ? kCGImageAlphaPremultipliedFirst : kCGImageAlphaFirst);
    case Gfx::BitmapFormat::BGRx8888:
        return bitmap_info(kCGBitmapByteOrder32Little, kCGImageAlphaNoneSkipFirst);
    case Gfx::BitmapFormat::RGBA8888:
        return bitmap_info(kCGBitmapByteOrder32Big, premultiplied ? kCGImageAlphaPremultipliedLast : kCGImageAlphaLast);
    case Gfx::BitmapFormat::RGBx8888:
        return bitmap_info(kCGBitmapByteOrder32Big, kCGImageAlphaNoneSkipLast);
    default:
        return {};
    }
}

// A copy of the frame's rows, owned by the image it backs. The backing store may be larger than the frame painted
// into it, so only the frame's own size is copied.
CGImageRef copy_frame(Gfx::Bitmap const& bitmap, Gfx::IntSize frame_size)
{
    auto info = bitmap_info_for(bitmap);
    if (!info.has_value())
        return nullptr;
    auto width = min(frame_size.width(), bitmap.width());
    auto height = min(frame_size.height(), bitmap.height());
    if (width <= 0 || height <= 0)
        return nullptr;

    size_t row_bytes = static_cast<size_t>(width) * 4;
    auto data = CFDataCreateMutable(kCFAllocatorDefault, row_bytes * height);
    CFDataSetLength(data, row_bytes * height);
    auto* out = CFDataGetMutableBytePtr(data);
    for (int y = 0; y < height; ++y)
        memcpy(out + y * row_bytes, bitmap.scanline_u8(y), row_bytes);

    auto provider = CGDataProviderCreateWithCFData(data);
    CFRelease(data);
    auto color_space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto image = CGImageCreate(width, height, 8, 32, row_bytes, color_space, *info, provider, nullptr, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(color_space);
    CGDataProviderRelease(provider);
    return image;
}

void deliver_newest_frame_on_main_thread(u64 view_id)
{
    static std::unordered_map<u64, FrameStatistics> statistics_by_view;

    PendingFrame frame;
    {
        std::lock_guard lock { s_frame_mutex };
        auto it = s_pending_frames.find(view_id);
        if (it == s_pending_frames.end())
            return;
        frame = exchange(it->second, {});
    }
    if (!frame.image)
        return;

    if (auto delegate = [LBEngine.shared delegateForView:view_id])
        [delegate engineDidPresentFrame:frame.image scale:frame.scale];

    auto& statistics = statistics_by_view[view_id];
    statistics.add(frame.copy_ms, milliseconds_since(frame.presented_at));
    statistics.frames_replaced_before_delivery += frame.replaced;
    if (statistics.frames == 60) {
        warnln("[frames] {:>6} ms  view {}: 60 frames {}x{} @{}: copy avg {:.2} max {:.2} ms; present to shown avg {:.2} max {:.2} ms; {} dropped for a newer one; footprint {:.0} MB",
            launch_clock().elapsed_milliseconds(), view_id, CGImageGetWidth(frame.image), CGImageGetHeight(frame.image), frame.scale,
            statistics.copy_ms_total / statistics.frames, statistics.copy_ms_max,
            statistics.delivery_ms_total / statistics.frames, statistics.delivery_ms_max,
            statistics.frames_replaced_before_delivery, footprint_megabytes());
        statistics = {};
    }
    CGImageRelease(frame.image);
}

// Once a view is destroyed: a frame it presented last is not shown, and its image is let go.
void forget_frames_of_view(u64 view_id)
{
    CGImageRef image = nullptr;
    {
        std::lock_guard lock { s_frame_mutex };
        if (auto it = s_pending_frames.find(view_id); it != s_pending_frames.end()) {
            image = it->second.image;
            s_pending_frames.erase(it);
        }
    }
    if (image)
        CGImageRelease(image);
}

// Text a page chose (what a script threw, an address it went to), made safe for a line of the log: cut at a number of
// code points, with control characters, C1 controls and the Unicode line separators escaped as the Swift side escapes
// them (UIScript.sanitized), so that it can never start a line of its own.
ByteString escaped_for_log(StringView text, size_t maximum_code_points)
{
    StringBuilder builder;
    size_t count = 0;
    for (auto code_point : Utf8View { text }) {
        if (count++ >= maximum_code_points) {
            builder.append("... (cut)"sv);
            break;
        }
        if (code_point < 0x20 || code_point == 0x7f || (code_point >= 0x80 && code_point <= 0x9f) || code_point == 0x2028 || code_point == 0x2029)
            builder.appendff("\\u{{{:x}}}", code_point);
        else
            builder.append_code_point(code_point);
    }
    return builder.to_byte_string();
}

// At most so many lines a second of one kind, with a count of those left out on the next line let through, so that a
// page doing something in a loop (throwing, navigating, opening windows) cannot fill the log. Used on the Hub's thread
// only; one limit for all views together, as they share one log.
struct LogRateLimit {
    int lines_per_second { 1 };
    double window_start_ms { -1e9 };
    int lines_in_window { 0 };
    int suppressed { 0 };

    // The count left out so far if this line may be logged, or nothing if it may not.
    Optional<int> allow()
    {
        auto now = static_cast<double>(launch_clock().elapsed_milliseconds());
        if (now - window_start_ms >= 1000) {
            window_start_ms = now;
            lines_in_window = 0;
        }
        if (lines_in_window++ >= lines_per_second) {
            ++suppressed;
            return {};
        }
        return exchange(suppressed, 0);
    }
};

void log_script_throw(u64 view_id, u64 tag, StringView text)
{
    static LogRateLimit s_limit { .lines_per_second = 1 };
    if (auto left_out = s_limit.allow(); left_out.has_value())
        warnln("[ui] view {}: script {} threw ({} more not logged): {}", view_id, tag, *left_out, escaped_for_log(text, 200));
}

class VisionWebView final : public WebView::HeadlessWebView {
public:
    static NonnullOwnPtr<VisionWebView> create(u64 view_id, Core::AnonymousBuffer theme, Web::DevicePixelSize viewport_size, double device_pixel_ratio)
    {
        auto view = adopt_own(*new VisionWebView(view_id, move(theme), viewport_size, device_pixel_ratio));
        view->initialize_tab(Web::HTML::VisibilityState::Visible);
        // The frames are shown from CPU memory: Skia paints on the CPU on visionOS for now, and the view copies them.
        view->set_presents_from_cpu_memory(true);
        view->set_has_system_focus(true);
        return view;
    }

    void resize(double width, double height, double scale)
    {
        auto size = Web::DevicePixelSize { static_cast<int>(round(width * scale)), static_cast<int>(round(height * scale)) };
        if (size.is_empty() || (size == viewport_size() && scale == m_device_pixel_ratio))
            return;
        m_device_pixel_ratio = scale;
        reset_viewport_size(size);
    }

    void open_input(std::string const& text)
    {
        // A new profile has no search engine chosen, and the address bar is the only place to search from, so words
        // go to DuckDuckGo, one of upstream's built-in engines, until a settings page exists.
        auto engine = WebView::Application::settings().search_engine_settings().engine;
        if (!engine.has_value()) {
            for (auto const& builtin : WebView::builtin_search_engines()) {
                if (builtin.name == "DuckDuckGo"sv)
                    engine = builtin;
            }
        }
        auto url = WebView::sanitize_url(StringView { text.data(), text.size() }, engine, WebView::AppendTLD::No);
        if (!url.has_value()) {
            warnln("[ui] not a URL: {}", escaped_for_log(StringView { text.data(), text.size() }, 300));
            return;
        }
        load_from_browser_ui(*url);
    }

    void click(double x, double y)
    {
        auto position = device_position(x, y);
        enqueue_input_event(mouse_event(Web::MouseEvent::Type::MouseMove, position, MouseButton::None, MouseButton::None));
        auto down = mouse_event(Web::MouseEvent::Type::MouseDown, position, MouseButton::Primary, MouseButton::Primary);
        down.click_count = 1;
        enqueue_input_event(move(down));
        auto up = mouse_event(Web::MouseEvent::Type::MouseUp, position, MouseButton::Primary, MouseButton::None);
        up.click_count = 1;
        enqueue_input_event(move(up));
    }

    void scroll(double delta_x, double delta_y, double x, double y, LBScrollPhase phase)
    {
        // Wheel deltas are CSS pixels, as Qt sends a touchpad's pixel deltas; only the position is in device pixels.
        auto event = mouse_event(Web::MouseEvent::Type::MouseWheel, device_position(x, y), MouseButton::None, MouseButton::None);
        event.wheel_delta_x = delta_x;
        event.wheel_delta_y = delta_y;
        event.wheel_tick_120ths_x = Web::wheel_tick_120ths_from_pixel_delta(delta_x, Web::WheelDeltaPrecision::Precise);
        event.wheel_tick_120ths_y = Web::wheel_tick_120ths_from_pixel_delta(delta_y, Web::WheelDeltaPrecision::Precise);
        event.wheel_delta_precision = Web::WheelDeltaPrecision::Precise;
        switch (phase) {
        case LBScrollPhaseChanged:
            event.scroll_gesture_phase = Web::ScrollGesturePhase::Ongoing;
            break;
        case LBScrollPhaseEnded:
            event.scroll_gesture_phase = Web::ScrollGesturePhase::Ended;
            break;
        case LBScrollPhaseMomentum:
            event.scroll_gesture_phase = Web::ScrollGesturePhase::Momentum;
            break;
        }
        enqueue_input_event(move(event));
    }

    void press_key(LBKey key)
    {
        auto [key_code, code_point] = [&]() -> std::pair<KeyCode, u32> {
            switch (key) {
            case LBKeyBackspace:
                return { KeyCode::Key_Backspace, '\b' };
            case LBKeyReturn:
                return { KeyCode::Key_Return, '\r' };
            case LBKeyTab:
                return { KeyCode::Key_Tab, '\t' };
            case LBKeyEscape:
                return { KeyCode::Key_Escape, 0x1b };
            case LBKeyLeft:
                return { KeyCode::Key_Left, 0 };
            case LBKeyRight:
                return { KeyCode::Key_Right, 0 };
            case LBKeyUp:
                return { KeyCode::Key_Up, 0 };
            case LBKeyDown:
                return { KeyCode::Key_Down, 0 };
            }
            VERIFY_NOT_REACHED();
        }();
        for (auto type : { Web::KeyEvent::Type::KeyDown, Web::KeyEvent::Type::KeyUp }) {
            Web::KeyEvent event {};
            event.type = type;
            event.key = key_code;
            event.code_point = code_point;
            // As the terminal view decides it: a key that types a character inserts it, on its press.
            event.should_insert_text = type == Web::KeyEvent::Type::KeyDown && code_point != 0;
            enqueue_input_event(move(event));
        }
    }

    void answer_select(Optional<u32> identifier) { select_dropdown_closed(identifier); }

    // A pinch ends at a level of its own, which set_zoom() does not keep for the host the way zoom_in() and zoom_out()
    // do; without it the next page of the same host would lay out at the old level again.
    void set_zoom_for_host(double zoom_level)
    {
        set_zoom(zoom_level);
        if (is_private() == WebView::IsPrivate::No)
            WebView::Application::settings().set_zoom_for_host(current_host_for_settings(), this->zoom_level());
    }

    // The console's evaluation answers with whatever the script's completion value is and with nothing when it throws,
    // and one answer looks like any other. So the body runs inside a function whose result is tagged, and a throw is
    // caught and tagged too, which lets every answer find its question and none go missing. A function body rather
    // than eval(), so that a page whose Content Security Policy forbids eval still answers.
    void evaluate(u64 tag, std::string const& body)
    {
        auto source = ByteString::formatted(
            "(() => {{ try {{ return \"{}\\x1fok\\x1f\" + String((() => {{\n{}\n}})()); }} catch (e) {{ return \"{}\\x1fthrew\\x1f\" + e; }} }})()",
            tag, StringView { body.data(), body.size() }, tag);
        js_console_input(MUST(String::from_utf8(source.view())));
    }

    using HeadlessWebView::alert_closed;
    using HeadlessWebView::commit_text_from_input_method;
    using HeadlessWebView::confirm_closed;
    using HeadlessWebView::prompt_closed;

private:
    VisionWebView(u64 view_id, Core::AnonymousBuffer theme, Web::DevicePixelSize viewport_size, double device_pixel_ratio)
        : HeadlessWebView(move(theme), viewport_size)
        , m_view_id(view_id)
    {
        m_device_pixel_ratio = device_pixel_ratio;
        auto view_id_for_blocks = m_view_id;

        on_url_change = [this, view_id_for_blocks](URL::URL const& url) {
            NSString* string = to_ns_string(url.serialize().bytes_as_string_view());
            on_main_thread(view_id_for_blocks, ^(id<LBEngineDelegate> delegate) {
                [delegate engineDidChangeURL:string];
            });
            report_navigation_state();
        };
        on_title_change = [view_id_for_blocks](Utf16String const& title) {
            NSString* string = to_ns_string(title);
            on_main_thread(view_id_for_blocks, ^(id<LBEngineDelegate> delegate) {
                [delegate engineDidChangeTitle:string];
            });
        };
        on_loading_state_change = [this](bool) { report_navigation_state(); };
        on_load_finish = [this](URL::URL const& url) {
            static LogRateLimit s_limit { .lines_per_second = 5 };
            if (auto left_out = s_limit.allow(); left_out.has_value())
                warnln("[ui] {:>6} ms  view {}: load finished ({} more not logged): {}", launch_clock().elapsed_milliseconds(), m_view_id, *left_out, escaped_for_log(url.serialize().bytes_as_string_view(), 300));
            report_navigation_state();
        };
        on_input_method_state_change = [this, view_id_for_blocks] {
            auto const& state = input_method_state();
            BOOL is_active = state.is_enabled;
            // The whole state goes to the page view's text input model on every change, before any change of focus,
            // so that a field taking focus already has its text when the keyboard comes up for it.
            CGRect caret = CGRectNull;
            if (state.caret_rect.has_value())
                caret = CGRectMake(state.caret_rect->x().value(), state.caret_rect->y().value(), state.caret_rect->width().value(), state.caret_rect->height().value());
            LBTextInputState* snapshot = [[LBTextInputState alloc] initWithEnabled:is_active
                                                                            cursor:state.cursor_position
                                                                            anchor:state.anchor_position
                                                                            before:to_ns_string_exact(state.text_before_cursor)
                                                                             after:to_ns_string_exact(state.text_after_cursor)
                                                                      hasCaretRect:state.caret_rect.has_value()
                                                                         caretRect:caret];
            on_main_thread(view_id_for_blocks, ^(id<LBEngineDelegate> delegate) {
                if ([delegate respondsToSelector:@selector(engineDidChangeTextInputState:)])
                    [delegate engineDidChangeTextInputState:snapshot];
            });
            if (is_active == m_text_input_active)
                return;
            m_text_input_active = is_active;
            on_main_thread(view_id_for_blocks, ^(id<LBEngineDelegate> delegate) {
                [delegate engineDidChangeTextInputActive:is_active];
            });
        };

        on_request_alert = [view_id_for_blocks](Utf16String const& message) {
            NSString* string = to_ns_string(message);
            on_main_thread(view_id_for_blocks, ^(id<LBEngineDelegate> delegate) {
                [delegate engineRequestsAlert:string];
            });
        };
        on_request_confirm = [view_id_for_blocks](Utf16String const& message) {
            NSString* string = to_ns_string(message);
            on_main_thread(view_id_for_blocks, ^(id<LBEngineDelegate> delegate) {
                [delegate engineRequestsConfirm:string];
            });
        };
        on_request_prompt = [view_id_for_blocks](Utf16String const& message, Utf16String const& default_text) {
            NSString* string = to_ns_string(message);
            NSString* default_string = to_ns_string(default_text);
            on_main_thread(view_id_for_blocks, ^(id<LBEngineDelegate> delegate) {
                [delegate engineRequestsPrompt:string defaultText:default_string];
            });
        };
        // A link with target=_blank, or window.open(), makes a top-level traversable in the page's process, which
        // needs a view. With one tab, that view is kept out of sight and the first page it navigates to loads in this
        // view instead; the hidden one then closes. What the opener could do with the window it opened is lost.
        on_new_web_view = [this](Web::HTML::ActivateTab, Web::HTML::WebViewHints, WebView::CanonicalTraversable& traversable) {
            auto child = HeadlessWebView::create_child(*this, traversable);
            auto* child_view = child.ptr();
            // The window UI opens the URL in a view and window of its own, with a WebContent of its own, so the opener
            // does not reach it (as noopener would). A view whose delegate does not open windows loads it in place.
            child->on_url_change = [weak_this = make_weak_ptr<VisionWebView>(), child_view, view_id = m_view_id](URL::URL const& url) {
                if (url.scheme() == "about"sv || !weak_this)
                    return;
                static LogRateLimit s_limit { .lines_per_second = 2 };
                if (auto left_out = s_limit.allow(); left_out.has_value())
                    warnln("[ui] view {}: a new window asked for {} ({} more not logged)", view_id, escaped_for_log(url.serialize().bytes_as_string_view(), 300), *left_out);
                NSString* string = to_ns_string(url.serialize().bytes_as_string_view());
                dispatch_async(dispatch_get_main_queue(), ^{
                    for (LBEngineView* view in LBEngine.shared.views) {
                        if (static_cast<u64>(view.identifier) == view_id)
                            [view openWindowFromPage:string];
                    }
                });
                child_view->request_close();
            };
            return adopt_child_web_view(move(child)).handle();
        };
        // An answer is a string the page's own script could also print, so its tag is matched against the scripts this
        // view sent: a page cannot complete another view's script with a forged one.
        on_received_js_console_result = [view_id_for_blocks](WebView::DebuggerValue result) {
            if (result.type != WebView::DebuggerValueType::String)
                return;
            auto text = result.text.to_utf8();
            auto parts = text.bytes_as_string_view().split_view('\x1f', SplitBehavior::KeepEmpty);
            if (parts.size() < 3)
                return;
            auto tag = parts[0].to_number<u64>();
            if (!tag.has_value())
                return;
            auto prefix_length = parts[0].length() + parts[1].length() + 2;
            NSString* payload = parts[1] == "ok"sv ? to_ns_string(text.bytes_as_string_view().substring_view(prefix_length)) : nil;
            if (!payload)
                log_script_throw(view_id_for_blocks, *tag, text.bytes_as_string_view().substring_view(prefix_length));
            u64 script_tag = *tag;
            dispatch_async(dispatch_get_main_queue(), ^{
                [LBEngine.shared finishScript:script_tag ofView:view_id_for_blocks result:payload];
            });
        };
        on_favicon_change = [view_id_for_blocks](Optional<Gfx::Bitmap const&> favicon) {
            CGImageRef image = favicon.has_value() ? copy_frame(*favicon, favicon->size()) : nullptr;
            on_main_thread(view_id_for_blocks, ^(id<LBEngineDelegate> delegate) {
                if ([delegate respondsToSelector:@selector(engineDidChangeFavicon:)])
                    [delegate engineDidChangeFavicon:image];
            });
            // NB: The block above holds its own reference until it has run.
            if (image)
                dispatch_async(dispatch_get_main_queue(), ^{
                    CGImageRelease(image);
                });
        };
        // A page leaving with unsaved work is let go: there is no prompt for it yet.
        on_request_before_unload = [](String const&, Function<void(bool)> on_complete) { on_complete(true); };
        // No file picker yet; an empty choice, rather than a page that waits for one forever.
        on_request_file_picker = [this](auto const&, auto) { file_picker_closed({}); };
        // The view's WebContent thread ended while the view lives on. Loading a page again starts a new one.
        on_web_content_crashed = [this, view_id_for_blocks](auto) {
            warnln("[ui] {:>6} ms  view {}: lost its WebContent", launch_clock().elapsed_milliseconds(), m_view_id);
            on_main_thread(view_id_for_blocks, ^(id<LBEngineDelegate> delegate) {
                if ([delegate respondsToSelector:@selector(engineDidLoseWebContent)])
                    [delegate engineDidLoseWebContent];
            });
        };
        on_request_select_dropdown = [view_id_for_blocks](Gfx::IntPoint, i32, Vector<Web::HTML::SelectItem> items) {
            NSMutableArray<LBSelectOption*>* options = [NSMutableArray array];
            auto add_option = [&](Web::HTML::SelectItemOption const& option, bool in_group) {
                NSString* label = to_ns_string(option.label);
                if (in_group)
                    label = [@"    " stringByAppendingString:label];
                [options addObject:[[LBSelectOption alloc] initWithIdentifier:option.id label:label selected:option.selected enabled:!option.disabled]];
            };
            for (auto const& item : items) {
                item.visit(
                    [&](Web::HTML::SelectItemOption const& option) { add_option(option, false); },
                    [&](Web::HTML::SelectItemOptionGroup const& group) {
                        [options addObject:[[LBSelectOption alloc] initWithIdentifier:-1 label:to_ns_string(group.label) selected:NO enabled:NO]];
                        for (auto const& option : group.items)
                            add_option(option, true);
                    },
                    [&](Web::HTML::SelectItemSeparator const&) {});
            }
            on_main_thread(view_id_for_blocks, ^(id<LBEngineDelegate> delegate) {
                [delegate engineRequestsSelect:options];
            });
        };
    }

    // What a page opens in another tab or window loads in this one, until the window UI makes a view for it.
    virtual ViewImplementation* create_view_for_new_tab_or_window(WebView::IsPrivate is_private) override
    {
        if (is_private != this->is_private())
            return nullptr;
        return this;
    }

    virtual void did_accept_presented_backing_store(i32, Gfx::IntRect) override
    {
        auto presented_at = mach_absolute_time();
        auto frame = backing_stores().displayed_frame();
        if (!frame.has_value() || !frame->shared_image_buffer)
            return;
        auto bitmap = frame->shared_image_buffer->bitmap_if_present();
        if (!bitmap) {
            warnln("[frames] the frame is not in CPU memory");
            return;
        }

        auto image = copy_frame(*bitmap, frame->size);
        if (!image)
            return;
        auto copy_ms = milliseconds_since(presented_at);

        std::lock_guard lock { s_frame_mutex };
        auto& pending = s_pending_frames[m_view_id];
        if (pending.image) {
            CGImageRelease(pending.image);
            ++pending.replaced;
        }
        pending.image = image;
        pending.scale = frame->device_pixel_ratio;
        pending.copy_ms = copy_ms;
        pending.presented_at = presented_at;
        if (!exchange(pending.delivery_scheduled, true)) {
            auto view_id = m_view_id;
            dispatch_async(dispatch_get_main_queue(), ^{
                deliver_newest_frame_on_main_thread(view_id);
            });
        }
    }

    virtual void update_zoom() override
    {
        ViewImplementation::update_zoom();
        double level = zoom_level();
        on_main_thread(m_view_id, ^(id<LBEngineDelegate> delegate) {
            [delegate engineDidChangeZoomLevel:level];
        });
    }

    void report_navigation_state()
    {
        BOOL is_loading = this->is_loading();
        BOOL can_go_back = can_navigate_back();
        BOOL can_go_forward = can_navigate_forward();
        on_main_thread(m_view_id, ^(id<LBEngineDelegate> delegate) {
            [delegate engineDidChangeLoading:is_loading canGoBack:can_go_back canGoForward:can_go_forward];
        });
    }

    Web::DevicePixelPoint device_position(double x, double y) const
    {
        return { static_cast<int>(round(x * m_device_pixel_ratio)), static_cast<int>(round(y * m_device_pixel_ratio)) };
    }

    static Web::MouseEvent mouse_event(Web::MouseEvent::Type type, Web::DevicePixelPoint position, MouseButton button, MouseButton buttons)
    {
        Web::MouseEvent event {};
        event.type = type;
        event.position = position;
        event.screen_position = position;
        event.button = button;
        event.buttons = buttons;
        event.modifiers = KeyModifier::Mod_None;
        return event;
    }

    u64 m_view_id { 0 };
    BOOL m_text_input_active { NO };
};

// Every entry point of LBEngine and LBEngineView is the main thread's (LadybirdEngine.h); a call from another thread
// would race the state that only the main thread touches, so it stops here rather than corrupting it.
void verify_main_thread()
{
    VERIFY(pthread_main_np());
}

void run_queued_work()
{
    std::vector<std::function<void()>> work;
    {
        std::lock_guard lock { s_queue_mutex };
        work.swap(s_queue);
    }
    for (auto& item : work)
        item();
}

struct ViewRequest {
    u64 view_id { 0 };
    std::string url;
    double width { 0 };
    double height { 0 };
    double scale { 1 };
};

// On the Hub's thread. Making the view launches its WebContent thread: one per tab, as upstream's tab process mode
// without site isolation has it.
void create_view(ViewRequest const& request)
{
    if (!s_theme.has_value()) {
        auto theme_path = LexicalPath::join(WebView::s_ladybird_resource_root, "themes"sv, "Default.ini"sv);
        auto theme = Gfx::load_system_theme(theme_path.string());
        if (theme.is_error()) {
            warnln("[ui] no theme: {}", theme.error());
            return;
        }
        s_theme = theme.release_value();
    }
    auto size = Web::DevicePixelSize { static_cast<int>(round(request.width * request.scale)), static_cast<int>(round(request.height * request.scale)) };
    auto view = VisionWebView::create(request.view_id, *s_theme, size, request.scale);
    warnln("[ui] {:>6} ms  view {} created at {}x{} pixels, scale {}", launch_clock().elapsed_milliseconds(), request.view_id, size.width(), size.height(), request.scale);
    auto& view_ref = *view;
    hub_views().set(request.view_id, move(view));
    view_ref.open_input(request.url);
}

// On the Hub's thread. The view closes its page as it goes, the Hub then tells the view's WebContent to close, and its
// thread ends once that WebContent has shut its agent down.
void destroy_view(u64 view_id)
{
    if (hub_views().remove(view_id))
        warnln("[ui] {:>6} ms  view {} destroyed", launch_clock().elapsed_milliseconds(), view_id);
    // After the view, which presents only on this thread: no frame of it can come in later.
    forget_frames_of_view(view_id);
}

ErrorOr<void> run_hub()
{
    LadybirdAVP::install_in_process_service_launcher();
    LadybirdAVP::set_audio_output_to_the_platform(true);

    // Headless, as upstream's terminal view is: views the app shows itself, with no Qt UI process for the Hub to
    // connect to. A headless Hub keeps cookies and history in its database but does not restore sessions.
    auto hub_strings = LadybirdAVP::hub_arguments_for_one_process("ladybird-avp");
    hub_strings.append("--headless=manual");
    Vector<char*> hub_argv;
    Vector<StringView> hub_argument_views;
    for (auto& string : hub_strings) {
        hub_argv.append(const_cast<char*>(string.characters()));
        hub_argument_views.append(string.view());
    }
    hub_argv.append(nullptr);
    Main::Arguments hub_arguments {
        .argc = static_cast<int>(hub_argument_views.size()),
        .argv = hub_argv.data(),
        .strings = hub_argument_views.span(),
    };

    auto application = TRY(Hub::Application::create(hub_arguments, nullptr));
    warnln("[ui] {:>6} ms  Hub application created on its own thread", launch_clock().elapsed_milliseconds());

    {
        std::lock_guard lock { s_queue_mutex };
        s_hub_event_loop = Core::EventLoop::current_weak();
    }
    run_queued_work();

    auto& event_loop = Core::EventLoop::current();
    event_loop.exec();
    return {};
}

}

@implementation LBEngineView {
    // The size the page was last given, for a restore after an unload.
    double _width;
    double _height;
    double _scale;
    // Scripts sent to this view's page and not answered yet, by tag. Only the main thread touches these.
    u64 _nextScriptTag;
    NSMutableDictionary<NSNumber*, void (^)(NSString* _Nullable)>* _pendingScripts;
}

- (instancetype)initWithIdentifier:(NSInteger)identifier
{
    if ((self = [super init]))
        _identifier = identifier;
    return self;
}

- (void)post:(std::function<void(VisionWebView&)>)work
{
    verify_main_thread();
    if (_isDestroyed)
        return;
    post_to_view(static_cast<u64>(_identifier), move(work));
}

- (void)loadInput:(NSString*)text
{
    std::string input = text.UTF8String;
    [self post:[input](VisionWebView& view) { view.open_input(input); }];
}

- (void)goBack
{
    [self post:[](VisionWebView& view) { view.traverse_the_history_by_delta(-1); }];
}

- (void)goForward
{
    [self post:[](VisionWebView& view) { view.traverse_the_history_by_delta(1); }];
}

- (void)reload
{
    [self post:[](VisionWebView& view) { view.reload(); }];
}

- (void)stopLoading
{
    [self post:[](VisionWebView& view) { view.stop_loading(); }];
}

- (void)resizeToWidth:(double)width height:(double)height scale:(double)scale
{
    _width = width;
    _height = height;
    _scale = scale;
    [self post:[=](VisionWebView& view) { view.resize(width, height, scale); }];
}

- (void)startWithURL:(NSString*)url width:(double)width height:(double)height scale:(double)scale
{
    verify_main_thread();
    if (_isStarted || _isDestroyed)
        return;
    _isStarted = YES;
    _width = width;
    _height = height;
    _scale = scale;
    [LBEngine.shared requestHubViewFor:self url:url];
}

- (void)unload
{
    verify_main_thread();
    if (!_isStarted || _isUnloaded || _isDestroyed)
        return;
    _isUnloaded = YES;
    [self abandonScripts];
    auto view_id = static_cast<u64>(_identifier);
    warnln("[ui] {:>6} ms  view {} unloaded", launch_clock().elapsed_milliseconds(), view_id);
    post_to_hub([view_id] { destroy_view(view_id); });
}

- (void)restoreWithURL:(NSString*)url
{
    verify_main_thread();
    if (!_isUnloaded || _isDestroyed)
        return;
    _isUnloaded = NO;
    warnln("[ui] {:>6} ms  view {} restored", launch_clock().elapsed_milliseconds(), _identifier);
    [LBEngine.shared requestHubViewFor:self url:url];
}

- (double)lastWidth
{
    return _width;
}

- (double)lastHeight
{
    return _height;
}

- (double)lastScale
{
    return _scale;
}

- (void)setVisible:(BOOL)visible
{
    auto state = visible ? Web::HTML::VisibilityState::Visible : Web::HTML::VisibilityState::Hidden;
    [self post:[state](VisionWebView& view) { view.set_system_visibility_state(state); }];
}

- (void)openWindowFromPage:(NSString*)url
{
    if (_isDestroyed || _isUnloaded)
        return;
    auto delegate = [LBEngine.shared delegateForView:static_cast<u64>(_identifier)];
    if ([delegate respondsToSelector:@selector(engineRequestsNewWindowWithURL:)])
        [delegate engineRequestsNewWindowWithURL:url];
    else
        [self loadInput:url];
}

- (void)clickAtX:(double)x y:(double)y
{
    [self post:[=](VisionWebView& view) { view.click(x, y); }];
}

- (void)scrollByX:(double)deltaX y:(double)deltaY atX:(double)x y:(double)y phase:(LBScrollPhase)phase
{
    [self post:[=](VisionWebView& view) { view.scroll(deltaX, deltaY, x, y, phase); }];
}

- (void)insertText:(NSString*)text
{
    std::string string = text.UTF8String;
    [self post:[string](VisionWebView& view) { view.commit_text_from_input_method(to_utf16(string)); }];
}

- (void)pressKey:(LBKey)key
{
    [self post:[key](VisionWebView& view) { view.press_key(key); }];
}

- (void)setMarkedText:(NSString*)text
{
    auto string = to_utf16_exact(text);
    [self post:[string = move(string)](VisionWebView& view) { view.set_marked_text_from_input_method(string); }];
}

- (void)commitText:(NSString*)text replacementStart:(NSInteger)start length:(NSInteger)length
{
    // The engine takes 32 bit offsets; anything outside them is no edit a field of this size could ask for.
    if (start < INT32_MIN || start > INT32_MAX || length < 0 || length > INT32_MAX)
        return;
    auto string = to_utf16_exact(text);
    auto replacement_start = static_cast<i32>(start);
    auto replacement_length = static_cast<i32>(length);
    [self post:[string = move(string), replacement_start, replacement_length](VisionWebView& view) {
        view.commit_text_from_input_method(string, replacement_start, replacement_length);
    }];
}

- (void)unmarkText
{
    [self post:[](VisionWebView& view) { view.unmark_text_from_input_method(); }];
}

- (void)answerAlert
{
    [self post:[](VisionWebView& view) { view.alert_closed(); }];
}

- (void)answerConfirm:(BOOL)accepted
{
    bool answer = accepted;
    [self post:[answer](VisionWebView& view) { view.confirm_closed(answer); }];
}

- (void)answerPrompt:(NSString*)text
{
    bool has_text = text != nil;
    std::string string = has_text ? text.UTF8String : "";
    [self post:[has_text, string](VisionWebView& view) {
        if (has_text)
            view.prompt_closed(to_utf16(string));
        else
            view.prompt_closed({});
    }];
}

- (void)answerSelect:(NSInteger)identifier
{
    auto id = static_cast<u32>(identifier);
    [self post:[id](VisionWebView& view) { view.answer_select(id); }];
}

- (void)dismissSelect
{
    [self post:[](VisionWebView& view) { view.answer_select({}); }];
}

- (void)zoomIn
{
    [self post:[](VisionWebView& view) { view.zoom_in(); }];
}

- (void)zoomOut
{
    [self post:[](VisionWebView& view) { view.zoom_out(); }];
}

- (void)resetZoom
{
    [self post:[](VisionWebView& view) { view.reset_zoom(); }];
}

- (void)setZoomLevel:(double)zoomLevel
{
    [self post:[zoomLevel](VisionWebView& view) { view.set_zoom_for_host(zoomLevel); }];
}

- (void)scrollViewportByX:(double)deltaX y:(double)deltaY
{
    [self post:[deltaX, deltaY](VisionWebView& view) { view.page().async_scroll_viewport_by(deltaX, deltaY); }];
}

- (void)evaluateFunctionBody:(NSString*)body completion:(void (^)(NSString* _Nullable))completion
{
    verify_main_thread();
    if (_isDestroyed) {
        completion(nil);
        return;
    }
    if (!_pendingScripts)
        _pendingScripts = [NSMutableDictionary dictionary];
    u64 tag = ++_nextScriptTag;
    _pendingScripts[@(tag)] = [completion copy];
    std::string source = body.UTF8String;
    [self post:[tag, source](VisionWebView& view) { view.evaluate(tag, source); }];
    // An answer that never comes (the document was replaced before the script ran, or the page is stuck) still
    // completes, so that a caller waiting for one is not stuck too.
    __weak LBEngineView* weak_self = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [weak_self finishScript:tag result:nil];
    });
}

- (void)finishScript:(u64)tag result:(NSString*)result
{
    verify_main_thread();
    auto completion = _pendingScripts[@(tag)];
    if (!completion)
        return;
    [_pendingScripts removeObjectForKey:@(tag)];
    completion(result);
}

// A destroyed view's scripts get no answer; each caller hears nil.
- (void)abandonScripts
{
    auto pending = _pendingScripts;
    _pendingScripts = nil;
    for (NSNumber* tag in pending)
        pending[tag](nil);
}

@end

@implementation LBEngine {
    BOOL _hubStarted;
    NSInteger _nextViewIdentifier;
    LBEngineView* _firstView;
    NSMutableArray<LBEngineView*>* _views;
}

+ (LBEngine*)shared
{
    static LBEngine* engine = [[LBEngine alloc] init];
    return engine;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _nextViewIdentifier = 1;
        _views = [NSMutableArray array];
    }
    return self;
}

- (NSArray<LBEngineView*>*)views
{
    return [_views copy];
}

- (void)finishScript:(u64)tag ofView:(u64)viewIdentifier result:(NSString*)result
{
    for (LBEngineView* view in _views) {
        if (static_cast<u64>(view.identifier) == viewIdentifier) {
            [view finishScript:tag result:result];
            return;
        }
    }
}

- (nullable id<LBEngineDelegate>)delegateForView:(u64)identifier
{
    for (LBEngineView* view in _views) {
        if (static_cast<u64>(view.identifier) == identifier)
            return view.usesEngineDelegate ? self.delegate : view.delegate;
    }
    return nil;
}

- (void)startHubIfNeeded
{
    verify_main_thread();
    if (_hubStarted)
        return;
    _hubStarted = YES;

    warnln("[ui] {:>6} ms  starting the Hub thread", launch_clock().elapsed_milliseconds());
    auto thread = Threading::Thread::construct("Hub"sv, []() -> intptr_t {
        if (auto result = run_hub(); result.is_error()) {
            warnln("[ui] the Hub ended with an error: {}", result.error());
            return 1;
        }
        return 0;
    });
    thread->set_stack_size(8 * MiB);
    thread->start();
    thread->detach();
}

- (LBEngineView*)makeViewWithDelegate:(id<LBEngineDelegate>)delegate
{
    verify_main_thread();
    auto* view = [[LBEngineView alloc] initWithIdentifier:_nextViewIdentifier++];
    view.delegate = delegate;
    [_views addObject:view];
    return view;
}

- (void)requestHubViewFor:(LBEngineView*)view url:(NSString*)url
{
    [self startHubIfNeeded];
    ViewRequest request { static_cast<u64>(view.identifier), url.UTF8String, view.lastWidth, view.lastHeight, view.lastScale };
    warnln("[ui] {:>6} ms  view {} requested: {}x{} points at scale {}", launch_clock().elapsed_milliseconds(), request.view_id, request.width, request.height, request.scale);
    post_to_hub([request = move(request)] { create_view(request); });
}

- (LBEngineView*)makeViewWithURL:(NSString*)url width:(double)width height:(double)height scale:(double)scale
{
    auto* view = [self makeViewWithDelegate:nil];
    [view startWithURL:url width:width height:height scale:scale];
    return view;
}

+ (double)footprintMegabytes
{
    return footprint_megabytes();
}

+ (double)availableMemoryMegabytes
{
    return static_cast<double>(os_proc_available_memory()) / (1024.0 * 1024.0);
}

+ (NSInteger)webContentThreadCount
{
    return static_cast<NSInteger>(LadybirdAVP::running_service_count("WebContent"sv));
}

+ (NSInteger)processThreadCount
{
    thread_act_array_t threads = nullptr;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS)
        return -1;
    NSInteger counted = 0;
    for (mach_msg_type_number_t i = 0; i < count; ++i) {
        thread_extended_info_data_t info {};
        mach_msg_type_number_t info_count = THREAD_EXTENDED_INFO_COUNT;
        bool is_lazy_pool = false;
        if (thread_info(threads[i], THREAD_EXTENDED_INFO, reinterpret_cast<thread_info_t>(&info), &info_count) == KERN_SUCCESS) {
            StringView name { info.pth_name, strnlen(info.pth_name, sizeof(info.pth_name)) };
            is_lazy_pool = name.starts_with("GC marker"sv) || name == "DecommitWorker"sv;
        }
        if (!is_lazy_pool)
            ++counted;
        mach_port_deallocate(mach_task_self(), threads[i]);
    }
    vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(threads), count * sizeof(thread_act_t));
    return counted;
}

+ (NSString*)processThreadNames
{
    thread_act_array_t threads = nullptr;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS)
        return @"";
    NSCountedSet* names = [NSCountedSet set];
    for (mach_msg_type_number_t i = 0; i < count; ++i) {
        thread_extended_info_data_t info {};
        mach_msg_type_number_t info_count = THREAD_EXTENDED_INFO_COUNT;
        if (thread_info(threads[i], THREAD_EXTENDED_INFO, reinterpret_cast<thread_info_t>(&info), &info_count) == KERN_SUCCESS)
            [names addObject:info.pth_name[0] ? [NSString stringWithUTF8String:info.pth_name] : @"(unnamed)"];
        mach_port_deallocate(mach_task_self(), threads[i]);
    }
    vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(threads), count * sizeof(thread_act_t));
    NSMutableArray* parts = [NSMutableArray array];
    for (NSString* name in [names.allObjects sortedArrayUsingSelector:@selector(compare:)])
        [parts addObject:[NSString stringWithFormat:@"%@ x%lu", name, static_cast<unsigned long>([names countForObject:name])]];
    return [parts componentsJoinedByString:@", "];
}

+ (NSString*)processThreadCPU
{
    thread_act_array_t threads = nullptr;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS)
        return @"";
    NSMutableDictionary<NSString*, NSNumber*>* usage = [NSMutableDictionary dictionary];
    double total = 0;
    for (mach_msg_type_number_t i = 0; i < count; ++i) {
        thread_extended_info_data_t info {};
        mach_msg_type_number_t info_count = THREAD_EXTENDED_INFO_COUNT;
        if (thread_info(threads[i], THREAD_EXTENDED_INFO, reinterpret_cast<thread_info_t>(&info), &info_count) == KERN_SUCCESS) {
            NSString* name = info.pth_name[0] ? [NSString stringWithUTF8String:info.pth_name] : @"(unnamed)";
            double percent = 100.0 * info.pth_cpu_usage / TH_USAGE_SCALE;
            usage[name] = @(usage[name].doubleValue + percent);
            total += percent;
        }
        mach_port_deallocate(mach_task_self(), threads[i]);
    }
    vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(threads), count * sizeof(thread_act_t));
    NSArray* names = [usage keysSortedByValueUsingComparator:^NSComparisonResult(NSNumber* a, NSNumber* b) { return [b compare:a]; }];
    NSMutableArray* parts = [NSMutableArray arrayWithObject:[NSString stringWithFormat:@"total %.0f%%", total]];
    for (NSString* name in names) {
        if (usage[name].doubleValue >= 1.0)
            [parts addObject:[NSString stringWithFormat:@"%@ %.0f%%", name, usage[name].doubleValue]];
    }
    return [parts componentsJoinedByString:@", "];
}

+ (NSInteger)runningServiceCount:(NSString*)name
{
    char const* characters = name.UTF8String;
    if (!characters)
        return 0;
    return static_cast<NSInteger>(LadybirdAVP::running_service_count(StringView { characters, strlen(characters) }));
}

- (void)startWithURL:(NSString*)url width:(double)width height:(double)height scale:(double)scale
{
    if (_firstView)
        return;
    _firstView = [self makeViewWithURL:url width:width height:height scale:scale];
    _firstView.usesEngineDelegate = YES;
}

- (LBEngineView*)createViewWithURL:(NSString*)url width:(double)width height:(double)height scale:(double)scale delegate:(id<LBEngineDelegate>)delegate
{
    auto* view = [self makeViewWithURL:url width:width height:height scale:scale];
    view.delegate = delegate;
    return view;
}

- (void)destroyView:(LBEngineView*)view
{
    verify_main_thread();
    if (view.isDestroyed)
        return;
    view.isDestroyed = YES;
    [view abandonScripts];
    [_views removeObject:view];
    if (view == _firstView)
        _firstView = nil;
    auto view_id = static_cast<u64>(view.identifier);
    post_to_hub([view_id] { destroy_view(view_id); });
}

- (void)loadInput:(NSString*)text
{
    [_firstView loadInput:text];
}

- (void)goBack
{
    [_firstView goBack];
}

- (void)goForward
{
    [_firstView goForward];
}

- (void)reload
{
    [_firstView reload];
}

- (void)stopLoading
{
    [_firstView stopLoading];
}

- (void)resizeToWidth:(double)width height:(double)height scale:(double)scale
{
    [_firstView resizeToWidth:width height:height scale:scale];
}

- (void)clickAtX:(double)x y:(double)y
{
    [_firstView clickAtX:x y:y];
}

- (void)scrollByX:(double)deltaX y:(double)deltaY atX:(double)x y:(double)y phase:(LBScrollPhase)phase
{
    [_firstView scrollByX:deltaX y:deltaY atX:x y:y phase:phase];
}

- (void)insertText:(NSString*)text
{
    [_firstView insertText:text];
}

- (void)pressKey:(LBKey)key
{
    [_firstView pressKey:key];
}

- (void)answerAlert
{
    [_firstView answerAlert];
}

- (void)answerConfirm:(BOOL)accepted
{
    [_firstView answerConfirm:accepted];
}

- (void)answerPrompt:(NSString*)text
{
    [_firstView answerPrompt:text];
}

- (void)answerSelect:(NSInteger)identifier
{
    [_firstView answerSelect:identifier];
}

- (void)dismissSelect
{
    [_firstView dismissSelect];
}

- (void)zoomIn
{
    [_firstView zoomIn];
}

- (void)zoomOut
{
    [_firstView zoomOut];
}

- (void)resetZoom
{
    [_firstView resetZoom];
}

- (void)setZoomLevel:(double)zoomLevel
{
    [_firstView setZoomLevel:zoomLevel];
}

- (void)scrollViewportByX:(double)deltaX y:(double)deltaY
{
    [_firstView scrollViewportByX:deltaX y:deltaY];
}

- (void)evaluateFunctionBody:(NSString*)body completion:(void (^)(NSString* _Nullable))completion
{
    if (!_firstView) {
        completion(nil);
        return;
    }
    [_firstView evaluateFunctionBody:body completion:completion];
}

@end
