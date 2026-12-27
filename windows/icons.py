"""Optional Pillow-backed thumbnails. Downloads go directly to selected domains."""
from pathlib import Path
import hashlib
import io
import os
import urllib.request
from windows.platform_win import DATA


def png_for(value, is_app):
    try:
        from PIL import Image
        directory = DATA / 'icons'
        path = directory / (hashlib.sha256(value.encode()).hexdigest() + '.png')
        if path.exists():
            return path.read_bytes()
        if is_app:
            image = executable_icon(value)
        else:
            if value == '*':
                return None
            request = urllib.request.Request('https://' + value + '/favicon.ico', headers={'User-Agent': 'TimeBack/0.8'})
            with urllib.request.urlopen(request, timeout=5) as response:
                data = response.read(512 * 1024 + 1)
            if len(data) > 512 * 1024:
                return None
            image = Image.open(io.BytesIO(data)).convert('RGBA')
        if image is None:
            return None
        image.thumbnail((28, 28))
        output = io.BytesIO(); image.save(output, format='PNG')
        directory.mkdir(parents=True, exist_ok=True)
        path.write_bytes(output.getvalue())
        return output.getvalue()
    except (ImportError, OSError, ValueError):
        return None


def executable_icon(path):
    import ctypes as c
    from ctypes import wintypes as w
    from PIL import Image
    class Info(c.Structure):
        _fields_ = [('icon', w.HICON), ('index', c.c_int), ('attributes', w.DWORD),
                    ('display', w.WCHAR * 260), ('type', w.WCHAR * 80)]
    class Header(c.Structure):
        _fields_ = [('size', w.DWORD), ('width', w.LONG), ('height', w.LONG),
                    ('planes', w.WORD), ('bits', w.WORD), ('compression', w.DWORD),
                    ('imageSize', w.DWORD), ('x', w.LONG), ('y', w.LONG),
                    ('used', w.DWORD), ('important', w.DWORD)]
    shell, user, gdi = c.windll.shell32, c.windll.user32, c.windll.gdi32
    shell.SHGetFileInfoW.argtypes = [w.LPCWSTR, w.DWORD, c.POINTER(Info), w.UINT, w.UINT]
    shell.SHGetFileInfoW.restype = c.c_size_t
    gdi.CreateCompatibleDC.argtypes = [w.HDC]; gdi.CreateCompatibleDC.restype = w.HDC
    gdi.CreateDIBSection.argtypes = [w.HDC, c.POINTER(Header), w.UINT, c.POINTER(c.c_void_p), w.HANDLE, w.DWORD]
    gdi.CreateDIBSection.restype = w.HBITMAP
    gdi.SelectObject.argtypes = [w.HDC, w.HGDIOBJ]; gdi.SelectObject.restype = w.HGDIOBJ
    gdi.DeleteObject.argtypes = [w.HGDIOBJ]; gdi.DeleteDC.argtypes = [w.HDC]
    user.DrawIconEx.argtypes = [w.HDC, c.c_int, c.c_int, w.HICON, c.c_int, c.c_int, w.UINT, w.HBRUSH, w.UINT]
    user.DestroyIcon.argtypes = [w.HICON]
    info = Info()
    if not shell.SHGetFileInfoW(path, 0, c.byref(info), c.sizeof(info), 0x100):
        return None
    dc = gdi.CreateCompatibleDC(None)
    header = Header(size=c.sizeof(Header), width=32, height=-32, planes=1, bits=32)
    pixels = c.c_void_p()
    bitmap = gdi.CreateDIBSection(dc, c.byref(header), 0, c.byref(pixels), None, 0)
    if not bitmap:
        user.DestroyIcon(info.icon); gdi.DeleteDC(dc)
        return None
    previous = gdi.SelectObject(dc, bitmap)
    try:
        c.memset(pixels, 255, 32 * 32 * 4)
        user.DrawIconEx(dc, 0, 0, info.icon, 32, 32, 0, None, 3)
        return Image.frombytes('RGBA', (32, 32), c.string_at(pixels, 32 * 32 * 4), 'raw', 'BGRA')
    finally:
        gdi.SelectObject(dc, previous); gdi.DeleteObject(bitmap); gdi.DeleteDC(dc); user.DestroyIcon(info.icon)
