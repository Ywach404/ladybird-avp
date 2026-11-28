/*
 * ladybird-avp app: the entry point of the visionOS app, in two modes.
 *
 * Launched with no arguments (a tap in the Home View), it is the browser: the SwiftUI shell in ui/, with Ladybird's
 * Hub and services on threads behind it. Launched with a page to render, it is the render smoke test described below,
 * unchanged from L1.
 *
 * On the headset the launcher runs as an app, not as a program spawned with a command line, so it cannot be given a
 * Mac path to write to or read its local page from. This entry point turns an app launch into a launcher run: the
 * page and the PNG live in places an app may use (its own bundle, its own Documents), and the log goes to a file
 * beside the PNG, because a detached launch (the only kind that keeps the compositor working) has no console.
 *
 * It does not start UIKit. The render needs no window, and a process that never checks in with the system is still
 * allowed to run for well over the few seconds a render takes.
 *
 * Usage (arguments after the bundle id in devicectl device process launch):
 *     <name> <url | local> [launcher options]
 * writes Documents/<name>.png and Documents/<name>.log. "local" is the smoke page copied into the bundle, and
 * "local:<file>" another page of tests/render-smoke, such as local:wasm.html.
 */

#include "ServiceThreads.h"

#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <unistd.h>
#include <vector>

namespace {

// Whether path is non-empty, relative, made only of letters, digits, '.', '_', '-' and '/', and has no ".."
// component. The URL parser would turn "%2e%2e" into "..", and a backslash into a slash, so only these characters pass.
bool is_plain_relative_path(std::string const& path)
{
    if (path.empty() || path[0] == '/')
        return false;
    for (char c : path) {
        bool allowed = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
            || c == '.' || c == '_' || c == '-' || c == '/';
        if (!allowed)
            return false;
    }
    size_t start = 0;
    while (start <= path.size()) {
        size_t end = path.find('/', start);
        if (end == std::string::npos)
            end = path.size();
        if (end - start == 2 && path.compare(start, 2, "..") == 0)
            return false;
        start = end + 1;
    }
    return true;
}

}

// The launcher's main(), renamed at compile time for this target (launcher/CMakeLists.txt).
int ladybird_avp_render_main(int argc, char** argv);

// The browser, in Swift (ui/App.swift).
extern "C" int ladybird_avp_ui_main(int argc, char** argv);

// The multi-view smoke test, through the engine bridge (multi_view_smoke.mm).
extern "C" int ladybird_avp_multi_view_smoke(int argc, char** argv);

// The browser's log goes to Documents/ui.log, for the same reason the render's does: a detached launch has no console.
static int run_browser(int argc, char** argv)
{
    LadybirdAVP::launch_clock().start();
    if (char const* home = getenv("HOME")) {
        std::string log_path = std::string(home) + "/Documents/ui.log";
        if (freopen(log_path.c_str(), "w", stderr)) {
            dup2(fileno(stderr), fileno(stdout));
            setvbuf(stderr, nullptr, _IONBF, 0);
        }
    }
    char const* run = getenv("LADYBIRD_AVP_RUN");
    fprintf(stderr, "[app] run %s\n[app] browser mode\n", run ? run : "unnamed");
    return ladybird_avp_ui_main(argc, argv);
}

int main(int argc, char** argv)
{
    // Spawned by scripts/multi-view-smoke-xrsimulator.sh with a command line, never launched from the Home View.
    if (argc >= 2 && strcmp(argv[1], "--multi-view-smoke") == 0) {
        LadybirdAVP::launch_clock().start();
        return ladybird_avp_multi_view_smoke(argc, argv);
    }

    // A render names a page; anything else (no arguments from the Home View, or options a debugger adds) is the
    // browser.
    if (argc < 3 || argv[1][0] == '-')
        return run_browser(argc, argv);

    // HOME is the app's data container on visionOS; Documents is the part devicectl copies from.
    char const* home = getenv("HOME");
    if (!home)
        return 3;
    std::string documents = std::string(home) + "/Documents";
    std::string name = argv[1];
    std::string png_path = documents + "/" + name + ".png";
    std::string log_path = documents + "/" + name + ".log";

    // First, so that whatever happens next is on record. A PNG left over from an earlier launch would read as a
    // success, so it goes too.
    unlink(png_path.c_str());
    if (!freopen(log_path.c_str(), "w", stderr))
        return 4;
    dup2(fileno(stderr), fileno(stdout));
    setvbuf(stderr, nullptr, _IONBF, 0);

    char executable[PATH_MAX];
    uint32_t size = sizeof(executable);
    if (_NSGetExecutablePath(executable, &size) != 0) {
        fprintf(stderr, "[app] executable path too long\n");
        return 5;
    }
    std::string bundle = executable;
    bundle = bundle.substr(0, bundle.rfind('/'));

    std::string url = argv[2];
    if (url == "local")
        url = "file://" + bundle + "/render-smoke/index.html";
    else if (url.rfind("local:", 0) == 0) {
        // A launch argument is input from whoever can launch the app, so the name stays inside render-smoke/: no
        // absolute path and no ".." component, which would reach the rest of the bundle or the container.
        std::string file = url.substr(6);
        if (!is_plain_relative_path(file)) {
            fprintf(stderr, "[app] local page must be a relative path inside render-smoke: %s\n", file.c_str());
            return 6;
        }
        url = "file://" + bundle + "/render-smoke/" + file;
    }

    std::vector<std::string> strings { argv[0], url, png_path };
    for (int i = 3; i < argc; ++i)
        strings.push_back(argv[i]);
    std::vector<char*> launcher_argv;
    for (auto& string : strings)
        launcher_argv.push_back(string.data());
    launcher_argv.push_back(nullptr);

    // The launching script names each launch, so that it can tell this log from one an earlier launch left behind.
    char const* run = getenv("LADYBIRD_AVP_RUN");
    fprintf(stderr, "[app] run %s\n", run ? run : "unnamed");
    fprintf(stderr, "[app] bundle %s\n[app] home %s\n[app] rendering %s to %s\n", bundle.c_str(), home, url.c_str(), png_path.c_str());
    return ladybird_avp_render_main(static_cast<int>(strings.size()), launcher_argv.data());
}
