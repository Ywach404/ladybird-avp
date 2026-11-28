// Smoke test for the visionOS simulator ANGLE build.
//
// The vcpkg port builds ANGLE through a CMake translation of its gn files,
// and a static library build never links. Linking this against the installed
// archives proves the iOS-family source selection resolves against the
// XRSimulator SDK, and running it proves ANGLE's Metal backend brings up an
// EGL display and a GL ES context that can clear and read back a pixel.

#define EGL_EGL_PROTOTYPES 1
#define GL_GLES_PROTOTYPES 1

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <EGL/eglext_angle.h>
#include <GLES2/gl2.h>

#include <cstdio>

int main()
{
    EGLAttrib const display_attributes[] = {
        EGL_PLATFORM_ANGLE_TYPE_ANGLE, EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE,
        EGL_NONE,
    };
    EGLDisplay display = eglGetPlatformDisplay(EGL_PLATFORM_ANGLE_ANGLE, nullptr, display_attributes);
    EGLint major = 0, minor = 0;
    if (display == EGL_NO_DISPLAY || !eglInitialize(display, &major, &minor)) {
        std::printf("FAIL eglInitialize, error 0x%x\n", eglGetError());
        return 1;
    }

    EGLint const config_attributes[] = {
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
        EGL_NONE,
    };
    EGLConfig config = nullptr;
    EGLint config_count = 0;
    eglChooseConfig(display, config_attributes, &config, 1, &config_count);
    EGLint const surface_attributes[] = { EGL_WIDTH, 4, EGL_HEIGHT, 4, EGL_NONE };
    EGLSurface surface = eglCreatePbufferSurface(display, config, surface_attributes);
    EGLint const context_attributes[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
    EGLContext context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
    if (config_count != 1 || surface == EGL_NO_SURFACE || context == EGL_NO_CONTEXT
        || !eglMakeCurrent(display, surface, surface, context)) {
        std::printf("FAIL context, error 0x%x\n", eglGetError());
        return 1;
    }

    glClearColor(1.0f, 0.5f, 0.0f, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);
    unsigned char pixel[4] = {};
    glReadPixels(0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);

    std::printf("EGL %d.%d\n", major, minor);
    std::printf("GL_VERSION  %s\n", glGetString(GL_VERSION));
    std::printf("GL_RENDERER %s\n", glGetString(GL_RENDERER));
    std::printf("clear read back %u %u %u %u, gl error 0x%x\n", pixel[0], pixel[1], pixel[2], pixel[3], glGetError());

    bool ok = pixel[0] == 255 && pixel[1] >= 127 && pixel[1] <= 128 && pixel[2] == 0 && pixel[3] == 255;
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglTerminate(display);
    std::printf("%s\n", ok ? "PASS" : "FAIL read back");
    return ok ? 0 : 1;
}
