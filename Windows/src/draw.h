#pragma once

#include "browser.h"

namespace angl::draw {

inline RECT box(int x, int y, int width, int height) {
    return {x, y, x + width, y + height};
}

inline void fill(HDC dc, const RECT& rect, COLORREF color) {
    SetDCBrushColor(dc, color);
    FillRect(dc, &rect, static_cast<HBRUSH>(GetStockObject(DC_BRUSH)));
}

inline void rounded(HDC dc, const RECT& rect, int radius, COLORREF color, COLORREF stroke) {
    auto oldPen = SelectObject(dc, GetStockObject(DC_PEN));
    auto oldBrush = SelectObject(dc, GetStockObject(DC_BRUSH));
    SetDCBrushColor(dc, color);
    SetDCPenColor(dc, stroke);
    RoundRect(dc, rect.left, rect.top, rect.right, rect.bottom, 2 * radius, 2 * radius);
    SelectObject(dc, oldPen);
    SelectObject(dc, oldBrush);
}

inline void text(HDC dc, RECT rect, View value, HFONT font, COLORREF color, UINT alignment = DT_LEFT) {
    if (rect.right <= rect.left || value.empty()) return;
    auto original = SelectObject(dc, font);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, color);
    DrawTextW(dc, value.data(), static_cast<int>(value.size()), &rect,
              DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX | alignment);
    SelectObject(dc, original);
}

inline void glyph(HDC dc, RECT rect, const wchar_t* code, const Theme& theme, COLORREF color) {
    text(dc, rect, code, theme.glyph, color, DT_CENTER);
}

inline void icon(HDC dc, RECT rect, HBITMAP image) {
    auto bitmapDC = CreateCompatibleDC(dc);
    auto old = SelectObject(bitmapDC, image);
    AlphaBlend(dc, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top,
               bitmapDC, 0, 0, 32, 32, {AC_SRC_OVER, 0, 255, AC_SRC_ALPHA});
    SelectObject(bitmapDC, old);
    DeleteDC(bitmapDC);
}

} // namespace angl::draw
