// Source builds already require the Command Line Tools. Keep the verified
// scripts in this bundle, not in a checkout that may have been moved.
#include <mach-o/dyld.h>
#include <limits.h>
#include <libgen.h>
#include <unistd.h>

int main(int argc, char **argv) {
    char path[PATH_MAX];
    uint32_t size = sizeof(path);
    if (argc < 2 || argc > 3 || _NSGetExecutablePath(path, &size) ||
        chdir(dirname(path)) || chdir("../Resources")) return 64;
    execl("/usr/bin/python3", "python3", "-IB", "-c",
          "import sys,os;sys.path.insert(0,os.getcwd());import uninstall_ui;uninstall_ui.main()",
          argv[1], argv[2], (char *)NULL);
    return 1;
}
