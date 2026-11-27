// Smoke test for the visionOS simulator skia build.
//
// A static library build never links, so a clean vcpkg install proves only
// that the sources compiled. Linking this against the installed archives
// proves the Metal and CoreText symbols resolve against the XRSimulator SDK,
// and running it in a simulator proves Ganesh can create a Metal context.

#import <Metal/Metal.h>

#include "include/core/SkFontMgr.h"
#include "include/gpu/ganesh/GrDirectContext.h"
#include "include/gpu/ganesh/mtl/GrMtlBackendContext.h"
#include "include/gpu/ganesh/mtl/GrMtlDirectContext.h"
#include "include/ports/SkFontMgr_mac_ct.h"

#include <cstdio>

int main()
{
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> queue = [device newCommandQueue];

    GrMtlBackendContext backend_context = {};
    backend_context.fDevice.retain((__bridge GrMTLHandle)device);
    backend_context.fQueue.retain((__bridge GrMTLHandle)queue);
    auto context = GrDirectContexts::MakeMetal(backend_context);

    auto font_manager = SkFontMgr_New_CoreText(nullptr);
    int families = font_manager ? font_manager->countFamilies() : -1;

    std::printf("metal context %s, CoreText families %d\n", context ? "ok" : "FAILED", families);
    return (context && families > 0) ? 0 : 1;
}
