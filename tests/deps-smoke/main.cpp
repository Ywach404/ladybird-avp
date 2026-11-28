// Link and run check for the rest of the visionOS simulator dependency tree.
//
// Each library is a static archive, so a clean vcpkg install proves only that
// it compiled. Linking one executable with every library's installed
// pkg-config link line proves the line is complete against the XRSimulator
// SDK (frameworks, transitive archives), and calling into each one in the
// simulator proves the parts Ladybird relies on are actually compiled in:
// curl's HTTP/2, HTTP/3 and TLS, FFmpeg's dav1d and opus decoders, and so on.

#include <SDL3/SDL.h>
#include <avif/avif.h>
#include <curl/curl.h>
#include <libpsl.h>
#include <mimalloc.h>
#include <openssl/crypto.h>
#include <simdjson.h>
#include <simdutf.h>
#include <sqlite3.h>
#include <woff2/decode.h>
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/avutil.h>
#include <libswresample/swresample.h>
}

#include <cstdio>
#include <cstring>

static int failures = 0;

static void check(char const* what, bool ok, char const* detail)
{
    std::printf("%-4s %-10s %s\n", ok ? "ok" : "FAIL", what, detail);
    if (!ok)
        ++failures;
}

int main()
{
    char buffer[256];

    curl_global_init(CURL_GLOBAL_DEFAULT);
    auto* curl = curl_version_info(CURLVERSION_NOW);
    bool curl_ok = (curl->features & CURL_VERSION_HTTP2) && (curl->features & CURL_VERSION_HTTP3)
        && (curl->features & CURL_VERSION_SSL) && (curl->features & CURL_VERSION_BROTLI)
        && (curl->features & CURL_VERSION_ZSTD);
    std::snprintf(buffer, sizeof buffer, "%s, %s, nghttp2 %s, quic %s", curl->version, curl->ssl_version,
        curl->nghttp2_version, curl->quic_version);
    check("curl", curl_ok, buffer);
    CURL* handle = curl_easy_init();
    check("curl easy", handle != nullptr, "handle created");
    curl_easy_cleanup(handle);

    check("openssl", OPENSSL_version_major() == 3, OpenSSL_version(OPENSSL_VERSION));

    bool av_ok = avcodec_find_decoder_by_name("libdav1d") && avcodec_find_decoder(AV_CODEC_ID_OPUS)
        && avcodec_find_decoder(AV_CODEC_ID_VP9) && avcodec_find_decoder(AV_CODEC_ID_VORBIS);
    std::snprintf(buffer, sizeof buffer, "libavcodec %u, libavutil %u, libswresample %u; libdav1d, opus, vp9, vorbis decoders",
        avcodec_version(), avutil_version(), swresample_version());
    check("ffmpeg", av_ok, buffer);

    sqlite3* db = nullptr;
    bool sqlite_ok = sqlite3_open(":memory:", &db) == SQLITE_OK
        && sqlite3_exec(db, "create table t(x); insert into t values(1);", nullptr, nullptr, nullptr) == SQLITE_OK;
    sqlite3_close(db);
    check("sqlite3", sqlite_ok, sqlite3_libversion());

    int sdl = SDL_GetVersion();
    std::snprintf(buffer, sizeof buffer, "%d.%d.%d", SDL_VERSIONNUM_MAJOR(sdl), SDL_VERSIONNUM_MINOR(sdl), SDL_VERSIONNUM_MICRO(sdl));
    check("sdl3", SDL_VERSIONNUM_MAJOR(sdl) == 3, buffer);

    void* block = mi_malloc(64);
    std::snprintf(buffer, sizeof buffer, "version %d, block usable %zu", mi_version(), mi_usable_size(block));
    check("mimalloc", block != nullptr, buffer);
    mi_free(block);

    psl_ctx_t const* psl = psl_builtin();
    bool psl_ok = psl && psl_is_public_suffix(psl, "co.uk") && !psl_is_public_suffix(psl, "example.co.uk");
    check("libpsl", psl_ok, psl_get_version());

    std::snprintf(buffer, sizeof buffer, "%s, dav1d codec %s", avifVersion(),
        avifCodecName(AVIF_CODEC_CHOICE_AUTO, AVIF_CODEC_FLAG_CAN_DECODE) ?: "none");
    check("libavif", avifCodecName(AVIF_CODEC_CHOICE_DAV1D, AVIF_CODEC_FLAG_CAN_DECODE) != nullptr, buffer);

    check("woff2", woff2::ComputeWOFF2FinalSize(nullptr, 0) == 0, "linked");

    char const ascii[] = "visionOS";
    check("simdutf", simdutf::validate_utf8(ascii, std::strlen(ascii)), simdutf::get_active_implementation()->name().data());

    simdjson::dom::parser parser;
    auto element = parser.parse(simdjson::padded_string(std::string_view("{\"ok\":true}")));
    bool json_ok = !element.error() && element["ok"].get_bool().value_unsafe();
    check("simdjson", json_ok, simdjson::get_active_implementation()->name().c_str());

    std::printf("%s\n", failures ? "FAIL" : "PASS");
    return failures ? 1 : 0;
}
