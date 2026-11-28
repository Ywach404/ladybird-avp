/*
 * ladybird-avp: every Ladybird service on a thread of this process. See ServiceThreads.h.
 */

#include "ServiceThreads.h"

#include <AK/Atomic.h>
#include <AK/Format.h>
#include <AK/ScopeGuard.h>
#include <AK/StringView.h>
#include <LibIPC/StartupTransport.h>
#include <LibIPC/TransportHandle.h>
#include <LibMain/Main.h>
#include <LibThreading/Thread.h>
#include <LibWebView/Process.h>
#include <LibWebView/ProcessManager.h>
#include <LibWebView/ProcessType.h>

// The service mains, renamed at compile time (launcher/CMakeLists.txt).
ErrorOr<int> webcontent_service_main(Main::Arguments);
ErrorOr<int> compositor_service_main(Main::Arguments);
ErrorOr<int> requestserver_service_main(Main::Arguments);
ErrorOr<int> imagedecoder_service_main(Main::Arguments);

namespace LadybirdAVP {

namespace {

using ServiceMain = ErrorOr<int> (*)(Main::Arguments);

struct ServiceEntry {
    StringView name;
    ServiceMain main;
    size_t stack_size;
    // Each of these services keeps state in process globals (LibWeb's main thread VM and plugins, RequestServer's
    // control connection, the Compositor's process features), so a second one cannot share the process. It is refused
    // with an error the Hub reports, rather than left to abort the whole app on a VERIFY.
    Atomic<bool>* running;
};

Atomic<bool> s_web_content_running { false };
Atomic<bool> s_compositor_running { false };
Atomic<bool> s_request_server_running { false };
Atomic<bool> s_image_decoder_running { false };

// Only what showing pages needs. MediaServer, AudioServer, VideoDecoderServer and WebRTCClient are asked for only
// by pages that play media or open peer connections, and a launch that fails is reported to the page as a missing
// service, not a crash.
Optional<ServiceEntry> service_for(WebView::ProcessType type)
{
    switch (type) {
    case WebView::ProcessType::WebContent:
        // The page's JavaScript runs on this thread, and LibJS wants at least as much stack as it gives a worker.
        return ServiceEntry { "WebContent"sv, webcontent_service_main, 16 * MiB, &s_web_content_running };
    case WebView::ProcessType::Compositor:
        return ServiceEntry { "Compositor"sv, compositor_service_main, 8 * MiB, &s_compositor_running };
    case WebView::ProcessType::RequestServer:
        return ServiceEntry { "RequestServer"sv, requestserver_service_main, 8 * MiB, &s_request_server_running };
    case WebView::ProcessType::ImageDecoder:
        return ServiceEntry { "ImageDecoder"sv, imagedecoder_service_main, 8 * MiB, &s_image_decoder_running };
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

    if (entry->running->exchange(true)) {
        warnln("[launcher] {:>6} ms  not starting a second {}: one already runs in this process", launch_clock().elapsed_milliseconds(), entry->name);
        return Error::from_string_literal("A second instance of this service cannot share the process");
    }
    ArmedScopeGuard clear_running { [&] { entry->running->store(false); } };

    Vector<ByteString> argv_strings;
    argv_strings.append(ByteString::formatted("ladybird-avp-{}", entry->name));
    for (auto const& argument : arguments)
        argv_strings.append(argument);

    auto id = s_next_service_id.fetch_add(1);
    warnln("[launcher] {:>6} ms  starting {} on a thread (id {}): {}", launch_clock().elapsed_milliseconds(), entry->name, id, argv_strings);

    auto thread = TRY(Threading::Thread::try_create(entry->name, [entry = *entry, argv_strings = move(argv_strings), handle = move(handle)]() mutable -> intptr_t {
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
        entry.running->store(false);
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

Vector<ByteString> hub_arguments_for_one_process(ByteString program_name)
{
    return {
        move(program_name),
        "--disable-sandbox",
        "--max-site-request-servers=0",
    };
}

}
