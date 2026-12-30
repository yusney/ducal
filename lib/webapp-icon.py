#!/usr/bin/env python3
"""Finds a good icon for a web page.

webapp-icon.py URL DEST   saves the icon as DEST.png or DEST.svg and prints that
                          path; exits with 1 when the site has none big enough.
webapp-icon.py --image URL DEST   the same for the address of an image.
"""
import io
import json
import re
import struct
import sys
import urllib.parse
import urllib.request
from html.parser import HTMLParser

MIN_SIZE = 48  # smaller ones look blurry in the dock
MAX_BYTES = 5_000_000
TRIES = 6


def fetch(url):
    if urllib.parse.urlsplit(url).scheme not in ("http", "https"):
        raise ValueError("not a web address")
    request = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(request, timeout=6) as answer:
        return answer.read(MAX_BYTES), answer.geturl()


def size_of(sizes, default):
    numbers = [int(n) for n in re.findall(r"(\d+)x\d+", str(sizes or "").lower())]
    return max(numbers, default=default)


class Links(HTMLParser):
    def __init__(self):
        super().__init__()
        self.icons, self.manifest = [], None

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        rel, href = (attrs.get("rel") or "").lower().split(), attrs.get("href")
        if tag != "link" or not href:
            return
        if "manifest" in rel:
            self.manifest = href
        elif "apple-touch-icon" in rel:
            self.icons.append((size_of(attrs.get("sizes"), 180), href))
        elif "icon" in rel:
            # SVG favicons are often one color, invisible on a dark dock: PNGs first
            default = 100 if href.split("?")[0].endswith(".svg") else 32
            self.icons.append((size_of(attrs.get("sizes"), default), href))


def candidates(url):
    icons = []
    try:
        page, final = fetch(url)
        # A login page elsewhere has the icon of the login, not of the app
        if not urllib.parse.urlsplit(final).hostname.startswith(("accounts.", "login.", "auth.")):
            links = Links()
            links.feed(page.decode("utf-8", "replace"))
            icons = [(size, urllib.parse.urljoin(final, href)) for size, href in links.icons]
            if links.manifest:
                try:
                    text, base = fetch(urllib.parse.urljoin(final, links.manifest))
                    for icon in json.loads(text).get("icons", []):
                        if "monochrome" not in icon.get("purpose", ""):
                            icons.append((size_of(icon.get("sizes"), 32), urllib.parse.urljoin(base, icon["src"])))
                except Exception:
                    pass
    except Exception:
        pass
    icons.append((16, urllib.parse.urljoin(url, "/favicon.ico")))
    return [href for _, href in sorted(icons, key=lambda i: -i[0])[:TRIES]]


def convert(data):
    """The image as (extension, bytes), or None when it is too small or not one."""
    if data.startswith(b"\x89PNG\r\n\x1a\n") and len(data) > 24:
        return ("png", data) if struct.unpack(">I", data[16:20])[0] >= MIN_SIZE else None
    start = data[:2000].lower()
    if b"<svg" in start and b"<html" not in start:
        return "svg", data
    try:  # ICO, WebP, JPEG: only with Pillow, which most desktops have
        from PIL import Image

        image = Image.open(io.BytesIO(data))
        if max(image.size) < MIN_SIZE:
            return None
        out = io.BytesIO()
        image.convert("RGBA").save(out, "PNG")
        return "png", out.getvalue()
    except Exception:
        return None


def main(args):
    direct = args[0] == "--image"
    url, dest = args[1:] if direct else args
    for href in [url] if direct else candidates(url):
        try:
            found = convert(fetch(href)[0])
        except Exception:
            continue
        if found:
            path = "%s.%s" % (dest, found[0])
            with open(path, "wb") as f:
                f.write(found[1])
            print(path)
            return 0
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
