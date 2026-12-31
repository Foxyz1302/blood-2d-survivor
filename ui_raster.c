#include <stdint.h>
#include <string.h>

static int ui_clip(int32_t *x0, int32_t *y0, int32_t *x1, int32_t *y1, uint32_t w, uint32_t h) {
    if (*x0 < 0) *x0 = 0;
    if (*y0 < 0) *y0 = 0;
    if (*x1 > (int32_t)w) *x1 = (int32_t)w;
    if (*y1 > (int32_t)h) *y1 = (int32_t)h;
    return *x1 > *x0 && *y1 > *y0;
}

void ui_clear_rect(uint8_t *buf, uint32_t w, uint32_t h,
                   int32_t x0, int32_t y0, int32_t x1, int32_t y1) {
    if (!buf || !ui_clip(&x0, &y0, &x1, &y1, w, h)) return;
    size_t row_bytes = (size_t)(x1 - x0) * 4u;
    for (int32_t y = y0; y < y1; y++) {
        memset(buf + ((size_t)y * (size_t)w + (size_t)x0) * 4u, 0, row_bytes);
    }
}

void ui_fill_rect(uint8_t *buf, uint32_t w, uint32_t h,
                  int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                  uint32_t cr, uint32_t cg, uint32_t cb, uint32_t ca) {
    if (!buf || ca == 0u || !ui_clip(&x0, &y0, &x1, &y1, w, h)) return;
    cr &= 255u; cg &= 255u; cb &= 255u; ca &= 255u;
    if (ca == 255u) {
        uint32_t packed = cr | (cg << 8) | (cb << 16) | (255u << 24);
        for (int32_t y = y0; y < y1; y++) {
            uint32_t *row = (uint32_t *)(void *)(buf + ((size_t)y * (size_t)w + (size_t)x0) * 4u);
            for (int32_t x = x0; x < x1; x++) row[x - x0] = packed;
        }
        return;
    }
    uint32_t ia = 255u - ca;
    uint32_t sr = (cr * ca + 127u) / 255u;
    uint32_t sg = (cg * ca + 127u) / 255u;
    uint32_t sb = (cb * ca + 127u) / 255u;
    for (int32_t y = y0; y < y1; y++) {
        uint8_t *p = buf + ((size_t)y * (size_t)w + (size_t)x0) * 4u;
        for (int32_t x = x0; x < x1; x++) {
            uint32_t dr = p[0], dg = p[1], db = p[2], da = p[3];
            p[0] = (uint8_t)(sr + (dr * ia + 127u) / 255u);
            p[1] = (uint8_t)(sg + (dg * ia + 127u) / 255u);
            p[2] = (uint8_t)(sb + (db * ia + 127u) / 255u);
            p[3] = (uint8_t)(ca + (da * ia + 127u) / 255u);
            p += 4;
        }
    }
}

static void ui_blit_block(uint8_t *buf, uint32_t w, uint32_t h, int32_t x, int32_t y, int32_t bw, int32_t bh,
                          uint32_t cr, uint32_t cg, uint32_t cb, uint32_t ca, uint32_t packed) {
    int32_t x0 = x < 0 ? 0 : x;
    int32_t y0 = y < 0 ? 0 : y;
    int32_t x1 = x + bw; if (x1 > (int32_t)w) x1 = (int32_t)w;
    int32_t y1 = y + bh; if (y1 > (int32_t)h) y1 = (int32_t)h;
    if (x1 <= x0 || y1 <= y0) return;
    if (ca == 255u) {
        for (int32_t yy = y0; yy < y1; yy++) {
            uint32_t *row = (uint32_t *)(void *)(buf + ((size_t)yy * (size_t)w + (size_t)x0) * 4u);
            for (int32_t xx = x0; xx < x1; xx++) row[xx - x0] = packed;
        }
        return;
    }
    uint32_t ia = 255u - ca;
    uint32_t sr = (cr * ca + 127u) / 255u;
    uint32_t sg = (cg * ca + 127u) / 255u;
    uint32_t sb = (cb * ca + 127u) / 255u;
    for (int32_t yy = y0; yy < y1; yy++) {
        uint8_t *p = buf + ((size_t)yy * (size_t)w + (size_t)x0) * 4u;
        for (int32_t xx = x0; xx < x1; xx++) {
            uint32_t dr = p[0], dg = p[1], db = p[2], da = p[3];
            p[0] = (uint8_t)(sr + (dr * ia + 127u) / 255u);
            p[1] = (uint8_t)(sg + (dg * ia + 127u) / 255u);
            p[2] = (uint8_t)(sb + (db * ia + 127u) / 255u);
            p[3] = (uint8_t)(ca + (da * ia + 127u) / 255u);
            p += 4;
        }
    }
}

void ui_draw_text(uint8_t *buf, uint32_t w, uint32_t h, int32_t x, int32_t y,
                  const uint8_t *text, uint32_t text_len, uint32_t scale,
                  uint32_t cr, uint32_t cg, uint32_t cb, uint32_t ca,
                  const uint8_t *font) {
    if (!buf || !text || !font || scale == 0u) return;
    cr &= 255u; cg &= 255u; cb &= 255u; ca &= 255u;
    if (ca == 0u) return;
    uint32_t packed = cr | (cg << 8) | (cb << 16) | (255u << 24);
    int32_t sc = (int32_t)scale;
    int32_t adv = 8 * sc;
    int32_t pen = x;
    int32_t clip_y0 = y < 0 ? 0 : y;
    int32_t clip_y1 = y + 8 * sc; if (clip_y1 > (int32_t)h) clip_y1 = (int32_t)h;
    if (clip_y0 >= clip_y1) return;
    if (pen + adv * (int32_t)text_len <= 0 || pen >= (int32_t)w) return;
    for (uint32_t i = 0; i < text_len; i++) {
        uint32_t code = text[i];
        if (pen >= (int32_t)w) break;
        if (pen + adv > 0 && code >= 32u && code <= 126u) {
            const uint8_t *g = font + (size_t)(code - 32u) * 8u;
            for (uint32_t row = 0; row < 8u; row++) {
                uint32_t bits = g[row];
                if (!bits) continue;
                int32_t py = y + (int32_t)row * sc;
                if (py + sc <= 0 || py >= (int32_t)h) continue;
                uint32_t col = 0u;
                while (col < 8u) {
                    if (bits & (0x80u >> col)) {
                        uint32_t run = 1u;
                        while (col + run < 8u && (bits & (0x80u >> (col + run)))) run += 1u;
                        int32_t bx = pen + (int32_t)col * sc;
                        ui_blit_block(buf, w, h, bx, py, (int32_t)run * sc, sc, cr, cg, cb, ca, packed);
                        col += run;
                    } else {
                        col += 1u;
                    }
                }
            }
        }
        pen += adv;
    }
}
