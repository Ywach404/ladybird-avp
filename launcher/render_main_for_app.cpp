/*
 * The launcher, compiled for the device app with its main() renamed so that app_main.cpp can call it.
 *
 * A source file property would rename it in the simulator launcher too: both targets share this directory, and source
 * properties belong to the directory, not the target.
 */

#define main ladybird_avp_render_main

// Declared for -Wmissing-prototypes, which exempts main() but not the renamed function. app_main.cpp calls it.
int ladybird_avp_render_main(int argc, char** argv);

#include "main.cpp"
