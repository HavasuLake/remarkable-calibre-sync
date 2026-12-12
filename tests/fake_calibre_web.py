#!/usr/bin/env python3
"""A tiny stand-in for Calibre-Web's OPDS feed, for the tests.

Feeds follow Calibre-Web's cps/templates/feed.xml (multi-line <link> tags, "(Public)"
shelf names, ?offset= paging). The shelf content is read from a JSON file on every
request, so a test can change the shelf between two syncs.

  fake_calibre_web.py <port> <shelf.json>

shelf.json: {"user": "u", "password": "p", "per_page": 2,
             "shelves": [{"id": 3, "name": "reMarkable", "public": true, "books": [...]}]}
book: {"id": 1, "uuid": "...", "title": "...", "authors": ["..."], "formats": ["epub"]}
"""
import base64
import json
import sys
from html import escape
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse

PORT = int(sys.argv[1])
DATA = sys.argv[2]


def load():
    with open(DATA) as f:
        return json.load(f)


def feed(entries, path, offset, total, per_page):
    nxt = ""
    if offset + per_page < total:
        nxt = (f'  <link rel="next"\n        title="Next"\n        href="{path}?offset={offset + per_page}"\n'
               f'        type="application/atom+xml;profile=opds-catalog;type=feed;kind=navigation"/>\n')
    return (f'<?xml version="1.0" encoding="UTF-8"?>\n<feed xmlns="http://www.w3.org/2005/Atom">\n'
            f'  <id>urn:uuid:2853dacf-ed79-42f5-8e8a-a7bb3d1ae6a2</id>\n'
            f'  <link rel="self"\n        href="{path}"\n        type="application/atom+xml"/>\n{nxt}'
            f'  <title>Calibre-web</title>\n  <author>\n    <name>Calibre-web</name>\n  </author>\n'
            + "".join(entries) + "</feed>\n")


def book_entry(b):
    authors = "".join(f"      <author>\n        <name>{escape(a)}</name>\n      </author>\n" for a in b.get("authors", []))
    links = "".join(
        f'    <link rel="http://opds-spec.org/acquisition" href="/opds/download/{b["id"]}/{f}/"\n'
        f'          length="100" title="{f.upper()}" mtime="2026-01-01" type="application/{"epub+zip" if f == "epub" else f}"/>\n'
        for f in b["formats"])
    return (f'  <entry>\n    <title>{escape(b["title"])}</title>\n    <id>urn:uuid:{b["uuid"]}</id>\n'
            f'    <updated>2026-01-01T00:00:00+00:00</updated>\n{authors}'
            f'    <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>About &lt;this&gt; book</p></div></content>\n'
            f'    <link type="image/jpeg" href="/opds/cover/{b["id"]}" rel="http://opds-spec.org/image"/>\n{links}  </entry>\n')


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, body, ctype="application/atom+xml"):
        body = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        d = load()
        want = "Basic " + base64.b64encode(f'{d["user"]}:{d["password"]}'.encode()).decode()
        if self.headers.get("Authorization") != want:
            return self.send(401, "Unauthorized Access", "text/plain")
        u = urlparse(self.path)
        off = int(parse_qs(u.query).get("offset", ["0"])[0])
        per = d.get("per_page", 2)
        if u.path == "/opds/shelfindex":
            items = [f'  <entry>\n    <title>{escape(s["name"])}{" (Public)" if s.get("public") else ""}</title>\n'
                     f'    <id>/opds/shelf/{s["id"]}</id>\n'
                     f'    <link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="/opds/shelf/{s["id"]}"/>\n  </entry>\n'
                     for s in d["shelves"]]
            return self.send(200, feed(items[off:off + per], u.path, off, len(items), per))
        if u.path.startswith("/opds/shelf/"):
            sid = int(u.path.rsplit("/", 1)[1])
            books = next((s["books"] for s in d["shelves"] if s["id"] == sid), [])
            items = [book_entry(b) for b in books]
            return self.send(200, feed(items[off:off + per], u.path, off, len(items), per))
        if u.path.startswith("/opds/download/"):
            _, _, _, bid, fmt, _ = u.path.split("/")
            if fmt == "epub":
                return self.send(200, b"PK\x03\x04fake epub " + bid.encode(), "application/epub+zip")
            return self.send(200, b"%PDF-1.4 fake " + bid.encode(), "application/pdf")
        self.send(404, "not found", "text/plain")


HTTPServer(("127.0.0.1", PORT), H).serve_forever()
