/*
 * ladybird-avp: the browser engine behind the SwiftUI shell. See LadybirdEngine.h.
 *
 * Threads. The main thread is UIKit's and SwiftUI's, and has no Core::EventLoop; nothing here calls into Ladybird
 * from it. The Hub runs on a thread of its own, as the main thread of upstream's headless mode, and owns the one view
 * (VisionWebView below). The main thread reaches the Hub by queueing a closure and waking the Hub's event loop; the
 * Hub reaches the main thread with dispatch_async, carrying only Objective-C objects and plain values across, since
 * AK's reference counts are not atomic.
 *
 * Frames. The Compositor paints into backing stores that the view hands back to it as soon as the next frame is shown,
 * so the main thread must never read one. Each presented frame is copied on the Hub's thread into a CGImage of its
 * own, and only the newest copy that the main thread has not yet taken is kept.
 */

#import "LadybirdEngine.h"

#include "../ServiceThreads.h"

#include <AK/Format.h>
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
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>

#include <functional>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

@interface LBSelectOption ()
- (instancetype)initWithIdentifier:(NSInteger)identifier label:(NSString*)label selected:(BOOL)selected enabled:(BOOL)enabled;
@end

@interface LBEngine ()
- (void)finishScript:(u64)tag result:(nullable NSString*)result;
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

// The newest frame copied on the Hub's thread that the main thread has not taken yet.
struct PendingFrame {
    CGImageRef image { nullptr };
    double scale { 1 };
    double copy_ms { 0 };
    u64 presented_at { 0 };
};

std::mutex s_frame_mutex;
PendingFrame s_pending_frame;
bool s_frame_delivery_scheduled { false };
int s_frames_replaced { 0 };

class VisionWebView;

// What the main thread asks of the view, waiting for the Hub's thread to run it.
std::mutex s_queue_mutex;
std::vector<std::function<void(VisionWebView&)>> s_queue;
RefPtr<Core::WeakEventLoopReference> s_hub_event_loop;
VisionWebView* s_view { nullptr };

void run_queued_work();

void post_to_hub(std::function<void(VisionWebView&)> work)
{
    std::lock_guard lock { s_queue_mutex };
    s_queue.push_back(move(work));
    if (!s_hub_event_loop)
        return;
    auto event_loop = s_hub_event_loop->take();
    if (event_loop.is_alive())
        event_loop->deferred_invoke([] { run_queued_work(); });
}

void on_main_thread(void (^block)(id<LBEngineDelegate> delegate))
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (auto delegate = LBEngine.shared.delegate)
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

void deliver_newest_frame_on_main_thread()
{
    static FrameStatistics statistics;

    PendingFrame frame;
    int replaced = 0;
    {
        std::lock_guard lock { s_frame_mutex };
        frame = exchange(s_pending_frame, {});
        replaced = exchange(s_frames_replaced, 0);
        s_frame_delivery_scheduled = false;
    }
    if (!frame.image)
        return;

    if (auto delegate = LBEngine.shared.delegate)
        [delegate engineDidPresentFrame:frame.image scale:frame.scale];

    statistics.add(frame.copy_ms, milliseconds_since(frame.presented_at));
    statistics.frames_replaced_before_delivery += replaced;
    if (statistics.frames == 60) {
        warnln("[frames] {:>6} ms  60 frames {}x{} @{}: copy avg {:.2} max {:.2} ms; present to shown avg {:.2} max {:.2} ms; {} dropped for a newer one; footprint {:.0} MB",
            launch_clock().elapsed_milliseconds(), CGImageGetWidth(frame.image), CGImageGetHeight(frame.image), frame.scale,
            statistics.copy_ms_total / statistics.frames, statistics.copy_ms_max,
            statistics.delivery_ms_total / statistics.frames, statistics.delivery_ms_max,
            statistics.frames_replaced_before_delivery, footprint_megabytes());
        statistics = {};
    }
    CGImageRelease(frame.image);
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
// only.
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

void log_script_throw(u64 tag, StringView text)
{
    static LogRateLimit s_limit { .lines_per_second = 1 };
    if (auto left_out = s_limit.allow(); left_out.has_value())
        warnln("[ui] script {} threw ({} more not logged): {}", tag, *left_out, escaped_for_log(text, 200));
}

class VisionWebView final : public WebView::HeadlessWebView {
public:
    static NonnullOwnPtr<VisionWebView> create(Core::AnonymousBuffer theme, Web::DevicePixelSize viewport_size, double device_pixel_ratio)
    {
        auto view = adopt_own(*new VisionWebView(move(theme), viewport_size, device_pixel_ratio));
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
    VisionWebView(Core::AnonymousBuffer theme, Web::DevicePixelSize viewport_size, double device_pixel_ratio)
        : HeadlessWebView(move(theme), viewport_size)
    {
        m_device_pixel_ratio = device_pixel_ratio;

        on_url_change = [this](URL::URL const& url) {
            NSString* string = to_ns_string(url.serialize().bytes_as_string_view());
            on_main_thread(^(id<LBEngineDelegate> delegate) {
                [delegate engineDidChangeURL:string];
            });
            report_navigation_state();
        };
        on_title_change = [](Utf16String const& title) {
            NSString* string = to_ns_string(title);
            on_main_thread(^(id<LBEngineDelegate> delegate) {
                [delegate engineDidChangeTitle:string];
            });
        };
        on_loading_state_change = [this](bool) { report_navigation_state(); };
        on_load_finish = [this](URL::URL const& url) {
            static LogRateLimit s_limit { .lines_per_second = 5 };
            if (auto left_out = s_limit.allow(); left_out.has_value())
                warnln("[ui] {:>6} ms  load finished ({} more not logged): {}", launch_clock().elapsed_milliseconds(), *left_out, escaped_for_log(url.serialize().bytes_as_string_view(), 300));
            report_navigation_state();
        };
        on_input_method_state_change = [this] {
            BOOL is_active = input_method_state().is_enabled;
            if (is_active == m_text_input_active)
                return;
            m_text_input_active = is_active;
            on_main_thread(^(id<LBEngineDelegate> delegate) {
                [delegate engineDidChangeTextInputActive:is_active];
            });
        };

        on_request_alert = [](Utf16String const& message) {
            NSString* string = to_ns_string(message);
            on_main_thread(^(id<LBEngineDelegate> delegate) {
                [delegate engineRequestsAlert:string];
            });
        };
        on_request_confirm = [](Utf16String const& message) {
            NSString* string = to_ns_string(message);
            on_main_thread(^(id<LBEngineDelegate> delegate) {
                [delegate engineRequestsConfirm:string];
            });
        };
        on_request_prompt = [](Utf16String const& message, Utf16String const& default_text) {
            NSString* string = to_ns_string(message);
            NSString* default_string = to_ns_string(default_text);
            on_main_thread(^(id<LBEngineDelegate> delegate) {
                [delegate engineRequestsPrompt:string defaultText:default_string];
            });
        };
        // A link with target=_blank, or window.open(), makes a top-level traversable in the page's process, which
        // needs a view. With one tab, that view is kept out of sight and the first page it navigates to loads in this
        // view instead; the hidden one then closes. What the opener could do with the window it opened is lost.
        on_new_web_view = [this](Web::HTML::ActivateTab, Web::HTML::WebViewHints, WebView::CanonicalTraversable& traversable) {
            auto child = HeadlessWebView::create_child(*this, traversable);
            auto* child_view = child.ptr();
            child->on_url_change = [weak_this = make_weak_ptr<VisionWebView>(), child_view](URL::URL const& url) {
                if (url.scheme() == "about"sv || !weak_this)
                    return;
                static LogRateLimit s_limit { .lines_per_second = 2 };
                if (auto left_out = s_limit.allow(); left_out.has_value())
                    warnln("[ui] a new window asked for {}; loading it in the tab ({} more not logged)", escaped_for_log(url.serialize().bytes_as_string_view(), 300), *left_out);
                weak_this->load_from_browser_ui(url);
                child_view->request_close();
            };
            return adopt_child_web_view(move(child)).handle();
        };
        on_received_js_console_result = [](WebView::DebuggerValue result) {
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
                log_script_throw(*tag, text.bytes_as_string_view().substring_view(prefix_length));
            u64 script_tag = *tag;
            dispatch_async(dispatch_get_main_queue(), ^{
                [LBEngine.shared finishScript:script_tag result:payload];
            });
        };
        // A page leaving with unsaved work is let go: there is no prompt for it yet.
        on_request_before_unload = [](String const&, Function<void(bool)> on_complete) { on_complete(true); };
        // No file picker yet; an empty choice, rather than a page that waits for one forever.
        on_request_file_picker = [this](auto const&, auto) { file_picker_closed({}); };
        on_request_select_dropdown = [](Gfx::IntPoint, i32, Vector<Web::HTML::SelectItem> items) {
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
            on_main_thread(^(id<LBEngineDelegate> delegate) {
                [delegate engineRequestsSelect:options];
            });
        };
    }

    // One tab for now: what a page or the user would open in another tab or window loads in this one.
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
        if (s_pending_frame.image) {
            CGImageRelease(s_pending_frame.image);
            ++s_frames_replaced;
        }
        s_pending_frame = { image, frame->device_pixel_ratio, copy_ms, presented_at };
        if (!exchange(s_frame_delivery_scheduled, true))
            dispatch_async(dispatch_get_main_queue(), ^{
                deliver_newest_frame_on_main_thread();
            });
    }

    virtual void update_zoom() override
    {
        ViewImplementation::update_zoom();
        double level = zoom_level();
        on_main_thread(^(id<LBEngineDelegate> delegate) {
            [delegate engineDidChangeZoomLevel:level];
        });
    }

    void report_navigation_state()
    {
        BOOL is_loading = this->is_loading();
        BOOL can_go_back = can_navigate_back();
        BOOL can_go_forward = can_navigate_forward();
        on_main_thread(^(id<LBEngineDelegate> delegate) {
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

    BOOL m_text_input_active { NO };
};

// Every entry point of LBEngine is the main thread's (LadybirdEngine.h); a call from another thread would race the
// state that only the main thread touches, so it stops here rather than corrupting it.
void verify_main_thread()
{
    VERIFY(pthread_main_np());
}

void run_queued_work()
{
    std::vector<std::function<void(VisionWebView&)>> work;
    {
        std::lock_guard lock { s_queue_mutex };
        work.swap(s_queue);
    }
    for (auto& item : work)
        item(*s_view);
}

struct StartRequest {
    std::string url;
    double width { 0 };
    double height { 0 };
    double scale { 1 };
};

ErrorOr<void> run_hub(StartRequest const& request)
{
    LadybirdAVP::install_in_process_service_launcher();

    // Headless, as upstream's terminal view is: a view the app shows itself, with no Qt UI process for the Hub to
    // connect to. A headless Hub keeps cookies and history in its database but does not restore sessions.
    auto hub_strings = LadybirdAVP::hub_arguments_for_one_process("ladybird-avp");
    hub_strings.append("--headless=manual");
    Vector<char*> hub_argv;
    Vector<StringView> hub_views;
    for (auto& string : hub_strings) {
        hub_argv.append(const_cast<char*>(string.characters()));
        hub_views.append(string.view());
    }
    hub_argv.append(nullptr);
    Main::Arguments hub_arguments {
        .argc = static_cast<int>(hub_views.size()),
        .argv = hub_argv.data(),
        .strings = hub_views.span(),
    };

    auto application = TRY(Hub::Application::create(hub_arguments, nullptr));
    warnln("[ui] {:>6} ms  Hub application created on its own thread", launch_clock().elapsed_milliseconds());

    auto theme_path = LexicalPath::join(WebView::s_ladybird_resource_root, "themes"sv, "Default.ini"sv);
    auto theme = TRY(Gfx::load_system_theme(theme_path.string()));
    auto size = Web::DevicePixelSize { static_cast<int>(round(request.width * request.scale)), static_cast<int>(round(request.height * request.scale)) };
    auto view = VisionWebView::create(move(theme), size, request.scale);
    s_view = view.ptr();
    warnln("[ui] {:>6} ms  view created at {}x{} pixels, scale {}", launch_clock().elapsed_milliseconds(), size.width(), size.height(), request.scale);

    {
        std::lock_guard lock { s_queue_mutex };
        s_hub_event_loop = Core::EventLoop::current_weak();
    }
    run_queued_work();

    view->open_input(request.url);

    auto& event_loop = Core::EventLoop::current();
    event_loop.exec();
    return {};
}

}

@implementation LBEngine {
    BOOL _started;
    // Scripts sent to the page and not answered yet, by tag. Only the main thread touches these.
    u64 _nextScriptTag;
    NSMutableDictionary<NSNumber*, void (^)(NSString* _Nullable)>* _pendingScripts;
}

+ (LBEngine*)shared
{
    static LBEngine* engine = [[LBEngine alloc] init];
    return engine;
}

- (void)startWithURL:(NSString*)url width:(double)width height:(double)height scale:(double)scale
{
    verify_main_thread();
    if (_started)
        return;
    _started = YES;

    StartRequest request { url.UTF8String, width, height, scale };
    warnln("[ui] {:>6} ms  starting the Hub thread: {}x{} points at scale {}", launch_clock().elapsed_milliseconds(), width, height, scale);
    auto thread = Threading::Thread::construct("Hub"sv, [request = move(request)]() -> intptr_t {
        if (auto result = run_hub(request); result.is_error()) {
            warnln("[ui] the Hub ended with an error: {}", result.error());
            return 1;
        }
        return 0;
    });
    thread->set_stack_size(8 * MiB);
    thread->start();
    thread->detach();
}

- (void)loadInput:(NSString*)text
{
    verify_main_thread();
    std::string input = text.UTF8String;
    post_to_hub([input](VisionWebView& view) { view.open_input(input); });
}

- (void)goBack
{
    verify_main_thread();
    post_to_hub([](VisionWebView& view) { view.traverse_the_history_by_delta(-1); });
}

- (void)goForward
{
    verify_main_thread();
    post_to_hub([](VisionWebView& view) { view.traverse_the_history_by_delta(1); });
}

- (void)reload
{
    verify_main_thread();
    post_to_hub([](VisionWebView& view) { view.reload(); });
}

- (void)stopLoading
{
    verify_main_thread();
    post_to_hub([](VisionWebView& view) { view.stop_loading(); });
}

- (void)resizeToWidth:(double)width height:(double)height scale:(double)scale
{
    verify_main_thread();
    post_to_hub([=](VisionWebView& view) { view.resize(width, height, scale); });
}

- (void)clickAtX:(double)x y:(double)y
{
    verify_main_thread();
    post_to_hub([=](VisionWebView& view) { view.click(x, y); });
}

- (void)scrollByX:(double)deltaX y:(double)deltaY atX:(double)x y:(double)y phase:(LBScrollPhase)phase
{
    verify_main_thread();
    post_to_hub([=](VisionWebView& view) { view.scroll(deltaX, deltaY, x, y, phase); });
}

- (void)insertText:(NSString*)text
{
    verify_main_thread();
    std::string string = text.UTF8String;
    post_to_hub([string](VisionWebView& view) { view.commit_text_from_input_method(to_utf16(string)); });
}

- (void)pressKey:(LBKey)key
{
    verify_main_thread();
    post_to_hub([key](VisionWebView& view) { view.press_key(key); });
}

- (void)answerAlert
{
    verify_main_thread();
    post_to_hub([](VisionWebView& view) { view.alert_closed(); });
}

- (void)answerConfirm:(BOOL)accepted
{
    verify_main_thread();
    bool answer = accepted;
    post_to_hub([answer](VisionWebView& view) { view.confirm_closed(answer); });
}

- (void)answerPrompt:(NSString*)text
{
    verify_main_thread();
    bool has_text = text != nil;
    std::string string = has_text ? text.UTF8String : "";
    post_to_hub([has_text, string](VisionWebView& view) {
        if (has_text)
            view.prompt_closed(to_utf16(string));
        else
            view.prompt_closed({});
    });
}

- (void)answerSelect:(NSInteger)identifier
{
    verify_main_thread();
    auto id = static_cast<u32>(identifier);
    post_to_hub([id](VisionWebView& view) { view.answer_select(id); });
}

- (void)dismissSelect
{
    verify_main_thread();
    post_to_hub([](VisionWebView& view) { view.answer_select({}); });
}

- (void)zoomIn
{
    verify_main_thread();
    post_to_hub([](VisionWebView& view) { view.zoom_in(); });
}

- (void)zoomOut
{
    verify_main_thread();
    post_to_hub([](VisionWebView& view) { view.zoom_out(); });
}

- (void)resetZoom
{
    verify_main_thread();
    post_to_hub([](VisionWebView& view) { view.reset_zoom(); });
}

- (void)setZoomLevel:(double)zoomLevel
{
    verify_main_thread();
    post_to_hub([zoomLevel](VisionWebView& view) { view.set_zoom_for_host(zoomLevel); });
}

- (void)scrollViewportByX:(double)deltaX y:(double)deltaY
{
    verify_main_thread();
    post_to_hub([deltaX, deltaY](VisionWebView& view) { view.page().async_scroll_viewport_by(deltaX, deltaY); });
}

- (void)evaluateFunctionBody:(NSString*)body completion:(void (^)(NSString* _Nullable))completion
{
    verify_main_thread();
    if (!_pendingScripts)
        _pendingScripts = [NSMutableDictionary dictionary];
    u64 tag = ++_nextScriptTag;
    _pendingScripts[@(tag)] = [completion copy];
    std::string source = body.UTF8String;
    post_to_hub([tag, source](VisionWebView& view) { view.evaluate(tag, source); });
    // An answer that never comes (the document was replaced before the script ran, or the page is stuck) still
    // completes, so that a caller waiting for one is not stuck too.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [self finishScript:tag result:nil];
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

@end
