// The executable of every program shortcut ExeHarbor makes (~/Applications/ExeHarbor/<Name>.app).
//
// macOS starts it with nothing of ours, so it reads Contents/Resources/launch.conf, one setting
// per line:
//     env NAME=value    set a variable
//     cwd /path         change to this folder
//     log /path         append stdout and stderr to this file
//     arg value         the next argument for the engine's loader
//     open /path.app    open a new instance of that app instead (a Steam game's shortcut opens Steam's)
// then execs Contents/MacOS/loader, a symlink to the engine's signed loader, with the arguments
// it was opened with after those of the file. exec keeps the process, so macOS goes on treating
// it as the shortcut (its name and icon in the Dock and ⌘Tab), while the code that runs, and the
// entitlement it needs, are the loader's.
//
// Built by the app target's "Build launcher" phase into ExeHarbor.app/Contents/Resources.

#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define MAX_ARGS 256

static void fail(const char *what) {
    fprintf(stderr, "ExeHarbor launcher: %s (%s)\n", what, strerror(errno));
    exit(1);
}

int main(int argc, char **argv) {
    char self[PATH_MAX], resolved[PATH_MAX], dir[PATH_MAX], conf[PATH_MAX], loader[PATH_MAX], other[PATH_MAX] = "";
    uint32_t size = sizeof self;
    if (_NSGetExecutablePath(self, &size) != 0) fail("executable path too long");
    // The path macOS started, not the real one: the bundle is the shortcut's.
    strlcpy(resolved, self, sizeof resolved);
    strlcpy(dir, dirname(resolved), sizeof dir);
    snprintf(conf, sizeof conf, "%s/../Resources/launch.conf", dir);
    snprintf(loader, sizeof loader, "%s/loader", dir);

    FILE *file = fopen(conf, "r");
    if (!file) fail("cannot read launch.conf");
    char *args[MAX_ARGS + 2];
    int count = 0;
    args[count++] = loader;
    char *line = NULL;
    size_t capacity = 0;
    ssize_t length;
    while ((length = getline(&line, &capacity, file)) > 0) {
        if (line[length - 1] == '\n') line[--length] = '\0';
        if (strncmp(line, "env ", 4) == 0) {
            char *pair = line + 4, *equals = strchr(pair, '=');
            if (!equals) continue;
            *equals = '\0';
            setenv(pair, equals + 1, 1);
        } else if (strncmp(line, "cwd ", 4) == 0) {
            if (chdir(line + 4) != 0) fail("cannot enter the working folder");
        } else if (strncmp(line, "log ", 4) == 0) {
            int fd = open(line + 4, O_WRONLY | O_CREAT | O_APPEND, 0644);
            if (fd >= 0) { dup2(fd, STDOUT_FILENO); dup2(fd, STDERR_FILENO); close(fd); }
        } else if (strncmp(line, "arg ", 4) == 0 && count < MAX_ARGS) {
            args[count++] = strdup(line + 4);
        } else if (strncmp(line, "open ", 5) == 0) {
            strlcpy(other, line + 5, sizeof other);
        }
    }
    fclose(file);
    free(line);
    // What it was opened with (Steam's shortcut gets a game's address so). An old macOS adds -psn_.
    for (int i = 1; i < argc && count < MAX_ARGS; i++) {
        if (strncmp(argv[i], "-psn_", 5) != 0) args[count++] = argv[i];
    }
    args[count] = NULL;
    if (other[0]) {
        // -n: a running instance would take no arguments.
        char *opener[MAX_ARGS + 6] = {"/usr/bin/open", "-n", other, "--args"};
        int n = 4;
        for (int i = 1; i < count; i++) opener[n++] = args[i];
        opener[n] = NULL;
        execv(opener[0], opener);
        fail("cannot open the app");
    }
    execv(loader, args);
    fail("cannot start the engine");
    return 1;
}
