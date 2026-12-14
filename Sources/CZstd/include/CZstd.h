#pragma once
#include <sys/types.h>

// The caller owns the descriptor. Reads return zero only at a complete frame
// boundary, or -1 for an I/O error, corrupt frame or unsupported window.
typedef struct CZstdReader CZstdReader;
CZstdReader *CZstdOpen(int fd);
ssize_t CZstdRead(CZstdReader *reader, void *buffer, size_t capacity);
void CZstdClose(CZstdReader *reader);
