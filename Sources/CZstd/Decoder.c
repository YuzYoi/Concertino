#include "CZstd.h"
#include <errno.h>
#include <stdlib.h>
#include <unistd.h>

// BSD-licensed decoder from https://github.com/meta/zstd/releases/tag/v1.6.0.
// zstd-1.6.0.tar.gz SHA256 2ba599ae2a257976278e7e71e998433a387bfd18aa7b78678229fd5d84f5e9b8
// Run build/single_file_libs/create_single_file_decoder.sh in its directory.
// zstddeclib.inc is the resulting zstddeclib.c with trailing whitespace removed.
#include "zstddeclib.inc"

struct CZstdReader {
    ZSTD_DStream *stream;
    ZSTD_inBuffer input;
    int fd;
    int frameComplete;
    unsigned char bytes[64 * 1024];
};

void CZstdClose(CZstdReader *reader) {
    ZSTD_freeDStream(reader->stream);
    free(reader);
}

CZstdReader *CZstdOpen(int fd) {
    CZstdReader *reader = calloc(1, sizeof(*reader));
    if (!reader) return NULL;
    reader->stream = ZSTD_createDStream();
    if (!reader->stream || ZSTD_isError(ZSTD_initDStream(reader->stream)) ||
        ZSTD_isError(ZSTD_DCtx_setParameter(reader->stream, ZSTD_d_windowLogMax, 26))) {
        CZstdClose(reader);
        return NULL;
    }
    reader->fd = fd;
    reader->input.src = reader->bytes;
    return reader;
}

ssize_t CZstdRead(CZstdReader *reader, void *buffer, size_t capacity) {
    if (capacity == 0) return -1;
    ZSTD_outBuffer output = {buffer, capacity, 0};
    ZSTD_inBuffer *input = &reader->input;
    while (!output.pos) {
        if (input->pos == input->size) {
            ssize_t count;
            do {
                count = read(reader->fd, reader->bytes, sizeof(reader->bytes));
            } while (count < 0 && errno == EINTR);
            if (count < 0) return -1;
            if (count == 0 && reader->frameComplete) return 0;
            input->size = (size_t)count;
            input->pos = 0;
        }
        // At EOF the decoder may still have buffered output. A request for
        // more input after draining it means that the last frame was cut off.
        size_t before = input->pos;
        size_t hint = ZSTD_decompressStream(reader->stream, &output, input);
        if (ZSTD_isError(hint)) return -1;
        reader->frameComplete = hint == 0;
        if (!output.pos && before == input->pos) return reader->frameComplete && !input->size ? 0 : -1;
    }
    return (ssize_t)output.pos;
}
