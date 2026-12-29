/* Only in the disposable KVM smoke image. Leave dirty shared pages for
   the worker to flush, as a linker can do when it exits successfully. */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

int main(int argc, char **argv) {
    const char *scratch = "/tmp/masc-first-boot";
    const size_t size = 1024 * 1024;
    if (argc != 2) return 2;
    int writing = strcmp(argv[1], "write") == 0;
    if (!writing && strcmp(argv[1], "verify") != 0) return 2;

    if (writing) {
        int marker = open(scratch, O_CREAT | O_EXCL | O_WRONLY, 0600);
        if (marker < 0 || close(marker) != 0) return 3;
    } else if (access(scratch, F_OK) == 0 || errno != ENOENT) {
        return 4;
    }

    int fd = open("files/result.map", writing ? O_CREAT | O_EXCL | O_RDWR : O_RDONLY, 0600);
    if (fd < 0 || (writing && ftruncate(fd, (off_t)size) != 0)) return 5;
    struct stat info;
    if (fstat(fd, &info) != 0 || info.st_size != (off_t)size) return 6;
    unsigned char *data = mmap(NULL, size, writing ? PROT_WRITE : PROT_READ, MAP_SHARED, fd, 0);
    if (data == MAP_FAILED || close(fd) != 0) return 7;
    for (size_t i = 0; i < size; i++) {
        unsigned char byte = (unsigned char)(i % 251 + 1);
        if (writing) data[i] = byte;
        else if (data[i] != byte) return 8;
    }
    /* No msync or fsync. Report bytes only after writing or checking them. */
    printf("%zu", size);
    return 0;
}
