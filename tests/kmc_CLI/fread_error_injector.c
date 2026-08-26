#define _GNU_SOURCE

#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef size_t (*fread_fn)(void *, size_t, size_t, FILE *);

static fread_fn real_fread;
static unsigned target_calls;

static int is_target_stream(FILE *stream)
{
    const char *marker = getenv("KMC_FREAD_ERROR_MARKER");
    if (!marker || !*marker)
        return 0;

    char fd_link[64];
    char path[PATH_MAX];
    int fd = fileno(stream);
    if (fd < 0)
        return 0;

    snprintf(fd_link, sizeof(fd_link), "/proc/self/fd/%d", fd);
    ssize_t path_len = readlink(fd_link, path, sizeof(path) - 1);
    if (path_len < 0)
        return 0;
    path[path_len] = '\0';
    return strstr(path, marker) != NULL;
}

size_t fread(void *ptr, size_t size, size_t nmemb, FILE *stream)
{
    if (!real_fread)
        real_fread = (fread_fn)dlsym(RTLD_NEXT, "fread");

    if (!is_target_stream(stream))
        return real_fread(ptr, size, nmemb, stream);

    unsigned call = __sync_add_and_fetch(&target_calls, 1);
    if (call == 1)
    {
        const size_t max_bytes = 32;
        size_t capped_nmemb = nmemb;
        if (size && nmemb > max_bytes / size)
            capped_nmemb = max_bytes / size;
        if (!capped_nmemb)
            capped_nmemb = 1;
        return real_fread(ptr, size, capped_nmemb, stream);
    }

    if (call == 2)
    {
        int stream_fd = fileno(stream);
        int saved_fd = dup(stream_fd);
        if (saved_fd < 0 || close(stream_fd) != 0)
            _exit(70);

        size_t result = real_fread(ptr, size, nmemb, stream);
        if (dup2(saved_fd, stream_fd) < 0 || close(saved_fd) != 0)
            _exit(71);

        // Preserve the FILE error indicator set by fread, but report the
        // injected failure as the transient I/O error being tested.
        errno = EIO;
        return result;
    }

    return real_fread(ptr, size, nmemb, stream);
}
