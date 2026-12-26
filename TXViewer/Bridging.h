#ifndef TXViewer_Bridging_h
#define TXViewer_Bridging_h

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// gunzip `src` into a freshly malloc'ed buffer. Returns 0 on success.
int tx_gunzip(const uint8_t *src, size_t srcLen, uint8_t **out, size_t *outLen);

#ifdef __cplusplus
}
#endif

#endif