# The single-process launcher for visionOS: every Ladybird service the render needs runs on a thread of one
# executable, connected by IPC::Transport::create_paired() instead of being spawned.
#
# Built inside Ladybird's own CMake tree (patches/ladybird/0006 adds this directory when LADYBIRD_AVP_LAUNCHER_DIR is
# set), so it links the same targets the service executables do and picks up their include paths, definitions and
# link options from those executables rather than restating them here.

set(services_dir "${LADYBIRD_SOURCE_DIR}/Services")

# Each service's own main.cpp, compiled unchanged apart from the name of its entry point, so that four of them can
# live in one executable. The launcher calls them on their threads.
set(service_mains
    "${services_dir}/WebContent/main.cpp"
    "${services_dir}/Compositor/main.cpp"
    "${services_dir}/RequestServer/main.cpp"
    "${services_dir}/ImageDecoder/main.cpp"
)
set_source_files_properties("${services_dir}/WebContent/main.cpp" PROPERTIES COMPILE_DEFINITIONS "ladybird_main=webcontent_service_main")
set_source_files_properties("${services_dir}/Compositor/main.cpp" PROPERTIES COMPILE_DEFINITIONS "ladybird_main=compositor_service_main")
set_source_files_properties("${services_dir}/RequestServer/main.cpp" PROPERTIES COMPILE_DEFINITIONS "ladybird_main=requestserver_service_main")
set_source_files_properties("${services_dir}/ImageDecoder/main.cpp" PROPERTIES COMPILE_DEFINITIONS "ladybird_main=imagedecoder_service_main")

# The sandbox entry points the mains call. Their executables pick these by platform beside main.cpp; on visionOS no
# sandbox is applied (the launcher passes --disable-sandbox, and one would confine the whole app), so the
# unimplemented ones are linked only to satisfy the calls.
set(service_sandboxes
    "${services_dir}/RendererSandboxUnimplemented.cpp"
    "${services_dir}/Compositor/SandboxUnimplemented.cpp"
    "${services_dir}/ImageDecoder/SandboxUnimplemented.cpp"
)

add_executable(ladybird-avp-render main.cpp probe.cpp ${service_mains} ${service_sandboxes})

# The Hub is not one of the threads: the launcher's own main thread is the Hub, as it is in upstream's headless mode.
set(template_executables WebContent Compositor RequestServer ImageDecoder Hub)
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

# The same launcher as an app's executable, for the headset (scripts/render-smoke-xros.sh puts it in a bundle). An app
# is launched, not run with a command line, so app_main.cpp maps a launch onto the launcher's arguments and paths the
# app can use, then calls the launcher's main(), renamed for this target (render_main_for_app.cpp). Every other setting
# is copied from the launcher target, so the two cannot drift.
add_executable(ladybird-avp-render-app app_main.cpp render_main_for_app.cpp probe.cpp ${service_mains} ${service_sandboxes})
foreach (property INCLUDE_DIRECTORIES COMPILE_DEFINITIONS COMPILE_OPTIONS LINK_OPTIONS LINK_LIBRARIES)
    get_target_property(values ladybird-avp-render ${property})
    if (values)
        set_property(TARGET ladybird-avp-render-app PROPERTY ${property} ${values})
    endif()
endforeach()
