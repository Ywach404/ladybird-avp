# The single-process launcher for visionOS: every Ladybird service the render needs runs on a thread of one
# executable, connected by IPC::Transport::create_paired() instead of being spawned.
#
# Built inside Ladybird's own CMake tree (patches/ladybird/0006 adds this directory when LADYBIRD_AVP_LAUNCHER_DIR is
# set), so it links the same targets the service executables do and picks up their include paths, definitions and
# link options from those executables rather than restating them here.

set(services_dir "${LADYBIRD_SOURCE_DIR}/Services")

# Each service's own main.cpp, compiled unchanged apart from the name of its entry point, so that several of them can
# live in one executable. The launcher calls them on their threads.
set(service_mains
    "${services_dir}/WebContent/main.cpp"
    "${services_dir}/Compositor/main.cpp"
    "${services_dir}/RequestServer/main.cpp"
    "${services_dir}/ImageDecoder/main.cpp"
    "${services_dir}/MediaServer/main.cpp"
    "${services_dir}/AudioServer/main.cpp"
    "${services_dir}/VideoDecoderServer/main.cpp"
)
set_source_files_properties("${services_dir}/WebContent/main.cpp" PROPERTIES COMPILE_DEFINITIONS "ladybird_main=webcontent_service_main")
set_source_files_properties("${services_dir}/Compositor/main.cpp" PROPERTIES COMPILE_DEFINITIONS "ladybird_main=compositor_service_main")
set_source_files_properties("${services_dir}/RequestServer/main.cpp" PROPERTIES COMPILE_DEFINITIONS "ladybird_main=requestserver_service_main")
set_source_files_properties("${services_dir}/ImageDecoder/main.cpp" PROPERTIES COMPILE_DEFINITIONS "ladybird_main=imagedecoder_service_main")
set_source_files_properties("${services_dir}/MediaServer/main.cpp" PROPERTIES COMPILE_DEFINITIONS "ladybird_main=mediaserver_service_main")
set_source_files_properties("${services_dir}/AudioServer/main.cpp" PROPERTIES COMPILE_DEFINITIONS "ladybird_main=audioserver_service_main")
set_source_files_properties("${services_dir}/VideoDecoderServer/main.cpp" PROPERTIES COMPILE_DEFINITIONS "ladybird_main=videodecoderserver_service_main")

# The sandbox entry points the mains call. Their executables pick these by platform beside main.cpp; on visionOS no
# sandbox is applied (the launcher passes --disable-sandbox, and one would confine the whole app), so the
# unimplemented ones are linked only to satisfy the calls.
set(service_sandboxes
    "${services_dir}/RendererSandboxUnimplemented.cpp"
    "${services_dir}/Compositor/SandboxUnimplemented.cpp"
    "${services_dir}/ImageDecoder/SandboxUnimplemented.cpp"
    "${services_dir}/MediaServer/SandboxUnimplemented.cpp"
    "${services_dir}/AudioServer/SandboxUnimplemented.cpp"
    "${services_dir}/VideoDecoderServer/SandboxUnimplemented.cpp"
)

add_executable(ladybird-avp-render main.cpp probe.cpp ServiceThreads.cpp ${service_mains} ${service_sandboxes})

# The Hub is not one of the threads: the launcher's own main thread is the Hub, as it is in upstream's headless mode.
set(template_executables WebContent Compositor RequestServer ImageDecoder MediaServer AudioServer VideoDecoderServer Hub)
foreach (executable IN LISTS template_executables)
    foreach (property INCLUDE_DIRECTORIES COMPILE_DEFINITIONS COMPILE_OPTIONS LINK_OPTIONS)
        get_target_property(values ${executable} ${property})
        if (values)
            set_property(TARGET ladybird-avp-render APPEND PROPERTY ${property} ${values})
        endif()
    endforeach()
    get_target_property(libraries ${executable} LINK_LIBRARIES)
    if (libraries)
        # LibMain brings its own main(), which this executable has; nothing here references the rest of it.
        list(REMOVE_ITEM libraries LibMain)
        target_link_libraries(ladybird-avp-render PRIVATE ${libraries})
    endif()
endforeach()
target_link_libraries(ladybird-avp-render PRIVATE hubservice hubipc LibWebView LibGfx LibThreading)
# One of the template executables carries the library warning set, which flags the globals in the service mains that
# their own executables are compiled without it for.
target_compile_options(ladybird-avp-render PRIVATE -Wno-exit-time-destructors)

# The visionOS app: the browser when launched from the Home View, and the render smoke test when launched with a page to
# render (scripts/render-smoke-xros.sh). An app is launched, not run with a command line, so app_main.cpp maps a launch
# onto one mode or the other, and calls the launcher's main() renamed for this target (render_main_for_app.cpp) for a
# render. Every setting of the launcher target is copied, so the two cannot drift.
add_executable(ladybird-avp-app app_main.cpp render_main_for_app.cpp probe.cpp ServiceThreads.cpp ui/LadybirdEngine.mm multi_view_smoke.mm ${service_mains} ${service_sandboxes})
foreach (property INCLUDE_DIRECTORIES COMPILE_DEFINITIONS COMPILE_OPTIONS LINK_OPTIONS LINK_LIBRARIES)
    get_target_property(values ladybird-avp-render ${property})
    if (values)
        set_property(TARGET ladybird-avp-app PROPERTY ${property} ${values})
    endif()
endforeach()
set_source_files_properties(ui/LadybirdEngine.mm multi_view_smoke.mm PROPERTIES COMPILE_OPTIONS "-fobjc-arc")

# The SwiftUI shell, compiled by swiftc into a static library that the app links. CMake's own Swift support is not
# enabled for the whole Ladybird tree just for these files; the library is a plain input of the link instead. Swift
# reaches the engine through the one Objective-C header, imported as a bridging header.
set(ui_swift_sources
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/App.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/Browser.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/BrowserToolbar.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/BrowserWindow.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/HoverOutline.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/PageTargets.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/PageTextInput.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/PageView.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/Panorama.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/TabBar.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/WindowPlacements.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/Tabs.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/UIScript.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/ui/ZoomPicker.swift"
)
if (CMAKE_OSX_SYSROOT MATCHES "XRSimulator")
    set(ui_swift_target "arm64-apple-xros${CMAKE_OSX_DEPLOYMENT_TARGET}-simulator")
    set(ui_swift_platform xrsimulator)
else()
    set(ui_swift_target "arm64-apple-xros${CMAKE_OSX_DEPLOYMENT_TARGET}")
    set(ui_swift_platform xros)
endif()
execute_process(COMMAND xcrun --find swiftc OUTPUT_VARIABLE ui_swiftc OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)
get_filename_component(ui_swift_toolchain_lib "${ui_swiftc}/../../lib/swift/${ui_swift_platform}" ABSOLUTE)
set(ui_swift_library "${CMAKE_CURRENT_BINARY_DIR}/libLadybirdUI.a")
add_custom_command(
    OUTPUT "${ui_swift_library}"
    COMMAND "${ui_swiftc}" -target "${ui_swift_target}" -sdk "${CMAKE_OSX_SYSROOT}" -swift-version 5 -O
        -parse-as-library -module-name LadybirdUI
        -import-objc-header "${CMAKE_CURRENT_SOURCE_DIR}/ui/LadybirdEngine.h"
        -module-cache-path "${CMAKE_CURRENT_BINARY_DIR}/swift-module-cache"
        -emit-library -static -o "${ui_swift_library}" ${ui_swift_sources}
    DEPENDS ${ui_swift_sources} "${CMAKE_CURRENT_SOURCE_DIR}/ui/LadybirdEngine.h"
    COMMENT "Compiling the SwiftUI shell"
    VERBATIM
)
add_custom_target(ladybird-avp-ui-swift DEPENDS "${ui_swift_library}")
add_dependencies(ladybird-avp-app ladybird-avp-ui-swift)
target_link_libraries(ladybird-avp-app PRIVATE "${ui_swift_library}")
# The Swift objects ask for their runtime libraries by name (autolinking); these are where the SDK keeps them.
target_link_options(ladybird-avp-app PRIVATE
    "-L${CMAKE_OSX_SYSROOT}/usr/lib/swift" "-L${ui_swift_toolchain_lib}"
    "SHELL:-framework UIKit" "SHELL:-framework SwiftUI" "SHELL:-framework QuartzCore" "SHELL:-framework ImageIO"
    "SHELL:-framework CoreGraphics" "SHELL:-framework Foundation")
