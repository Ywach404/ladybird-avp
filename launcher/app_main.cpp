/*
 * ladybird-avp render smoke app: the device entry point.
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

#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <unistd.h>
#include <vector>

// The launcher's main(), renamed at compile time for this target (launcher/CMakeLists.txt).
int ladybird_avp_render_main(int argc, char** argv);

int main(int argc, char** argv)
{
    if (argc < 3) {
        fprintf(stderr, "usage: %s <name> <url | local> [launcher options]\n", argv[0]);
        return 2;
    }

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
    else if (url.rfind("local:", 0) == 0)
        url = "file://" + bundle + "/render-smoke/" + url.substr(6);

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
