/*
 * ladybird-avp: every Ladybird service on a thread of this process.
 *
 * Shared by the render launcher (main.cpp) and the browser app (ui/). visionOS will not let an app start other
 * programs, so LibWebView hands every helper launch to the launcher installed here (patch 0006), which runs that
 * service's own main on a thread of this process with one end of IPC::Transport::create_paired().
 */

#pragma once

#include <AK/ByteString.h>
#include <AK/Vector.h>
#include <LibCore/ElapsedTimer.h>

namespace LadybirdAVP {

// Milliseconds since the process started its launch clock, for the timings every log line carries.
Core::ElapsedTimer& launch_clock();

// Every launch LibWebView makes from the calling point on comes to this process's threads. Each service thread reports
// its end to the event loop of the Hub, which makes every launch, as a helper process's exit would be reported.
void install_in_process_service_launcher();

// The Hub runs headless in both modes, since the app is its UI, and a headless Hub starts its AudioServer with a null
// output. The browser plays its pages' sound: with this set, an AudioServer is started without --headless, so it opens
// the platform's output. The render smoke test leaves it unset and stays silent.
void set_audio_output_to_the_platform(bool);

// How many threads of the named service (WebContent, ImageDecoder, ...) run now, from start to end. Any thread.
size_t running_service_count(StringView name);

// The Hub's arguments for one process: no sandbox (it would confine the whole app, not one helper) and one shared
// RequestServer (its control connection is a process global, so per-site RequestServers cannot share a process).
// The caller adds its mode and URLs.
Vector<ByteString> hub_arguments_for_one_process(ByteString program_name);

}
