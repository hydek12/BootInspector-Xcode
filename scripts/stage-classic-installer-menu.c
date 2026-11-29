/* Stage a Finder startup chooser on a disposable, writable copy of a classic HFS donor.
 * Build with hfsutils's libhfs. The input installer volumes are opened read-only. */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <hfs.h>

static void check(int ok, const char *action, const char *path)
{
    if (ok) return;
    fprintf(stderr, "%s %s: %s\n", action, path, hfs_error ? hfs_error : "unexpected result");
    exit(1);
}

static void join(char *out, size_t limit, const char *directory, const char *name, int folder)
{
    int length = snprintf(out, limit, "%s%s%s", directory, name, folder ? ":" : "");
    check(length >= 0 && (size_t)length < limit, "Path too long:", name);
}

static void remove_donor_extras(hfsvol *volume, const char *directory)
{
    for (;;) {
        hfsdir *items = hfs_opendir(volume, directory);
        check(items != NULL, "Open", directory);
        hfsdirent first;
        errno = 0;
        int result = hfs_readdir(items, &first);
        int read_error = errno;
        check(hfs_closedir(items) == 0, "Close", directory);
        if (result < 0) {
            check(read_error == ENOENT, "Read", directory);
            break;
        }
        int folder = (first.flags & HFS_ISDIR) != 0;
        char path[1024];
        join(path, sizeof path, directory, first.name, folder);
        if (folder) remove_donor_extras(volume, path);
        else check(hfs_delete(volume, path) == 0, "Remove optional donor file", path);
    }
    check(hfs_rmdir(volume, directory) == 0, "Remove optional donor folder", directory);
}

static void transfer(hfsvol *source, hfsvol *target, const char *from,
                     const char *to, const hfsdirent *metadata)
{
    if (metadata->flags & HFS_ISDIR) {
        check(hfs_mkdir(target, to) == 0, "Create folder", to);
        hfsdir *items = hfs_opendir(source, from);
        check(items != NULL, "Open source folder", from);
        for (;;) {
            hfsdirent item;
            errno = 0;
            if (hfs_readdir(items, &item) < 0) {
                check(errno == ENOENT, "Read source folder", from);
                break;
            }
            char a[1024], b[1024];
            int folder = (item.flags & HFS_ISDIR) != 0;
            join(a, sizeof a, from, item.name, folder);
            join(b, sizeof b, to, item.name, folder);
            transfer(source, target, a, b, &item);
        }
        check(hfs_closedir(items) == 0, "Close source folder", from);
        return;
    }

    hfsfile *input = hfs_open(source, from);
    check(input != NULL, "Open source file", from);
    hfsfile *output = hfs_create(target, to, metadata->u.file.type, metadata->u.file.creator);
    check(output != NULL, "Create target file", to);
    unsigned char buffer[64 * 1024];
    for (int fork = 0; fork < 2; ++fork) {
        check(hfs_setfork(input, fork) == 0 && hfs_setfork(output, fork) == 0, "Select file fork", from);
        unsigned long remaining = fork ? metadata->u.file.rsize : metadata->u.file.dsize;
        while (remaining) {
            unsigned long count = sizeof buffer < remaining ? sizeof buffer : remaining;
            check(hfs_read(input, buffer, count) == count, "Read file fork", from);
            check(hfs_write(output, buffer, count) == count, "Write file fork", to);
            remaining -= count;
        }
    }
    hfsdirent result;
    check(hfs_fstat(output, &result) == 0, "Read target metadata", to);
    result.fdflags = metadata->fdflags;
    check(hfs_fsetattr(output, &result) == 0, "Restore Finder flags", to);
    check(hfs_close(input) == 0 && hfs_close(output) == 0, "Close files", to);
}

static void add_installer(hfsvol *target, const char *volume, const char *folder)
{
    hfsvol *source = hfs_mount(volume, 0, HFS_MODE_RDONLY);
    check(source != NULL, "Mount installer read-only", volume);
    check(hfs_mkdir(target, folder) == 0, "Create language folder", folder);
    hfsdir *root = hfs_opendir(source, ":");
    check(root != NULL, "Open installer root", volume);
    for (;;) {
        hfsdirent item;
        errno = 0;
        if (hfs_readdir(root, &item) < 0) {
            check(errno == ENOENT, "Read installer root", volume);
            break;
        }
        if (item.fdflags & HFS_FNDR_ISINVISIBLE) continue;
        int is_folder = (item.flags & HFS_ISDIR) != 0;
        char file[1024], destination[1024];
        join(file, sizeof file, ":", item.name, is_folder);
        join(destination, sizeof destination, folder, item.name, is_folder);
        transfer(source, target, file, destination, &item);
    }
    check(hfs_closedir(root) == 0 && hfs_umount(source) == 0, "Close installer", volume);
}

static void add_external_media(hfsvol *target, const char *folder)
{
    char path[1024];
    join(path, sizeof path, folder, "Use Prepared Media", 0);
    static const char instructions[] =
        "This installer uses separate media.\r\r"
        "On the host, open Anthology Installer Media and locate the matching release and language.\r"
        "For a floppy set, start with Install 1 or the first install disk. When the installer asks "
        "for another disk, eject the current disk and insert the requested disk in the emulator.\r"
        "For a hard disk image, attach the prepared image to a compatible Mac emulator. "
        "Start from a compatible system and open the installer on that volume.\r";
    hfsfile *file = hfs_create(target, path, "TEXT", "ttxt");
    check(file != NULL, "Create media instructions", path);
    check(hfs_write(file, instructions, sizeof instructions - 1) == sizeof instructions - 1,
          "Write media instructions", path);
    check(hfs_close(file) == 0, "Close media instructions", path);
}

int main(int argc, char **argv)
{
    if (argc < 5 || (argc - 2) % 3 != 0) {
        fprintf(stderr, "Usage: %s WRITABLE_DONOR_COPY [VERSION LANGUAGE HFS_IMAGE|external|donor]...\n", argv[0]);
        return 2;
    }
    for (int i = 2; i < argc; i += 3) {
        for (int label = i; label < i + 2; ++label) {
            if (!*argv[label] || strlen(argv[label]) > 31 || strchr(argv[label], ':')) {
                fprintf(stderr, "Invalid HFS menu label: %s\n", argv[label]);
                return 2;
            }
        }
    }
    hfsvol *target = hfs_mount(argv[1], 1, HFS_MODE_RDWR);
    check(target != NULL, "Mount disposable donor copy", argv[1]);
    const char *startup = ":System Folder:Startup Items:";
    const char *menu = ":System Folder:Startup Items:Choose Mac OS Version:";
    hfsdirent existing;
    check(hfs_stat(target, menu, &existing) != 0 && errno == ENOENT, "Startup menu already exists:", menu);
    if (hfs_stat(target, startup, &existing) != 0) {
        check(errno == ENOENT && hfs_mkdir(target, startup) == 0, "Create Startup Items", startup);
    }
    check(hfs_mkdir(target, menu) == 0, "Create version menu", menu);
    if (hfs_stat(target, ":CD Extras:", &existing) == 0) {
        remove_donor_extras(target, ":CD Extras:");
    }
    for (int i = 2; i < argc; i += 3) {
        char version[1024], language[1024];
        join(version, sizeof version, menu, argv[i], 1);
        if (hfs_stat(target, version, &existing) != 0) {
            check(errno == ENOENT && hfs_mkdir(target, version) == 0, "Create version folder", version);
        }
        join(language, sizeof language, version, argv[i + 1], 1);
        const char *source = argv[i + 2];
        if (!strcmp(source, "external") || !strcmp(source, "donor")) {
            check(hfs_mkdir(target, language) == 0, "Create language folder", language);
            if (!strcmp(source, "external")) {
                add_external_media(target, language);
            } else {
                const char *installer = ":Install Mac OS 8.1";
                char to[1024];
                join(to, sizeof to, language, installer + 1, 0);
                check(hfs_stat(target, installer, &existing) == 0, "Find donor installer", installer);
                transfer(target, target, installer, to, &existing);
            }
        } else {
            add_installer(target, source, language);
        }
    }
    hfsdirent menu_entry;
    check(hfs_stat(target, menu, &menu_entry) == 0, "Read menu folder ID", menu);
    check(hfs_umount(target) == 0, "Save disposable donor copy", argv[1]);
    printf("%lu\n", menu_entry.cnid);
    return 0;
}
