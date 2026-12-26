#include <stdlib.h>
#include <string.h>
#include <zlib.h>

int tx_gunzip(const uint8_t *src, size_t srcLen, uint8_t **out, size_t *outLen) {
    if (src == NULL || srcLen == 0 || out == NULL || outLen == NULL) return -1;
    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    if (inflateInit2(&strm, 16 + MAX_WBITS) != Z_OK) return -1;
    strm.next_in = (Bytef *)src;
    strm.avail_in = (uInt)srcLen;
    size_t cap = 131072;
    uint8_t *buf = (uint8_t *)malloc(cap);
    if (buf == NULL) {
        inflateEnd(&strm);
        return -2;
    }
    int ret = Z_OK;
    for (;;) {
        if (strm.total_out >= cap) {
            size_t newCap = cap * 2;
            uint8_t *nb = (uint8_t *)realloc(buf, newCap);
            if (nb == NULL) {
                free(buf);
                inflateEnd(&strm);
                return -2;
            }
            buf = nb;
            cap = newCap;
        }
        strm.next_out = buf + strm.total_out;
        strm.avail_out = (uInt)(cap - strm.total_out);
        ret = inflate(&strm, Z_NO_FLUSH);
        if (ret == Z_STREAM_END) break;
        if (ret != Z_OK) {
            free(buf);
            inflateEnd(&strm);
            return -3;
        }
        if (strm.avail_in == 0) {
            free(buf);
            inflateEnd(&strm);
            return -4;
        }
    }
    *out = buf;
    *outLen = strm.total_out;
    inflateEnd(&strm);
    return 0;
}