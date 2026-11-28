/*
 * ladybird-avp: the multi-view smoke test, driven through the engine bridge (ui/LadybirdEngine.h) as a window UI would.
 *
 * Every view the bridge makes has a WebContent thread of its own. This opens three views at once on three pages (one
 * runs a dedicated worker, one builds a heavy page), waits until each has loaded and shown a frame, and writes each
 * view's frame to a PNG; then it destroys one view, waits for its WebContent thread to end, opens another, and writes
 * that one too, beside fresh frames of the two that stayed. Last, it creates and destroys a view a number of times and
 * logs the process's footprint after each, so that a leak per tab shows as growth. Then it closes tabs in the states a
 * user leaves them in: with a dedicated worker running, and while still loading, from disk and from the network.
 *
 * Each page fills its background with a color of its own, which the test reads back from the corner of each view's
 * frame: a frame that showed another view's page fails the run, whatever the PNGs look like.
 *
 * Usage (scripts/multi-view-smoke-xrsimulator.sh): ladybird-avp --multi-view-smoke <out-dir> <pages-dir> [cycles [page]]
 * where page is the one each cycle opens: heavy.html (the default) or colors.html.
 * writes <out-dir>/multi-view-<name>.png, and logs to stderr.
 */

#import "ui/LadybirdEngine.h"

#include "ServiceThreads.h"

#include <AK/Format.h>
#include <AK/StringView.h>
#include <LibWeb/Bindings/MainThreadVM.h>

#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>

#include <mach/mach.h>
#include <malloc/malloc.h>
#include <unistd.h>

#include <functional>
#include <string>
#include <vector>

using LadybirdAVP::launch_clock;

namespace {

double footprint_megabytes()
{
    task_vm_info_data_t info {};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) != KERN_SUCCESS)
        return -1;
    return static_cast<double>(info.phys_footprint) / (1024.0 * 1024.0);
}

// What the system's malloc holds and how many threads the process has, beside the footprint: a WebContent thread that
// does not end shows in the count.
std::string memory_breakdown()
{
    malloc_statistics_t statistics {};
    malloc_zone_statistics(nullptr, &statistics);
    thread_act_array_t threads = nullptr;
    mach_msg_type_number_t thread_count = 0;
    if (task_threads(mach_task_self(), &threads, &thread_count) == KERN_SUCCESS) {
        for (mach_msg_type_number_t i = 0; i < thread_count; ++i)
            mach_port_deallocate(mach_task_self(), threads[i]);
        vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(threads), thread_count * sizeof(thread_act_t));
    }
    char line[200];
    snprintf(line, sizeof(line), "system malloc %.1f MB, %u threads", statistics.size_in_use / (1024.0 * 1024.0), thread_count);
    return line;
}

size_t web_content_threads()
{
    return LadybirdAVP::running_service_count("WebContent"sv);
}

// Runs the main thread's run loop, which delivers the engine's callbacks, until the condition holds or the time is up.
bool wait_until(std::function<bool()> const& condition, double timeout_s)
{
    auto deadline = CFAbsoluteTimeGetCurrent() + timeout_s;
    while (!condition()) {
        if (CFAbsoluteTimeGetCurrent() > deadline)
            return false;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
    }
    return true;
}

void settle(double seconds)
{
    auto deadline = CFAbsoluteTimeGetCurrent() + seconds;
    while (CFAbsoluteTimeGetCurrent() < deadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
}

struct RGB {
    int r { 0 };
    int g { 0 };
    int b { 0 };
};

// The color of one pixel of the frame, drawn into a bitmap of known layout whatever the frame's own is.
RGB pixel_of(CGImageRef image, size_t x, size_t y)
{
    unsigned char pixel[4] = {};
    auto color_space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto context = CGBitmapContextCreate(pixel, 1, 1, 8, 4, color_space, static_cast<uint32_t>(kCGImageAlphaPremultipliedLast) | static_cast<uint32_t>(kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(color_space);
    auto height = CGImageGetHeight(image);
    CGContextDrawImage(context, CGRectMake(-static_cast<CGFloat>(x), -static_cast<CGFloat>(height - 1 - y), CGImageGetWidth(image), height), image);
    CGContextRelease(context);
    return { pixel[0], pixel[1], pixel[2] };
}

}

// One view's side of the test: what its delegate heard.
@interface SmokeView : NSObject <LBEngineDelegate>
@property (nonatomic, copy) NSString* name;
@property (nonatomic, copy) NSString* titlePrefix;
@property (nonatomic) RGB expected;
@property (nonatomic, strong) LBEngineView* view;
@property (nonatomic, copy) NSString* title;
@property (nonatomic) int frames;
@property (nonatomic) int framesAtTitle;
// After a reload, any frame since the reload counts: the page's last frame can arrive before its title does.
@property (nonatomic) int framesAtReload;
@property (nonatomic) BOOL reloaded;
@property (nonatomic) BOOL lostWebContent;
- (CGImageRef)latestFrame;
- (void)forgetFrame;
@end

@implementation SmokeView {
    CGImageRef _latestFrame;
}

- (void)dealloc
{
    if (_latestFrame)
        CGImageRelease(_latestFrame);
}

- (CGImageRef)latestFrame
{
    return _latestFrame;
}

- (void)forgetFrame
{
    if (_latestFrame)
        CGImageRelease(_latestFrame);
    _latestFrame = nullptr;
}

- (BOOL)hasLoaded
{
    if (![_title hasPrefix:_titlePrefix])
        return NO;
    return _reloaded ? _frames > _framesAtReload : _frames > _framesAtTitle;
}

- (void)engineDidPresentFrame:(CGImageRef)frame scale:(double)scale
{
    (void)scale;
    if (_latestFrame)
        CGImageRelease(_latestFrame);
    _latestFrame = CGImageRetain(frame);
    ++_frames;
}

- (void)engineDidChangeURL:(NSString*)url
{
    (void)url;
}

- (void)engineDidChangeTitle:(NSString*)title
{
    _title = [title copy];
    _framesAtTitle = _frames;
    warnln("[smoke] {:>6} ms  view {} ({}): title {}", launch_clock().elapsed_milliseconds(), _view.identifier, _name.UTF8String, title.UTF8String);
}

- (void)engineDidChangeLoading:(BOOL)isLoading canGoBack:(BOOL)canGoBack canGoForward:(BOOL)canGoForward
{
    (void)isLoading;
    (void)canGoBack;
    (void)canGoForward;
}

- (void)engineDidChangeTextInputActive:(BOOL)isActive
{
    (void)isActive;
}

- (void)engineRequestsAlert:(NSString*)message
{
    (void)message;
    [_view answerAlert];
}

- (void)engineRequestsConfirm:(NSString*)message
{
    (void)message;
    [_view answerConfirm:NO];
}

- (void)engineRequestsPrompt:(NSString*)message defaultText:(NSString*)defaultText
{
    (void)message;
    (void)defaultText;
    [_view answerPrompt:nil];
}

- (void)engineRequestsSelect:(NSArray<LBSelectOption*>*)options
{
    (void)options;
    [_view dismissSelect];
}

- (void)engineDidChangeZoomLevel:(double)zoomLevel
{
    (void)zoomLevel;
}

- (void)engineDidLoseWebContent
{
    _lostWebContent = YES;
    warnln("[smoke] view {} ({}) lost its WebContent", _view.identifier, _name.UTF8String);
}

@end

namespace {

constexpr double view_width = 800;
constexpr double view_height = 600;
constexpr double view_scale = 1;

struct Smoke {
    std::string out_dir;
    std::string pages_dir;
    int cycles { 10 };
    NSString* cycle_page { @"heavy.html" };
    // The same pages served over HTTP from the Mac, for a page whose cookies go to the UI side; empty for none.
    std::string http_base;
    int failures { 0 };

    void fail(std::string const& what)
    {
        ++failures;
        warnln("[smoke] FAIL {}", what.c_str());
    }

    SmokeView* open(NSString* name, NSString* page, NSString* title_prefix, RGB expected)
    {
        auto* smoke_view = [[SmokeView alloc] init];
        smoke_view.name = name;
        smoke_view.titlePrefix = title_prefix;
        smoke_view.expected = expected;
        auto url = [NSString stringWithFormat:@"file://%s/%@", pages_dir.c_str(), page];
        smoke_view.view = [LBEngine.shared createViewWithURL:url width:view_width height:view_height scale:view_scale delegate:smoke_view];
        warnln("[smoke] {:>6} ms  opened view {} ({}) on {}", launch_clock().elapsed_milliseconds(), smoke_view.view.identifier, name.UTF8String, url.UTF8String);
        return smoke_view;
    }

    void close(SmokeView* smoke_view)
    {
        warnln("[smoke] {:>6} ms  destroying view {} ({})", launch_clock().elapsed_milliseconds(), smoke_view.view.identifier, smoke_view.name.UTF8String);
        [LBEngine.shared destroyView:smoke_view.view];
        // NB: The test's own copy of the view's last frame would otherwise count against the footprint it measures.
        [smoke_view forgetFrame];
    }

    // Writes the view's newest frame, and checks that its corner shows the color of its own page.
    void snapshot(SmokeView* smoke_view, NSString* suffix)
    {
        auto frame = [smoke_view latestFrame];
        auto name = suffix ? [NSString stringWithFormat:@"%@-%@", smoke_view.name, suffix] : smoke_view.name;
        if (!frame) {
            fail(std::string("no frame from view ") + name.UTF8String);
            return;
        }
        auto path = [NSString stringWithFormat:@"%s/multi-view-%@.png", out_dir.c_str(), name];
        auto destination = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, nullptr);
        if (destination) {
            CGImageDestinationAddImage(destination, frame, nullptr);
            CGImageDestinationFinalize(destination);
            CFRelease(destination);
        }
        auto corner = pixel_of(frame, 10, 10);
        auto expected = smoke_view.expected;
        bool matches = abs(corner.r - expected.r) <= 12 && abs(corner.g - expected.g) <= 12 && abs(corner.b - expected.b) <= 12;
        warnln("[smoke] {:>6} ms  view {} ({}): {}x{} frame to {}; corner rgb({}, {}, {}), its page's rgb({}, {}, {}): {}",
            launch_clock().elapsed_milliseconds(), smoke_view.view.identifier, name.UTF8String, CGImageGetWidth(frame), CGImageGetHeight(frame), path.UTF8String,
            corner.r, corner.g, corner.b, expected.r, expected.g, expected.b, matches ? "its own page" : "NOT its page");
        if (!matches)
            fail(std::string("view ") + name.UTF8String + " shows another page");
    }

    bool wait_for_load(std::vector<SmokeView*> const& views, double timeout_s)
    {
        bool loaded = wait_until([&] {
            for (auto* view : views) {
                if (![view hasLoaded])
                    return false;
            }
            return true;
        },
            timeout_s);
        for (auto* view : views) {
            if (![view hasLoaded])
                fail(std::string("view ") + view.name.UTF8String + " did not load; title " + (view.title ? view.title.UTF8String : "none"));
        }
        return loaded;
    }

    bool wait_for_web_content_threads(size_t count, double timeout_s)
    {
        auto ok = wait_until([&] { return web_content_threads() == count; }, timeout_s);
        if (!ok)
            fail("expected " + std::to_string(count) + " WebContent threads, " + std::to_string(web_content_threads()) + " run");
        return ok;
    }

    int run()
    {
        RGB const blue { 0x1e, 0x6b, 0xd6 };
        RGB const red { 0xd6, 0x2e, 0x1e };
        RGB const green { 0x1e, 0xa3, 0x4a };
        RGB const amber { 0xd6, 0xa2, 0x1e };

        warnln("[smoke] {:>6} ms  footprint before the engine {:.1} MB", launch_clock().elapsed_milliseconds(), footprint_megabytes());

        // 1. Three views at once, three pages, three WebContent threads.
        auto* a = open(@"a-worker", @"worker.html", @"multi A worker=", blue);
        auto* b = open(@"b-colors", @"colors.html", @"multi B colors", red);
        auto* c = open(@"c-heavy", @"heavy.html", @"multi C heavy", green);
        auto load_started = launch_clock().elapsed_milliseconds();
        wait_for_load({ a, b, c }, 90);
        warnln("[smoke] {:>6} ms  three views loaded together in {} ms; {} WebContent threads; footprint {:.1} MB",
            launch_clock().elapsed_milliseconds(), launch_clock().elapsed_milliseconds() - load_started, web_content_threads(), footprint_megabytes());
        if (web_content_threads() != 3)
            fail("three views, " + std::to_string(web_content_threads()) + " WebContent threads");
        snapshot(a, nil);
        snapshot(b, nil);
        snapshot(c, nil);

        // 2. Close one: its WebContent thread ends, and the other two go on.
        close(b);
        wait_for_web_content_threads(2, 30);
        settle(1);
        warnln("[smoke] {:>6} ms  view b closed; {} WebContent threads; footprint {:.1} MB", launch_clock().elapsed_milliseconds(), web_content_threads(), footprint_megabytes());

        // 3. Open another, and look at all three again.
        auto* d = open(@"d-opened", @"page-d.html", @"multi D opened", amber);
        wait_for_load({ d }, 60);
        if (web_content_threads() != 3)
            fail("after opening d, " + std::to_string(web_content_threads()) + " WebContent threads");
        snapshot(d, nil);
        // Fresh frames of the two that stayed: a reload repaints each, through the thread that hosts it.
        for (auto* view : { a, c }) {
            view.title = nil;
            view.framesAtReload = view.frames;
            view.reloaded = YES;
        }
        [a.view reload];
        [c.view reload];
        wait_for_load({ a, c }, 60);
        // NB: The frame that shows the page's last change may follow its title.
        settle(0.5);
        snapshot(a, @"after");
        snapshot(c, @"after");
        for (auto* view : { a, c, d }) {
            if (view.lostWebContent)
                fail(std::string("view ") + view.name.UTF8String + " lost its WebContent");
        }

        // 4. Memory: one view each step, created and destroyed, measured once its WebContent thread has ended.
        close(a);
        close(c);
        close(d);
        wait_for_web_content_threads(0, 30);
        settle(2);
        auto with_no_view = footprint_megabytes();
        warnln("[smoke] {:>6} ms  no views; footprint {:.1} MB", launch_clock().elapsed_milliseconds(), with_no_view);

        std::vector<double> after_cycle;
        for (int cycle = 1; cycle <= cycles; ++cycle) {
            // NB: A pool per cycle, so that nothing the test itself made in a cycle outlives it.
            @autoreleasepool {
                bool const heavy = [cycle_page isEqualToString:@"heavy.html"];
                auto* view = open([NSString stringWithFormat:@"cycle-%d", cycle], cycle_page, heavy ? @"multi C heavy" : @"multi B colors", heavy ? green : red);
                wait_for_load({ view }, 60);
                auto with_view = footprint_megabytes();
                close(view);
                wait_for_web_content_threads(0, 30);
                settle(1);
                auto after = footprint_megabytes();
                after_cycle.push_back(after);
                warnln("[memory] cycle {}: with the view {:.1} MB, after it closed {:.1} MB ({})", cycle, with_view, after, memory_breakdown().c_str());
            }
        }
        if (!after_cycle.empty()) {
            auto first = after_cycle.front();
            auto last = after_cycle.back();
            warnln("[memory] {} cycles: no views {:.1} MB, after the first {:.1} MB, after the last {:.1} MB, {:.2} MB per cycle from the first to the last",
                cycles, with_no_view, first, last, cycles > 1 ? (last - first) / (cycles - 1) : 0.0);

            // LibGC keeps the blocks a heap gave up for a while before their pages go back to the system, and only a
            // collection in some heap sends them back. So the same footprint again once that has happened: after a
            // wait longer than that while, and a light view that collects once.
            settle(8);
            @autoreleasepool {
                auto* view = open(@"after-idle", @"colors.html", @"multi B colors", red);
                wait_for_load({ view }, 60);
                close(view);
                wait_for_web_content_threads(0, 30);
            }
            settle(2);
            auto after_idle = footprint_megabytes();
            warnln("[memory] after an idle wait and one light view: {:.1} MB, {:.2} MB per cycle above the first ({})",
                after_idle, cycles > 1 ? (after_idle - first) / (cycles - 1) : 0.0, memory_breakdown().c_str());
        }

        // 5. What one more view costs: one, two and three of them on the heavy page.
        std::vector<SmokeView*> open_views;
        double previous = footprint_megabytes();
        for (int count = 1; count <= 3; ++count) {
            open_views.push_back(open([NSString stringWithFormat:@"extra-%d", count], @"heavy.html", @"multi C heavy", green));
            wait_for_load({ open_views.back() }, 60);
            settle(1);
            auto now = footprint_megabytes();
            warnln("[memory] {} views open: footprint {:.1} MB, {:.1} MB more than with {}", count, now, now - previous, count - 1);
            previous = now;
        }
        for (auto* view : open_views)
            close(view);
        wait_for_web_content_threads(0, 30);

        // 6. Teardown in the states a user leaves a tab in: with a dedicated worker running (its thread has to end
        //    with the tab's), and while still loading, at once, after 100 ms and after 500 ms, on the heavy page, on a
        //    page with an image and on a page from the network. Every WebContent and worker thread has to end each time.
        settle(1);
        auto threads_before = memory_breakdown();
        for (int cycle = 1; cycle <= 3; ++cycle) {
            @autoreleasepool {
                auto* view = open([NSString stringWithFormat:@"worker-%d", cycle], @"worker.html", @"multi A worker=", blue);
                wait_for_load({ view }, 60);
                close(view);
                wait_for_web_content_threads(0, 30);
            }
            auto closed_at = launch_clock().elapsed_milliseconds();
            bool workers_ended = wait_until([] { return Web::Bindings::worker_agent_count() == 0; }, 10);
            warnln("[teardown] worker page {}: {} worker agents {} ms after its WebContent ended, {}", cycle, Web::Bindings::worker_agent_count(),
                launch_clock().elapsed_milliseconds() - closed_at, memory_breakdown().c_str());
            if (!workers_ended)
                fail("a closed tab's worker agent lives on");
        }
        // Closed while busy: two workers flooding the page with messages and the page answering each, and (over HTTP) a
        // page looping on document.cookie, whose WebContent is waiting on the UI side when the tab closes.
        auto close_busy = [&](SmokeView* view, char const* what) {
            // NB: A page that loops never presents another frame; its title says it got going.
            wait_until([&] { return [view.title hasPrefix:view.titlePrefix]; }, 30);
            if (![view.title hasPrefix:view.titlePrefix])
                fail(std::string("busy page did not get going: ") + what);
            settle(1);
            close(view);
            bool ended = wait_for_web_content_threads(0, 30);
            bool workers_ended = wait_until([] { return Web::Bindings::worker_agent_count() == 0; }, 10);
            warnln("[teardown] {} closed: WebContent ended {}, {} worker agents, {}", what, ended, Web::Bindings::worker_agent_count(), memory_breakdown().c_str());
            if (!workers_ended)
                fail(std::string("workers of a closed tab live on: ") + what);
        };
        for (int cycle = 1; cycle <= 2; ++cycle) {
            @autoreleasepool {
                close_busy(open([NSString stringWithFormat:@"flood-%d", cycle], @"worker-flood.html", @"multi E flooding", { 0x7a, 0x1e, 0xd6 }), "worker flood");
            }
        }
        if (!http_base.empty()) {
            for (int cycle = 1; cycle <= 2; ++cycle) {
                @autoreleasepool {
                    auto* view = [[SmokeView alloc] init];
                    view.name = [NSString stringWithFormat:@"cookies-%d", cycle];
                    view.titlePrefix = @"multi F cookies";
                    view.expected = { 0x55, 0x55, 0x55 };
                    auto url = [NSString stringWithFormat:@"%s/cookie-loop.html", http_base.c_str()];
                    view.view = [LBEngine.shared createViewWithURL:url width:view_width height:view_height scale:view_scale delegate:view];
                    close_busy(view, "cookie loop");
                }
            }
        } else {
            warnln("[teardown] no HTTP server; the cookie loop is not run");
        }

        // NB: The render smoke page decodes an image, so its tab has an ImageDecoder thread too.
        for (NSString* page in @[ @"heavy.html", @"../render-smoke/index.html", @"https://example.com/" ]) {
            for (int delay_ms : { 0, 100, 500 }) {
                @autoreleasepool {
                    auto* view = [[SmokeView alloc] init];
                    view.name = [NSString stringWithFormat:@"early-%d", delay_ms];
                    view.titlePrefix = @"";
                    auto url = [page hasPrefix:@"https:"] ? page : [NSString stringWithFormat:@"file://%s/%@", pages_dir.c_str(), page];
                    view.view = [LBEngine.shared createViewWithURL:url width:view_width height:view_height scale:view_scale delegate:view];
                    settle(delay_ms / 1000.0);
                    close(view);
                    wait_for_web_content_threads(0, 30);
                    settle(0.5);
                }
                warnln("[teardown] {} closed after {} ms: {} WebContent threads, {}", page.UTF8String, delay_ms, web_content_threads(), memory_breakdown().c_str());
            }
        }
        warnln("[teardown] threads before {}, after {}; footprint {:.1} MB", threads_before.c_str(), memory_breakdown().c_str(), footprint_megabytes());

        warnln("[smoke] done: {} failures", failures);
        return failures == 0 ? 0 : 1;
    }
};

}

extern "C" int ladybird_avp_multi_view_smoke(int argc, char** argv);

extern "C" int ladybird_avp_multi_view_smoke(int argc, char** argv)
{
    // argv: <program> --multi-view-smoke <out-dir> <pages-dir> [cycles]
    if (argc < 4) {
        warnln("usage: {} --multi-view-smoke <out-dir> <pages-dir> [cycles]", argv[0]);
        return 2;
    }
    Smoke smoke;
    smoke.out_dir = argv[2];
    smoke.pages_dir = argv[3];
    if (argc > 4)
        smoke.cycles = atoi(argv[4]);
    if (argc > 5)
        smoke.cycle_page = [NSString stringWithUTF8String:argv[5]];
    if (argc > 6)
        smoke.http_base = argv[6];
    int result = 0;
    @autoreleasepool {
        result = smoke.run();
    }
    // NB: The service threads still run and hold process-wide state, so the process ends without static destructors.
    fflush(stdout);
    fflush(stderr);
    _exit(result);
}
