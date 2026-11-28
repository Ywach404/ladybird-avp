/*
 * ladybird-avp launcher probe (--probe): facts about the process that a render alone does not show, logged before
 * the render starts.
 *
 * 1. The primitive storage cage: where it is, how large, and where a masked offset can land. The interpreter and
 *    PrimitiveStorage::mask_offset() reach cage bytes as cage_base + (offset & cage_offset_mask), so for any offset,
 *    however corrupted, that address must fall inside the reservation. The probe works it out for hostile offsets and
 *    asks the kernel what lies at the highest address a masked access can touch and just past the reservation.
 * 2. Font fallback for a few CJK and Latin code points: what CoreText picks (family, PostScript name, file), whether
 *    this process can open that file, and what Ladybird's own matcher (Gfx::SystemFontMatcher) makes of it.
 */

#include <AK/Array.h>
#include <AK/ByteString.h>
#include <AK/Format.h>
#include <AK/StringView.h>
#include <LibGC/PrimitiveStorage.h>
#include <LibGfx/Font/Font.h>
#include <LibGfx/Font/FontDatabase.h>
#include <LibGfx/Font/SystemFontMatcher.h>

#include <CoreText/CoreText.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <string.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <unistd.h>

void run_launcher_probe();

namespace {

// What the kernel has at an address: the region that contains it, or the next one above it.
ByteString describe_region(FlatPtr address)
{
    // NB: mach_vm.h is unavailable to visionOS apps; vm_region_64 takes 64-bit addresses on arm64 all the same.
    vm_address_t region = address;
    vm_size_t size = 0;
    vm_region_basic_info_data_64_t info {};
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    auto result = vm_region_64(mach_task_self(), &region, &size, VM_REGION_BASIC_INFO_64, reinterpret_cast<vm_region_info_t>(&info), &count, &object);
    if (result != KERN_SUCCESS)
        return ByteString::formatted("no region at or above {:#x} (kern {})", address, result);
    if (region > address)
        return ByteString::formatted("unmapped; next region {:#x}+{:#x}", region, size);
    return ByteString::formatted("in region {:#x}+{:#x} prot {} max {}", region, size, info.protection, info.max_protection);
}

void probe_cage()
{
    auto& storage = GC::PrimitiveStorage::the();
    if (auto result = storage.ensure_cage(); result.is_error()) {
        warnln("[probe] cage: ensure_cage failed: {}", result.error());
        return;
    }
    auto base = bit_cast<FlatPtr>(storage.cage_base());
    auto size = storage.cage_size();
    auto mask = GC::PrimitiveStorage::cage_offset_mask;
    warnln("[probe] cage: base {:#x} size {:#x} ({} GiB) offset mask {:#x}", base, size, size / GiB, mask);

    // Upstream's mask, for comparison: what 0012 alone left in place.
    static constexpr u64 upstream_mask = 4ull * TiB - 1;
    static constexpr Array<u64, 9> offsets {
        0,
        8ull * GiB - 8,
        8ull * GiB,
        8ull * GiB + 4096,
        32ull * GiB + 12345,
        4ull * TiB - 1,
        4ull * TiB,
        0xdeadbeefcafebabeull,
        NumericLimits<u64>::max(),
    };
    bool all_inside = true;
    for (auto offset : offsets) {
        auto masked = offset & mask;
        // A masked address below the cage's end is inside the reservation; the widest access made there (8 bytes)
        // ends in the guard after it at worst.
        bool inside = masked < size;
        all_inside &= inside;
        auto upstream_masked = offset & upstream_mask;
        warnln("[probe] cage: offset {:#018x} -> +{:#x} {} (upstream mask: +{:#x} {})", offset, masked,
            inside ? "inside" : "OUTSIDE", upstream_masked, upstream_masked < size ? "inside" : "OUTSIDE");
    }
    warnln("[probe] cage: every masked offset inside the reservation: {}", all_inside ? "yes" : "NO");
    warnln("[probe] cage: highest masked address {:#x}: {}", base + mask, describe_region(base + mask));
    warnln("[probe] cage: first byte past the cage {:#x}: {}", base + size, describe_region(base + size));
    warnln("[probe] cage: 2 MiB past the cage {:#x}: {}", base + size + 2 * MiB, describe_region(base + size + 2 * MiB));
    warnln("[probe] cage: upstream mask's highest address {:#x}: {}", base + (upstream_mask & ~0xfffull), describe_region(base + (upstream_mask & ~0xfffull)));
}

ByteString cf_string(CFStringRef string)
{
    if (!string)
        return "(none)";
    char buffer[512];
    if (!CFStringGetCString(string, buffer, sizeof(buffer), kCFStringEncodingUTF8))
        return "(unconvertible)";
    return buffer;
}

ByteString font_path(CTFontRef font)
{
    auto url = static_cast<CFURLRef>(CTFontCopyAttribute(font, kCTFontURLAttribute));
    if (!url)
        return {};
    char path[MAXPATHLEN];
    ByteString result;
    if (CFURLGetFileSystemRepresentation(url, true, reinterpret_cast<UInt8*>(path), sizeof(path)))
        result = path;
    CFRelease(url);
    return result;
}

ByteString open_result(ByteString const& path)
{
    if (path.is_empty())
        return "no file";
    int fd = open(path.characters(), O_RDONLY);
    if (fd < 0)
        return ByteString::formatted("open: {}", strerror(errno));
    struct stat st { };
    if (fstat(fd, &st) != 0) {
        auto error = ByteString::formatted("fstat: {}", strerror(errno));
        close(fd);
        return error;
    }
    char byte = 0;
    auto n = read(fd, &byte, 1);
    close(fd);
    return ByteString::formatted("readable ({} bytes, read {})", st.st_size, n);
}

void probe_code_point(u32 code_point, StringView label)
{
    auto string = CFStringCreateWithBytes(kCFAllocatorDefault, reinterpret_cast<UInt8 const*>(&code_point), sizeof(code_point), kCFStringEncodingUTF32LE, false);
    auto document_font = CTFontCreateUIFontForLanguage(kCTFontUIFontUser, 0, nullptr);
    if (string && document_font) {
        auto font = CTFontCreateForString(document_font, string, CFRangeMake(0, CFStringGetLength(string)));
        if (font) {
            auto family = CTFontCopyFamilyName(font);
            auto postscript = CTFontCopyPostScriptName(font);
            auto path = font_path(font);
            auto variation = CTFontCopyVariation(font);
            warnln("[probe] font U+{:04X} {}: CoreText family '{}' postscript '{}' variation axes {} file '{}' ({})", code_point, label,
                cf_string(family), cf_string(postscript), variation ? CFDictionaryGetCount(variation) : -1, path, open_result(path));
            if (variation)
                CFRelease(variation);
            if (family)
                CFRelease(family);
            if (postscript)
                CFRelease(postscript);
            CFRelease(font);
        }
    }
    if (document_font)
        CFRelease(document_font);
    if (string)
        CFRelease(string);

    auto match = Gfx::SystemFontMatcher::match_code_point(code_point, 400, Gfx::FontWidth::Normal, 0, false);
    if (!match.has_value()) {
        warnln("[probe] font U+{:04X} {}: Ladybird matcher: no match", code_point, label);
        return;
    }
    match->visit(
        [&](Gfx::SystemFontFile const& file) { warnln("[probe] font U+{:04X} {}: Ladybird matcher: file '{}' face {}", code_point, label, file.path, file.ttc_index); },
        [&](Gfx::PlatformFontName const& name) { warnln("[probe] font U+{:04X} {}: Ladybird matcher: platform font by name '{}'", code_point, label, name.postscript_name); });
    auto typeface = Gfx::SystemFontMatcher::load(*match);
    if (typeface.is_error())
        warnln("[probe] font U+{:04X} {}: Ladybird load: {}", code_point, label, typeface.error());
    else
        warnln("[probe] font U+{:04X} {}: Ladybird load: family '{}'", code_point, label, typeface.value()->family());
}

// Font files under a directory, recursively, with the ones whose names say CJK listed.
void walk_fonts(ByteString const& directory, size_t& total, size_t& listed, int depth)
{
    if (depth > 6)
        return;
    auto* dir = opendir(directory.characters());
    if (!dir) {
        if (depth == 0)
            warnln("[probe] fonts: opendir {}: {}", directory, strerror(errno));
        return;
    }
    while (auto* entry = readdir(dir)) {
        StringView name { entry->d_name, strlen(entry->d_name) };
        if (name == "."sv || name == ".."sv)
            continue;
        auto path = ByteString::formatted("{}/{}", directory, name);
        if (entry->d_type == DT_DIR) {
            walk_fonts(path, total, listed, depth + 1);
            continue;
        }
        if (!name.ends_with(".ttc"sv, CaseSensitivity::CaseInsensitive) && !name.ends_with(".ttf"sv, CaseSensitivity::CaseInsensitive) && !name.ends_with(".otf"sv, CaseSensitivity::CaseInsensitive))
            continue;
        ++total;
        for (auto needle : { "PingFang"sv, "Hiragino"sv, "Heiti"sv, "Songti"sv, "Kai"sv, "Han"sv, "CJK"sv, "Gothic"sv, "Mincho"sv }) {
            if (name.contains(needle, CaseSensitivity::CaseInsensitive)) {
                if (listed++ < 40)
                    warnln("[probe] fonts:   {} ({})", path, open_result(path));
                break;
            }
        }
    }
    closedir(dir);
}

void probe_fonts()
{
    auto directories = Gfx::FontDatabase::font_directories();
    if (directories.is_error()) {
        warnln("[probe] fonts: font_directories: {}", directories.error());
    } else {
        for (auto const& directory : directories.value()) {
            size_t total = 0;
            size_t listed = 0;
            walk_fonts(directory.to_byte_string(), total, listed, 0);
            warnln("[probe] fonts: Ladybird directory {}: {} font files, {} with CJK names", directory, total, listed);
        }
    }
    for (auto const* directory : { "/System/Library/PrivateFrameworks/FontServices.framework", "/System/Library/Fonts" }) {
        size_t total = 0;
        size_t listed = 0;
        walk_fonts(directory, total, listed, 0);
        warnln("[probe] fonts: {}: {} font files, {} with CJK names", directory, total, listed);
    }

    probe_code_point(0x7B80, "简 (Han, simplified)"sv);
    probe_code_point(0x4E2D, "中 (Han)"sv);
    probe_code_point(0x65E5, "日 (Han, Japanese line)"sv);
    probe_code_point(0x8A9E, "語 (Han, traditional form)"sv);
    probe_code_point(0x3072, "ひ (hiragana)"sv);
    probe_code_point(0x30AB, "カ (katakana)"sv);
    probe_code_point(0xFF1A, "： (fullwidth colon)"sv);
    probe_code_point(0x41, "A (Latin)"sv);
}

}

void run_launcher_probe()
{
    probe_cage();
    probe_fonts();
}
