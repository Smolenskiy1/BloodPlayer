"""Embeds a multi-size .ico file into a Windows PE executable using Win32 UpdateResourceW."""
import ctypes
import struct
import sys
from ctypes import wintypes

RT_ICON = 3
RT_GROUP_ICON = 14
LANG_NEUTRAL = 0

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
k32.BeginUpdateResourceW.argtypes = [wintypes.LPCWSTR, wintypes.BOOL]
k32.BeginUpdateResourceW.restype = wintypes.HANDLE
k32.UpdateResourceW.argtypes = [
    wintypes.HANDLE,
    wintypes.LPCWSTR,
    wintypes.LPCWSTR,
    wintypes.WORD,
    wintypes.LPVOID,
    wintypes.DWORD,
]
k32.UpdateResourceW.restype = wintypes.BOOL
k32.EndUpdateResourceW.argtypes = [wintypes.HANDLE, wintypes.BOOL]
k32.EndUpdateResourceW.restype = wintypes.BOOL


def make_int_resource(n: int) -> wintypes.LPCWSTR:
    return ctypes.cast(n, wintypes.LPCWSTR)


def embed(exe_path: str, ico_path: str) -> None:
    data = open(ico_path, "rb").read()
    reserved, ico_type, count = struct.unpack_from("<HHH", data, 0)
    if reserved != 0 or ico_type != 1 or count == 0:
        raise ValueError("Invalid ICO file")

    handle = k32.BeginUpdateResourceW(exe_path, False)
    if not handle:
        raise OSError(f"BeginUpdateResourceW failed: {ctypes.get_last_error()}")

    # Build GRPICONDIR header + GRPICONDIRENTRY array (14 bytes per entry)
    grp = bytearray(struct.pack("<HHH", 0, 1, count))
    for i in range(count):
        off = 6 + i * 16
        w, h, color_count, res, planes, bpp, size, img_off = struct.unpack_from("<BBBBHHII", data, off)
        icon_id = i + 1
        img = data[img_off : img_off + size]
        if not k32.UpdateResourceW(handle, make_int_resource(RT_ICON), make_int_resource(icon_id), LANG_NEUTRAL, img, len(img)):
            k32.EndUpdateResourceW(handle, True)
            raise OSError(f"UpdateResourceW(RT_ICON,{icon_id}) failed: {ctypes.get_last_error()}")
        grp.extend(struct.pack("<BBBBHHIH", w, h, color_count, res, planes, bpp, size, icon_id))

    grp_bytes = bytes(grp)
    if not k32.UpdateResourceW(handle, make_int_resource(RT_GROUP_ICON), make_int_resource(1), LANG_NEUTRAL, grp_bytes, len(grp_bytes)):
        k32.EndUpdateResourceW(handle, True)
        raise OSError(f"UpdateResourceW(RT_GROUP_ICON) failed: {ctypes.get_last_error()}")

    if not k32.EndUpdateResourceW(handle, False):
        raise OSError(f"EndUpdateResourceW failed: {ctypes.get_last_error()}")
    print(f"Embedded {count} icon size(s) from {ico_path} into {exe_path}")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print("Usage: embed_icon.py <exe> <ico>")
        sys.exit(2)
    embed(sys.argv[1], sys.argv[2])
