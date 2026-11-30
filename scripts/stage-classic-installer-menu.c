/* Stage a Finder startup chooser on a disposable, writable copy of a classic HFS donor.
 * Build with hfsutils's libhfs. The input installer volumes are opened read-only. */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include "hfs.h"
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#endif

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

/* hfs_create and hfs_mkdir start icons at (0, 0). Lay out the finished
 * chooser after staging so moved updates and copied files share one grid. */
static void arrange_icons(hfsvol *volume, const char *folder)
{
    hfsdir *items = hfs_opendir(volume, folder);
    check(items != NULL, "Open folder for Finder layout", folder);
    unsigned int index = 0;
    for (;;) {
        hfsdirent item;
        errno = 0;
        if (hfs_readdir(items, &item) < 0) {
            check(errno == ENOENT, "Read folder for Finder layout", folder);
            break;
        }
        if (item.fdflags & HFS_FNDR_ISINVISIBLE) continue;
        int is_folder = (item.flags & HFS_ISDIR) != 0;
        char path[1024];
        join(path, sizeof path, folder, item.name, is_folder);
        unsigned int row = index / 3;
        check(row <= (32767 - 40) / 68, "Too many icons for Finder layout", folder);
        item.fdlocation.h = 80 + (index % 3) * 150;
        item.fdlocation.v = 40 + row * 68;
        check(hfs_setattr(volume, path, &item) == 0, "Set Finder icon position", path);
        ++index;
        if (is_folder) arrange_icons(volume, path);
    }
    check(hfs_closedir(items) == 0, "Close folder after Finder layout", folder);
}

static void remove_donor_folder(hfsvol *volume, const char *directory)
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
        if (folder) remove_donor_folder(volume, path);
        else check(hfs_delete(volume, path) == 0, "Remove donor file", path);
    }
    check(hfs_rmdir(volume, directory) == 0, "Remove donor folder", directory);
}

/* Limit replacement to known, top-level installer layouts. The donor System
 * Folder and its boot files are outside every removal path. */
static void remove_donor_installer(hfsvol *volume)
{
    hfsdirent item, launcher;
    const char *classic = ":\312System Software Installers\312:";
    if (hfs_stat(volume, classic, &item) == 0 && (item.flags & HFS_ISDIR)) {
        remove_donor_folder(volume, classic);
        return;
    }

    const char *payload = ":Software Installers:";
    const char *application = ":Mac OS Install";
    if (hfs_stat(volume, payload, &item) == 0 && (item.flags & HFS_ISDIR) &&
        hfs_stat(volume, application, &launcher) == 0 && !(launcher.flags & HFS_ISDIR) &&
        !memcmp(launcher.u.file.type, "APPL", 4) && !memcmp(launcher.u.file.creator, "chsk", 4)) {
        const char *selectors[] = {":Install Mac OS 8.5", ":Install Mac OS 9.1"};
        for (size_t i = 0; i < sizeof selectors / sizeof selectors[0]; ++i) {
            const char *selector = selectors[i];
            if (hfs_stat(volume, selector, &launcher) == 0 && !(launcher.flags & HFS_ISDIR) &&
                !memcmp(launcher.u.file.type, "data", 4) && !memcmp(launcher.u.file.creator, "chsk", 4)) {
                remove_donor_folder(volume, payload);
                check(hfs_delete(volume, selector) == 0, "Remove donor installer selector", selector);
                check(hfs_delete(volume, application) == 0, "Remove donor installer application", application);
                return;
            }
        }
    }
    fprintf(stderr, "BootInspector cannot identify this donor’s original installer safely. Choose a supported System 7.5.3, Mac OS 8.5, or Mac OS 9.1 optical donor.\n");
    exit(1);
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

enum update_policy { keep_all, omit_updates, separate_updates };

static int update_name(const char *name)
{
    for (const char *word = name; *word; ++word) {
        if (word != name && word[-1] != ' ' && word[-1] != '-') continue;
        if (strncasecmp(word, "update", 6)) continue;
        char next = word[6];
        if (next == '\0' || next == ' ' || next == '-' || next == '.') return 1;
        if ((next == 'r' || next == 'R' || next == 's' || next == 'S') &&
            (word[7] == '\0' || word[7] == ' ' || word[7] == '-')) return 1;
    }
    return 0;
}

static const char *root_destination(hfsvol *target, const char *folder, const char *updates,
                                    const char *name, enum update_policy policy)
{
    if (policy == keep_all || !update_name(name)) return folder;
    if (policy == omit_updates) return NULL;
    hfsdirent metadata;
    if (hfs_stat(target, updates, &metadata) != 0)
        check(errno == ENOENT && hfs_mkdir(target, updates) == 0, "Create Updates folder", updates);
    return updates;
}

static void add_installer(hfsvol *target, const char *volume, const char *folder,
                          const char *updates, enum update_policy policy)
{
    hfsvol *source = hfs_mount(volume, 0, HFS_MODE_RDONLY);
    check(source != NULL, "Mount installer read-only", volume);
    check(hfs_mkdir(target, folder) == 0, "Create language folder", folder);
    int primary_items = 0;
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
        const char *parent = root_destination(target, folder, updates, item.name, policy);
        if (!parent) continue;
        if (parent == folder) ++primary_items;
        int is_folder = (item.flags & HFS_ISDIR) != 0;
        char file[1024], destination[1024];
        join(file, sizeof file, ":", item.name, is_folder);
        join(destination, sizeof destination, parent, item.name, is_folder);
        transfer(source, target, file, destination, &item);
    }
    check(hfs_closedir(root) == 0 && hfs_umount(source) == 0, "Close installer", volume);
    if (policy != keep_all && primary_items == 0) {
        fprintf(stderr, "This volume contains only update media. Select a base system installer.\n");
        exit(1);
    }
}

#ifdef __APPLE__
static void mounted_name(char bytes[32], const char *name)
{
    CFStringRef utf8 = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
    check(utf8 != NULL, "Decode mounted filename", name);
    CFMutableStringRef normalized = CFStringCreateMutableCopy(NULL, 0, utf8);
    CFRelease(utf8);
    check(normalized != NULL, "Normalize mounted filename", name);
    CFStringNormalize(normalized, kCFStringNormalizationFormC);
    int valid = CFStringGetCString(normalized, bytes, 32, kCFStringEncodingMacRoman);
    CFRelease(normalized);
    check(valid, "Filename exceeds classic Mac Roman limits", name);
    for (char *p = bytes; *p; ++p) if (*p == ':') *p = '/';
}

static void copy_mounted_fork(hfsfile *out, const char *path, int resource)
{
    FILE *in = fopen(path, "rb");
    if (!in && resource && (errno == ENOENT || errno == ENOTDIR)) return;
    check(in != NULL, "Read mounted file fork", path);
    check(hfs_setfork(out, resource) == 0, "Select destination fork", path);
    unsigned char buffer[65536];
    size_t size;
    while ((size = fread(buffer, 1, sizeof buffer, in)) != 0)
        check(hfs_write(out, buffer, size) == size, "Write mounted file fork", path);
    check(!ferror(in), "Read mounted file fork", path);
    check(fclose(in) == 0, "Close mounted file fork", path);
}

static void import_mounted_folder(hfsvol *target, const char *source, const char *to,
                                  const char *updates, enum update_policy policy, int installer_root)
{
    check(hfs_mkdir(target, to) == 0, "Create mounted installer folder", to);
    int primary_items = 0;
    DIR *directory = opendir(source);
    check(directory != NULL, "Open mounted installer folder", source);
    for (;;) {
        errno = 0;
        struct dirent *file = readdir(directory);
        if (!file) {
            check(errno == 0, "Read mounted installer folder", source);
            break;
        }
        if (!strcmp(file->d_name, ".") || !strcmp(file->d_name, "..") ||
            !strcmp(file->d_name, ".DS_Store") || !strcmp(file->d_name, "Desktop DB") ||
            !strcmp(file->d_name, "Desktop DF")) continue;
        if (installer_root && (!strcmp(file->d_name, "CD Extras") ||
                               !strcmp(file->d_name, "Adobe Software") ||
                               !strcmp(file->d_name, "Utilities") ||
                               !strcmp(file->d_name, "Dienstprogramme"))) continue;
        char path[4096], destination[1024], name[32];
        int n = snprintf(path, sizeof path, "%s/%s", source, file->d_name);
        check(n > 0 && (size_t)n < sizeof path, "Mounted path too long", file->d_name);
        struct stat info;
        check(lstat(path, &info) == 0, "Read mounted item", path);
        if (!S_ISREG(info.st_mode) && !S_ISDIR(info.st_mode)) continue;
        const char *parent = root_destination(target, to, updates, file->d_name, policy);
        if (!parent) continue;
        if (parent == to) ++primary_items;
        mounted_name(name, file->d_name);
        join(destination, sizeof destination, parent, name, S_ISDIR(info.st_mode));
        if (S_ISDIR(info.st_mode)) {
            import_mounted_folder(target, path, destination, NULL, keep_all, 0);
            continue;
        }
        unsigned char metadata[32];
        ssize_t length = getxattr(path, "com.apple.FinderInfo", metadata, sizeof metadata, 0, XATTR_NOFOLLOW);
        check(length == 32 || (length < 0 && errno == ENOATTR), "Read Finder metadata", path);
        char type[5] = "????", creator[5] = "????";
        if (length == 32) {
            if (metadata[0]) memcpy(type, metadata, 4);
            if (metadata[4]) memcpy(creator, metadata + 4, 4);
        }
        hfsfile *out = hfs_create(target, destination, type, creator);
        check(out != NULL, "Create mounted installer file", destination);
        copy_mounted_fork(out, path, 0);
        char fork[4096];
        n = snprintf(fork, sizeof fork, "%s/..namedfork/rsrc", path);
        check(n > 0 && (size_t)n < sizeof fork, "Mounted resource path too long", path);
        copy_mounted_fork(out, fork, 1);
        if (length == 32) {
            hfsdirent item;
            check(hfs_fstat(out, &item) == 0, "Read target Finder metadata", destination);
            item.fdflags = metadata[8] << 8 | metadata[9];
            check(hfs_fsetattr(out, &item) == 0, "Set target Finder metadata", destination);
        }
        check(hfs_close(out) == 0, "Close mounted installer file", destination);
    }
    check(closedir(directory) == 0, "Close mounted installer folder", source);
    if (policy != keep_all && primary_items == 0) {
        fprintf(stderr, "This folder contains only update media. Select a base system installer.\n");
        exit(1);
    }
}
#endif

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
#ifdef __APPLE__
    if (argc == 4 && !strcmp(argv[1], "recover-system-folder")) {
        hfsvol *target = hfs_mount(argv[2], 0, HFS_MODE_RDWR);
        check(target != NULL, "Mount disposable HFS donor volume", argv[2]);
        remove_donor_folder(target, ":System Folder:");
        import_mounted_folder(target, argv[3], ":System Folder:", NULL, keep_all, 0);
        hfsdirent folder;
        check(hfs_stat(target, ":System Folder:", &folder) == 0, "Find imported System Folder", argv[2]);
        check(hfs_umount(target) == 0, "Save disposable HFS donor volume", argv[2]);
        printf("%lu\n", (unsigned long)folder.cnid);
        return 0;
    }
#endif
    enum update_policy policy = keep_all;
    int installer_root = argc == 7 && !strcmp(argv[6], "preserve-installer-layout");
    if (installer_root) --argc;
    if (argc == 6 && !strcmp(argv[5], "omit-updates")) {
        policy = omit_updates;
        --argc;
    } else if (argc == 6 && !strcmp(argv[5], "separate-updates")) {
        policy = separate_updates;
        --argc;
    }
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
    const char *updates = ":System Folder:Startup Items:Choose Mac OS Version:Updates:";
    hfsdirent existing;
    check(hfs_stat(target, menu, &existing) != 0 && errno == ENOENT, "Startup menu already exists:", menu);
    if (hfs_stat(target, startup, &existing) != 0) {
        check(errno == ENOENT && hfs_mkdir(target, startup) == 0, "Create Startup Items", startup);
    }
    check(hfs_mkdir(target, menu) == 0, "Create version menu", menu);
    if (hfs_stat(target, ":CD Extras:", &existing) == 0) {
        remove_donor_folder(target, ":CD Extras:");
    }
    if (policy != keep_all) remove_donor_installer(target);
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
#ifdef __APPLE__
            struct stat info;
            if (stat(source, &info) == 0 && S_ISDIR(info.st_mode)) {
                import_mounted_folder(target, source, language, updates, policy, installer_root);
                continue;
            }
#endif
            add_installer(target, source, language, updates, policy);
        }
    }
    arrange_icons(target, menu);
    hfsdirent menu_entry;
    check(hfs_stat(target, menu, &menu_entry) == 0, "Read menu folder ID", menu);
    check(hfs_umount(target) == 0, "Save disposable donor copy", argv[1]);
    printf("%lu\n", menu_entry.cnid);
    return 0;
}
