/*
 * ladybird-avp render smoke launcher.
 *
 * Renders one page to a PNG with Ladybird inside a single process. visionOS will not let an app start other programs,
 * so instead of spawning each helper, LibWebView hands every launch to ServiceThreads.cpp (patch 0006), which runs
 * that service's own main on a thread of this process with one end of IPC::Transport::create_paired().
 * The main thread plays the Hub, the way upstream's headless mode runs the Hub with no UI.
 *
 * Usage: ladybird-avp-render <url> <png-path> [--width N] [--height N] [--settle-ms N] [--timeout-s N] [--probe]
 *     --probe logs the primitive storage cage and font fallback facts once the page has loaded (launcher/probe.cpp).
 */

#include "ServiceThreads.h"

#include <AK/Atomic.h>
#include <AK/ByteString.h>
#include <AK/Format.h>
#include <AK/LexicalPath.h>
#include <AK/ScopeGuard.h>
#include <AK/Time.h>
#include <AK/Utf16String.h>
#include <AK/Vector.h>
#include <Hub/Application.h>
#include <LibCore/ElapsedTimer.h>
#include <LibCore/EventLoop.h>
#include <LibCore/Timer.h>
#include <LibGfx/SystemTheme.h>
#include <LibIPC/StartupTransport.h>
#include <LibIPC/TransportHandle.h>
#include <LibMain/Main.h>
#include <LibThreading/Thread.h>
#include <LibURL/Parser.h>
#include <LibWebCommon/WebView/Utilities.h>
#include <LibWebView/Application.h>
#include <LibWebView/HeadlessWebView.h>
#include <LibWebView/Process.h>
#include <LibWebView/ProcessManager.h>
#include <LibWebView/ProcessType.h>
#include <stdlib.h>
#include <unistd.h>
#include <string.h>
#include <time.h>

// launcher/probe.cpp
void run_launcher_probe();

namespace {

using LadybirdAVP::launch_clock;

struct Options {
    ByteString url;
    ByteString png_path;
    int width { 1024 };
    int height { 768 };
    int settle_ms { 500 };
    int timeout_s { 60 };
    bool probe { false };
};

ErrorOr<Options> parse_options(int argc, char** argv)
{
    Options options;
    Vector<ByteString> positional;
    for (int i = 1; i < argc; ++i) {
        StringView argument { argv[i], strlen(argv[i]) };
        auto number = [&](int& out) -> ErrorOr<void> {
            if (i + 1 >= argc)
                return Error::from_string_literal("missing value");
            auto value = StringView { argv[i + 1], strlen(argv[i + 1]) }.to_number<int>();
            if (!value.has_value())
                return Error::from_string_literal("not a number");
            out = *value;
            ++i;
            return {};
        };
        if (argument == "--width"sv)
            TRY(number(options.width));
        else if (argument == "--height"sv)
            TRY(number(options.height));
        else if (argument == "--settle-ms"sv)
            TRY(number(options.settle_ms));
        else if (argument == "--timeout-s"sv)
            TRY(number(options.timeout_s));
        else if (argument == "--probe"sv)
            options.probe = true;
        else
            positional.append(argument);
    }
    if (positional.size() != 2)
        return Error::from_string_literal("usage: ladybird-avp-render <url> <png-path> [--width N] [--height N] [--settle-ms N] [--timeout-s N] [--probe]");
    options.url = positional[0];
    options.png_path = positional[1];
    return options;
}

ErrorOr<int> run(int argc, char** argv)
{
    auto options = TRY(parse_options(argc, argv));
    auto url = URL::Parser::basic_parse(options.url);
    if (!url.has_value())
        return Error::from_string_literal("Not a URL");

    // Every launch LibWebView makes from here on comes to this process's threads.
    LadybirdAVP::install_in_process_service_launcher();

    // The Hub's own arguments, as upstream's headless screenshot mode takes them.
    auto hub_strings = LadybirdAVP::hub_arguments_for_one_process(argv[0]);
    hub_strings.append("--headless=screenshot");
    hub_strings.append(ByteString::formatted("--screenshot-path={}", options.png_path));
    hub_strings.append(ByteString::formatted("--window-width={}", options.width));
    hub_strings.append(ByteString::formatted("--window-height={}", options.height));
    hub_strings.append(options.url);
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
    auto created_ms = launch_clock().elapsed_milliseconds();
    warnln("[launcher] {:>6} ms  Hub application created on the main thread", created_ms);

    // What upstream's Application::execute() does in headless screenshot mode, except that the screenshot waits for
    // the load to finish rather than a fixed number of seconds, and every step is timed.
    auto theme_path = LexicalPath::join(WebView::s_ladybird_resource_root, "themes"sv, "Default.ini"sv);
    auto theme = TRY(Gfx::load_system_theme(theme_path.string()));
    auto view = WebView::HeadlessWebView::create(move(theme), { options.width, options.height });

    auto& event_loop = Core::EventLoop::current();
    i64 load_started_ms = 0;
    i64 load_finished_ms = -1;
    int exit_code = 1;
    bool screenshot_requested = false;

    auto take_screenshot = [&] {
        if (screenshot_requested)
            return;
        screenshot_requested = true;
        auto requested_ms = launch_clock().elapsed_milliseconds();
        view->take_screenshot(WebView::ViewImplementation::ScreenshotType::Full)
            ->when_resolved([&, requested_ms](auto const& path) {
                auto saved_ms = launch_clock().elapsed_milliseconds();
                warnln("[launcher] {:>6} ms  saved {}", saved_ms, path);
                warnln("[timing] hub_created_ms={} load_ms={} screenshot_ms={} total_ms={}",
                    created_ms, load_finished_ms >= 0 ? load_finished_ms - load_started_ms : -1, saved_ms - requested_ms, saved_ms);
                exit_code = 0;
                event_loop.quit(0);
            })
            .when_rejected([&](auto const& error) {
                warnln("[launcher] screenshot failed: {}", error);
                event_loop.quit(1);
            });
    };

    // The page's title reaches the log, so a script can check what the page's JavaScript computed (the smoke page
    // puts the clock there) without reading the PNG.
    view->on_title_change = [](Utf16String const& title) {
        warnln("[page] title: {}", title);
    };

    RefPtr<Core::Timer> settle_timer;
    view->on_load_finish = [&](URL::URL const& finished_url) {
        if (load_finished_ms >= 0)
            return;
        load_finished_ms = launch_clock().elapsed_milliseconds();
        warnln("[launcher] {:>6} ms  load finished: {}", load_finished_ms, finished_url);
        // After the load, so that the WebContent thread has made its GC heap region and the cage in the order the
        // app makes them. Probing first would reserve the cage ahead of the heap, a layout the app never has.
        if (options.probe)
            run_launcher_probe();
        settle_timer = Core::Timer::create_single_shot(AK::Duration::from_milliseconds(options.settle_ms), [&] { take_screenshot(); });
        settle_timer->start();
    };

    auto timeout = Core::Timer::create_single_shot(AK::Duration::from_seconds(options.timeout_s), [&] {
        warnln("[launcher] {:>6} ms  no load finish after {} s; taking the screenshot anyway", launch_clock().elapsed_milliseconds(), options.timeout_s);
        take_screenshot();
    });
    timeout->start();

    load_started_ms = launch_clock().elapsed_milliseconds();
    warnln("[launcher] {:>6} ms  loading {}", load_started_ms, url->serialize());
    view->load_from_browser_ui(*url);

    event_loop.exec();
    // NB: The service threads are still running and hold process-wide state, so this ends the process without
    //     running static destructors under them.
    fflush(stdout);
    fflush(stderr);
    _exit(exit_code);
}

}

int main(int argc, char** argv)
{
    tzset();
    launch_clock().start();
    auto result = run(argc, argv);
    if (result.is_error()) {
        warnln("[launcher] error: {}", result.error());
        return 1;
    }
    return result.value();
}
