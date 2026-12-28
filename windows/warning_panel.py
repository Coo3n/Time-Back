"""Small click-through Win32 overlay. Pillow is loaded only while painting."""
import ctypes as c
from ctypes import wintypes as w
import os
import struct
from pathlib import Path

WIDTH, HEIGHT, GAP, MARGIN = 268, 58, 10, 18


def stack_layout(groups, work_height):
    inset = max(0, min(MARGIN, (work_height - HEIGHT) // 2))
    capacity = (work_height - 2 * inset + GAP) // (HEIGHT + GAP)
    visible = groups[:max(0, min(6, capacity))]
    return visible, len(groups) - len(visible), inset


def render(groups, more=0):
    from PIL import Image, ImageDraw, ImageFont
    fonts = Path(os.environ['WINDIR']) / 'Fonts'
    bold = ImageFont.truetype(str(fonts / 'seguisb.ttf'), 14)
    regular = ImageFont.truetype(str(fonts / 'segoeui.ttf'), 14)
    image = Image.new('RGBA', (WIDTH, len(groups) * (HEIGHT + GAP) - GAP))
    draw = ImageDraw.Draw(image)
    for i, (name, left) in enumerate(groups):
        top = i * (HEIGHT + GAP)
        draw.rounded_rectangle((0, top, WIDTH-1, top+HEIGHT-1), 15, '#181e33', '#35394b')
        accent = '#ffc17a' if left <= 10 else '#8cb8ff'
        draw.ellipse((15, top+19, 35, top+39), outline=accent, width=2)
        draw.line((25, top+23, 25, top+29, 30, top+32), fill=accent, width=2)
        name = ' '.join(name.split())[:64]
        available = 208
        if more and i == len(groups) - 1:
            overflow = f'ещё {more}'
            available -= draw.textlength(overflow, font=bold) + 8
            draw.text((255, top+18), overflow, '#8cb8ff', bold, anchor='rm')
        if draw.textlength(name, font=bold) > available:
            while name and draw.textlength(name + '…', font=bold) > available:
                name = name[:-1]
            name += '…'
        draw.text((47, top+18), name, '#ffffff', bold, anchor='lm')
        text = f'До блокировки {left//60:02d}:{left%60:02d}'
        draw.text((47, top+39), text, accent if left <= 10 else '#dadee8', regular, anchor='lm')
    return image


class WarningPanel:
    def __init__(self):
        self.user = u = c.WinDLL('user32', use_last_error=True)
        self.gdi = g = c.WinDLL('gdi32', use_last_error=True)
        u.CreateWindowExW.argtypes = [w.DWORD, w.LPCWSTR, w.LPCWSTR, w.DWORD, *([c.c_int] * 4),
                                      w.HWND, w.HMENU, w.HINSTANCE, c.c_void_p]
        u.CreateWindowExW.restype = w.HWND
        u.GetForegroundWindow.restype = w.HWND
        u.MonitorFromWindow.argtypes = [w.HWND, w.DWORD]
        u.MonitorFromWindow.restype = w.HANDLE
        u.GetMonitorInfoW.argtypes = [w.HANDLE, c.c_void_p]
        u.UpdateLayeredWindow.argtypes = [w.HWND, w.HDC, c.POINTER(w.POINT), c.POINTER(w.SIZE),
                                          w.HDC, c.POINTER(w.POINT), w.DWORD, c.c_void_p, w.DWORD]
        u.ShowWindow.argtypes = [w.HWND, c.c_int]
        u.DestroyWindow.argtypes = [w.HWND]
        g.CreateCompatibleDC.argtypes = [w.HDC]
        g.CreateCompatibleDC.restype = w.HDC
        g.CreateDIBSection.argtypes = [w.HDC, c.c_void_p, w.UINT, c.POINTER(c.c_void_p), w.HANDLE, w.DWORD]
        g.CreateDIBSection.restype = w.HBITMAP
        g.SelectObject.argtypes = [w.HDC, w.HGDIOBJ]
        g.SelectObject.restype = w.HGDIOBJ
        g.DeleteObject.argtypes = [w.HGDIOBJ]
        g.DeleteDC.argtypes = [w.HDC]
        # WS_EX_NOACTIVATE | LAYERED | TRANSPARENT | TOOLWINDOW | TOPMOST
        style = 0x08000000 | 0x80000 | 0x20 | 0x80 | 8
        self.hwnd = u.CreateWindowExW(style, 'STATIC', 'Time Back', 0x80000000,
                                      0, 0, 0, 0, None, None, None, None)
        if not self.hwnd:
            raise c.WinError(c.get_last_error())

    def draw(self, groups):
        class MonitorInfo(c.Structure):
            _fields_ = [('size', w.DWORD), ('monitor', w.RECT), ('work', w.RECT), ('flags', w.DWORD)]
        u, g = self.user, self.gdi
        info = MonitorInfo(size=c.sizeof(MonitorInfo))
        if not u.GetMonitorInfoW(u.MonitorFromWindow(u.GetForegroundWindow(), 1), c.byref(info)):
            raise c.WinError(c.get_last_error())
        visible, more, inset = stack_layout(groups, info.work.bottom - info.work.top)
        if not visible:
            return False
        image = render(visible, more)
        point = w.POINT(info.work.right - image.width - MARGIN, info.work.top + inset)
        # Opaque rounded rectangles on transparent black give premultiplied BGRA.
        header = struct.pack('<IiiHH24x', 40, image.width, -image.height, 1, 32)
        pixels = c.c_void_p()
        dc = g.CreateCompatibleDC(None)
        bitmap = g.CreateDIBSection(dc, header, 0, c.byref(pixels), None, 0)
        old = g.SelectObject(dc, bitmap)
        try:
            if not old or not pixels:
                raise c.WinError(c.get_last_error())
            c.memmove(pixels, image.tobytes('raw', 'BGRA'), image.width * image.height * 4)
            blend = (c.c_ubyte * 4)(0, 0, 255, 1)
            if not u.UpdateLayeredWindow(self.hwnd, None, point, w.SIZE(*image.size),
                                         dc, w.POINT(), 0, blend, 2):
                raise c.WinError(c.get_last_error())
        finally:
            g.SelectObject(dc, old)
            g.DeleteObject(bitmap)
            g.DeleteDC(dc)
        return True

    def update(self, groups):
        msg = w.MSG()
        while self.user.PeekMessageW(c.byref(msg), None, 0, 0, 1):
            self.user.DispatchMessageW(c.byref(msg))
        self.user.ShowWindow(self.hwnd, 8 if self.draw(groups) else 0)  # SW_SHOWNA / SW_HIDE

    def close(self):
        self.user.DestroyWindow(self.hwnd)
