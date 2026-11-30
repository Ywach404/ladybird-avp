/*
 * ladybird-avp: every Ladybird service on a thread of this process. See ServiceThreads.h.
 */

#include "ServiceThreads.h"

#include <AK/Atomic.h>
#include <AK/Format.h>
#include <AK/ScopeGuard.h>
#include <AK/StringView.h>
#include <LibCore/EventLoop.h>
#include <LibIPC/StartupTransport.h>
#include <LibIPC/TransportHandle.h>
#include <LibMain/Main.h>
#include <LibThreading/Thread.h>
#include <LibWebView/Application.h>
#include <LibWebView/Process.h>
#include <LibWebView/ProcessManager.h>
#include <LibWebView/ProcessType.h>

// The service mains, renamed at compile time (launcher/CMakeLists.txt).
ErrorOr<int> webcontent_service_main(Main::Arguments);
ErrorOr<int> compositor_service_main(Main::Arguments);
ErrorOr<int> requestserver_service_main(Main::Arguments);
ErrorOr<int> imagedecoder_service_main(Main::Arguments);
ErrorOr<int> mediaserver_service_main(Main::Arguments);
ErrorOr<int> audioserver_service_main(Main::Arguments);
ErrorOr<int> videodecoderserver_service_main(Main::Arguments);

namespace LadybirdAVP {

namespace {

using ServiceMain = ErrorOr<int> (*)(Main::Arguments);

struct ServiceEntry {
    StringView name;
    ServiceMain main;
    size_t stack_size;
    // How many threads of the service run now.
    Atomic<size_t>* running;
    // RequestServer keeps its control connection and the Compositor its process features in process globals, so a
    // second one cannot share the process; it is refused with an error the Hub reports, rather than left to abort the
    // whole app on a VERIFY. WebContent (one per tab) and ImageDecoder (one per WebContent that decodes) keep theirs
    // per thread on visionOS (patch 0040), and so do the media services (patch 0060): the Hub starts a MediaServer
    // and an AudioServer for each WebContent that plays media, and a VideoDecoderServer for a MediaServer that asks
    // for one, so any number of them run.
    bool only_one;
};

Atomic<size_t> s_web_content_running { 0 };
Atomic<size_t> s_compositor_running { 0 };
Atomic<size_t> s_request_server_running { 0 };
Atomic<size_t> s_image_decoder_running { 0 };
Atomic<size_t> s_media_server_running { 0 };
Atomic<size_t> s_audio_server_running { 0 };
Atomic<size_t> s_video_decoder_server_running { 0 };

Atomic<bool> s_audio_output_to_the_platform { false };

// The Hub's event loop, which hears of each service thread's end.
RefPtr<Core::WeakEventLoopReference> s_hub_event_loop;

// Reports the end of the service thread it lives on as it is destroyed, which a thread's own locals are even when the
// thread ends inside a service (pthread_exit) rather than by returning from its main.
struct ServiceThreadEnd {
    StringView name;
    pid_t id { 0 };
    Atomic<size_t>* running { nullptr };
    RefPtr<Core::WeakEventLoopReference> hub_event_loop;

    ~ServiceThreadEnd()
    {
        if (!running)
            return;
        running->fetch_sub(1);
        warnln("[launcher] {:>6} ms  {} thread {} ended", launch_clock().elapsed_milliseconds(), name, id);
        if (!hub_event_loop)
            return;
        auto event_loop = hub_event_loop->take();
        if (!event_loop.is_alive())
            return;
        event_loop->deferred_invoke([id = id] {
            WebView::Application::process_manager().in_process_service_did_exit(id);
        });
        event_loop->wake();
    }
};

// What showing pages and playing their media needs. WebRTCClient is asked for only by pages that open peer
// connections (its Rust crate does not build for visionOS), and a launch that fails is reported to the page as a
// missing service, not a crash.
Optional<ServiceEntry> service_for(WebView::ProcessType type)
{
    switch (type) {
    case WebView::ProcessType::WebContent:
        // The page's JavaScript runs on this thread, and LibJS wants at least as much stack as it gives a worker.
        return ServiceEntry { "WebContent"sv, webcontent_service_main, 16 * MiB, &s_web_content_running, false };
    case WebView::ProcessType::Compositor:
        return ServiceEntry { "Compositor"sv, compositor_service_main, 8 * MiB, &s_compositor_running, true };
    case WebView::ProcessType::RequestServer:
        return ServiceEntry { "RequestServer"sv, requestserver_service_main, 8 * MiB, &s_request_server_running, true };
    case WebView::ProcessType::ImageDecoder:
        return ServiceEntry { "ImageDecoder"sv, imagedecoder_service_main, 8 * MiB, &s_image_decoder_running, false };
    case WebView::ProcessType::MediaServer:
        return ServiceEntry { "MediaServer"sv, mediaserver_service_main, 8 * MiB, &s_media_server_running, false };
    case WebView::ProcessType::AudioServer:
        return ServiceEntry { "AudioServer"sv, audioserver_service_main, 8 * MiB, &s_audio_server_running, false };
    case WebView::ProcessType::VideoDecoderServer:
        return ServiceEntry { "VideoDecoderServer"sv, videodecoderserver_service_main, 8 * MiB, &s_video_decoder_server_running, false };
    default:
        return {};
    }
}

// Above PID_MAX (99999 on Darwin), so no real process ever has one of these ids, and a kill() that LibWebView sends
// to a "helper" it thinks is stuck fails with ESRCH instead of reaching anything.
Atomic<pid_t> s_next_service_id { 1'000'000 };

ErrorOr<pid_t> start_service_thread(WebView::ProcessType type, ReadonlySpan<ByteString> arguments, IPC::TransportHandle handle)
{
    auto entry = service_for(type);
    if (!entry.has_value()) {
        warnln("[launcher] {:>6} ms  not starting {}: it does not run in one process yet", launch_clock().elapsed_milliseconds(), WebView::process_name_from_type(type));
        return Error::from_string_literal("This service does not run in the single-process launcher");
    }

    if (entry->only_one) {
        size_t expected = 0;
        if (!entry->running->compare_exchange_strong(expected, 1)) {
            warnln("[launcher] {:>6} ms  not starting a second {}: one already runs in this process", launch_clock().elapsed_milliseconds(), entry->name);
            return Error::from_string_literal("A second instance of this service cannot share the process");
        }
    } else {
        entry->running->fetch_add(1);
    }
    ArmedScopeGuard clear_running { [&] { entry->running->fetch_sub(1); } };

    Vector<ByteString> argv_strings;
    argv_strings.append(ByteString::formatted("ladybird-avp-{}", entry->name));
    for (auto const& argument : arguments) {
        if (type == WebView::ProcessType::AudioServer && argument == "--headless"sv && s_audio_output_to_the_platform.load())
            continue;
        argv_strings.append(argument);
    }

    // NB: Every launch comes from the Hub's thread, whose event loop runs by the time the first service starts.
    if (!s_hub_event_loop)
        s_hub_event_loop = Core::EventLoop::current_weak();

    auto id = s_next_service_id.fetch_add(1);
    warnln("[launcher] {:>6} ms  starting {} on a thread (id {}): {}", launch_clock().elapsed_milliseconds(), entry->name, id, argv_strings);

    auto thread = TRY(Threading::Thread::try_create(entry->name, [entry = *entry, id, argv_strings = move(argv_strings), handle = move(handle)]() mutable -> intptr_t {
        static thread_local ServiceThreadEnd thread_end;
        thread_end.name = entry.name;
        thread_end.id = id;
        thread_end.hub_event_loop = s_hub_event_loop;
        thread_end.running = entry.running;
        IPC::set_startup_transport_for_current_thread(move(handle));

        Vector<char*> argv;
        Vector<StringView> strings;
        for (auto& argument : argv_strings) {
            argv.append(const_cast<char*>(argument.characters()));
            strings.append(argument.view());
        }
        argv.append(nullptr);

        auto result = entry.main({
            .argc = static_cast<int>(strings.size()),
            .argv = argv.data(),
            .strings = strings.span(),
        });
        if (result.is_error()) {
            warnln("[launcher] {:>6} ms  {} ended with an error: {}", launch_clock().elapsed_milliseconds(), entry.name, result.error());
            return 1;
        }
        warnln("[launcher] {:>6} ms  {} returned {}", launch_clock().elapsed_milliseconds(), entry.name, result.value());
        return result.value();
    }));
    thread->set_stack_size(entry->stack_size);
    TRY(thread->try_start());
    clear_running.disarm();
    // NB: Nothing joins a service thread. The process ends with the services still running.
    thread->detach();
    return id;
}

}

Core::ElapsedTimer& launch_clock()
{
    static Core::ElapsedTimer s_clock { Core::TimerType::Precise };
    return s_clock;
}

void install_in_process_service_launcher()
{
    WebView::Process::set_in_process_service_launcher(start_service_thread);
}

void set_audio_output_to_the_platform(bool enabled)
{
    s_audio_output_to_the_platform.store(enabled);
}

size_t running_service_count(StringView name)
{
    for (auto type : { WebView::ProcessType::WebContent, WebView::ProcessType::Compositor, WebView::ProcessType::RequestServer, WebView::ProcessType::ImageDecoder,
             WebView::ProcessType::MediaServer, WebView::ProcessType::AudioServer, WebView::ProcessType::VideoDecoderServer }) {
        auto entry = service_for(type);
        if (entry.has_value() && entry->name == name)
            return entry->running->load();
    }
    return 0;
}

Vector<ByteString> hub_arguments_for_one_process(ByteString program_name)
{
    return {
        move(program_name),
        "--disable-sandbox",
        "--max-site-request-servers=0",
    };
}

}
