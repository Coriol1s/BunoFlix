#!/usr/bin/env python3
"""Local Jellyfin-shaped server for testing original-file downloads.

Generates two distinct synthetic MP4s using FFmpeg. Binds only to loopback.
No real Jellyfin credentials, library content or remote requests are used.
"""
import argparse
import hashlib
import json
import re
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

USER = "11111111111111111111111111111111"
PRIMARY = "22222222222222222222222222222222"
ALTERNATE = "33333333333333333333333333333333"
SERVER = "44444444444444444444444444444444"
TOKEN = "navigator-fixture-token"
DURATION = 20
TICKS = DURATION * 10_000_000

# Fields that a strict client, such as the Jellyfin Kotlin SDK, requires.
# Real servers always send them. Swift ignores the extra keys.
POLICY_DEFAULTS = {
    "IsAdministrator": False, "IsHidden": False, "IsDisabled": False,
    "EnableUserPreferenceAccess": True, "EnableRemoteControlOfOtherUsers": False,
    "EnableSharedDeviceControl": False, "EnableRemoteAccess": True,
    "EnableLiveTvManagement": False, "EnableLiveTvAccess": False, "EnableMediaPlayback": True,
    "EnableAudioPlaybackTranscoding": True, "EnableVideoPlaybackTranscoding": True,
    "EnablePlaybackRemuxing": True, "ForceRemoteSourceTranscoding": False,
    "EnableContentDeletion": False, "EnableSyncTranscoding": True, "EnableMediaConversion": False,
    "EnableAllDevices": True, "EnableAllChannels": True, "EnableAllFolders": True,
    "InvalidLoginAttemptCount": 0, "LoginAttemptsBeforeLockout": -1, "MaxActiveSessions": 0,
    "EnablePublicSharing": False, "RemoteClientBitrateLimit": 0, "SyncPlayAccess": "None",
}
SOURCE_DEFAULTS = {
    "ReadAtNativeFramerate": False, "IgnoreDts": False, "IgnoreIndex": False, "GenPtsInput": False,
    "SupportsTranscoding": False, "RequiresClosing": False, "RequiresLooping": False,
    "SupportsProbing": False, "TranscodingSubProtocol": "http", "HasSegments": False,
}
STREAM_DEFAULTS = {
    "IsInterlaced": False, "IsDefault": False, "IsForced": False, "IsHearingImpaired": False,
    "IsExternal": False, "IsTextSubtitleStream": False, "SupportsExternalStream": False,
    "IsOriginal": True,
}
UNSET_DATE = "0001-01-01T00:00:00.0000000Z"


def generate(directory, name, size, frequency):
    output = directory / f"{name}.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", f"testsrc2=size={size}:rate=24",
        "-f", "lavfi", "-i", f"sine=frequency={frequency}:sample_rate=48000",
        "-t", str(DURATION), "-c:v", "libx264", "-preset", "ultrafast",
        "-crf", "24", "-pix_fmt", "yuv420p", "-threads", "2",
        "-c:a", "aac", "-b:a", "96k", "-movflags", "+faststart", str(output),
    ], check=True, timeout=60)
    return output


class FixtureServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port, rate, directory, fast_until=0):
        super().__init__(("127.0.0.1", port), FixtureHandler)
        self.payloads = {
            PRIMARY: generate(directory, "primary", "640x360", 440).read_bytes(),
            ALTERNATE: generate(directory, "alternate", "426x240", 660).read_bytes(),
        }
        poster = directory / "poster.jpg"
        subprocess.run([
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi",
            "-i", "testsrc2=size=480x720:rate=1", "-frames:v", "1", str(poster),
        ], check=True, timeout=30)
        self.poster = poster.read_bytes()
        self.rate = rate * 1024
        # share of each file sent at full speed before the rate limit applies
        self.fast_until = fast_until / 100
        self.user_data = {"Key": "fixture-user-data", "Played": False, "PlaybackPositionTicks": 0,
                          "PlayCount": 0, "IsFavorite": False, "ItemId": PRIMARY}
        self.lock = threading.Lock()

    def user(self):
        return {"Id": USER, "Name": "fixture", "ServerId": SERVER,
                "Policy": {**POLICY_DEFAULTS, "AuthenticationProviderId": "Default", "PasswordResetProviderId": "Default", "EnableContentDownloading": True, "IsDisabled": False}}

    def item(self, identifier=PRIMARY):
        return {
            "Id": identifier, "Name": "Navigator download fixture", "Type": "Movie",
            "MediaType": "Video", "LocationType": "FileSystem", "VideoType": "VideoFile",
            "CanDownload": True, "IsFolder": False, "RunTimeTicks": TICKS,
            "Overview": "A synthetic video for offline playback testing.",
            "ProductionYear": 2026, "ProviderIds": {"Imdb": "tt99999999"},
            "ImageTags": {"Primary": "fixture-poster"}, "BackdropImageTags": ["fixture-backdrop"],
            "UserData": dict(self.user_data), "Chapters": [
                {"Name": "Start", "StartPositionTicks": 0, "ImageDateModified": UNSET_DATE},
                {"Name": "Second half", "StartPositionTicks": TICKS // 2, "ImageDateModified": UNSET_DATE},
            ],
        }

    def playback_info(self):
        sources = []
        for identifier, title, width, height in (
            (PRIMARY, "360p fixture", 640, 360), (ALTERNATE, "240p fixture", 426, 240)
        ):
            sources.append({
                **SOURCE_DEFAULTS, "Id": identifier, "Name": title, "Type": "Default", "Protocol": "File",
                "Path": f"/fixture/{identifier}.mp4", "VideoType": "VideoFile", "Container": "mp4",
                "Size": len(self.payloads[identifier]), "RunTimeTicks": TICKS,
                "SupportsDirectPlay": True, "SupportsDirectStream": True,
                "IsRemote": False, "IsInfiniteStream": False, "RequiresOpening": False,
                "MediaStreams": [
                    {**STREAM_DEFAULTS, "Index": 0, "Type": "Video", "Codec": "h264", "Width": width, "Height": height},
                    {**STREAM_DEFAULTS, "Index": 1, "Type": "Audio", "Codec": "aac", "Channels": 1, "Language": "eng",
                     "IsDefault": True},
                    {**STREAM_DEFAULTS, "Index": 2, "Type": "Subtitle", "Codec": "srt", "Language": "eng",
                     "IsExternal": True, "IsTextSubtitleStream": True, "DisplayTitle": "Fixture subtitles"},
                ],
            })
        return {"MediaSources": sources}


class FixtureHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, message, *args):
        # Never print request headers or query values.
        print(f"{self.command} {urlsplit(self.path).path} {args[1] if len(args) > 1 else ''}", flush=True)

    def handle(self):
        try:
            super().handle()
        except (BrokenPipeError, ConnectionResetError):
            pass

    def reply(self, status, body, mime="application/json", headers=None):
        if not isinstance(body, bytes):
            body = json.dumps(body, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for name, value in (headers or {}).items():
            self.send_header(name, str(value))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def body(self):
        size = int(self.headers.get("Content-Length", 0))
        if size > 65536:
            raise ValueError("Oversize request")
        return json.loads(self.rfile.read(size)) if size else {}

    def authenticated(self):
        authorization = self.headers.get("Authorization", "")
        return (f'Token="{TOKEN}"' in authorization or f"Token={TOKEN}" in authorization
                or self.headers.get("X-Emby-Token") == TOKEN)

    def send_media(self, identifier):
        if not self.authenticated():
            return self.reply(403, {"Error": "Download permission required"})
        payload = self.server.payloads[identifier]
        etag = '"' + hashlib.sha256(payload).hexdigest() + '"'
        total = len(payload)
        start, stop, status = 0, total, 200
        byte_range = self.headers.get("Range")
        if byte_range and self.headers.get("If-Range", etag) == etag:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", byte_range)
            if not match or int(match[1]) >= total:
                return self.reply(416, b"", "video/mp4", {"Content-Range": f"bytes */{total}"})
            start = int(match[1])
            stop = min(int(match[2]) + 1, total) if match[2] else total
            if start >= stop:
                return self.reply(416, b"", "video/mp4", {"Content-Range": f"bytes */{total}"})
            status = 206
        self.send_response(status)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Content-Length", str(stop - start))
        self.send_header("Content-Disposition", f'attachment; filename="{identifier}.mp4"')
        self.send_header("ETag", etag)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Cache-Control", "no-store")
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{stop - 1}/{total}")
        self.end_headers()
        if self.command == "HEAD":
            return
        print(f"  media={identifier} offset={start} bytes={stop - start}", flush=True)
        target = time.monotonic()
        try:
            for offset in range(start, stop, 32768):
                block = memoryview(payload)[offset:min(offset + 32768, stop)]
                if offset < total * self.server.fast_until:
                    target = time.monotonic()
                elif self.server.rate:
                    target += len(block) / self.server.rate
                    time.sleep(max(0, target - time.monotonic()))
                self.wfile.write(block)
        except (BrokenPipeError, ConnectionResetError):
            print("  transfer interrupted", flush=True)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        parts = urlsplit(self.path)
        path = parts.path.rstrip("/")
        segments = path.strip("/").split("/")
        if path == "/System/Info/Public":
            return self.reply(200, {"Id": SERVER, "ServerName": "Navigator fixture", "Version": "10.11.0"})
        if path == "/QuickConnect/Enabled":
            return self.reply(200, False)
        # Jellyfin accepts ids with or without dashes. The Kotlin SDK sends dashes.
        if path.replace("-", "").lower() == f"/users/{USER}" or path == "/Users/Me":
            return self.reply(200, self.server.user())
        if path == "/Items":
            query = {key.lower(): value[0] for key, value in parse_qs(parts.query).items()}
            kind = query.get("includeitemtypes", "Movie")
            items = [self.server.item()] if "movie" in kind.lower() else []
            return self.reply(200, {"Items": items, "TotalRecordCount": len(items), "StartIndex": 0})
        if path in ("/UserItems/Resume", "/Shows/NextUp") or path.endswith("/Similar"):
            return self.reply(200, {"Items": [], "TotalRecordCount": 0})
        if len(segments) >= 2 and segments[0] == "Items":
            identifier = segments[1].replace("-", "").lower()
            if identifier in self.server.payloads:
                if len(segments) == 2:
                    return self.reply(200, self.server.item(identifier))
                if segments[2] == "PlaybackInfo":
                    return self.reply(200, self.server.playback_info())
                if segments[2] == "Download":
                    return self.send_media(identifier)
                if segments[2] == "Images" and len(segments) >= 4 and segments[3] in ("Primary", "Backdrop"):
                    return self.reply(200, self.server.poster, "image/jpeg")
                if segments[2].lower() == "userdata":
                    return self.reply(200, dict(self.server.user_data))
        if path.endswith("/Subtitles/2/Stream.vtt"):
            if not self.authenticated():
                return self.reply(403, {})
            return self.reply(200, b"WEBVTT\n\n00:00:00.000 --> 00:00:19.000\nOffline subtitle fixture\n", "text/vtt")
        return self.reply(404, {"Error": "Fixture endpoint not found"})

    def do_POST(self):
        path = urlsplit(self.path).path
        body = self.body()
        if path == "/Users/AuthenticateByName":
            return self.reply(200, {"User": self.server.user(), "AccessToken": TOKEN, "ServerId": SERVER})
        if path.endswith("/PlaybackInfo"):
            return self.reply(200, self.server.playback_info())
        if path.lower().endswith("/userdata"):
            if not self.authenticated():
                return self.reply(403, {})
            with self.server.lock:
                self.server.user_data.update({key: value for key, value in body.items()
                                              if key in ("PlaybackPositionTicks", "Played", "LastPlayedDate")})
                return self.reply(200, dict(self.server.user_data))
        if path == "/Sessions/Logout":
            return self.reply(204, b"")
        # Stream playback/report requests are intentionally unsupported.
        return self.reply(404, {"Error": "Fixture endpoint not found"})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--rate", type=int, default=256, help="KiB/s per media request, 0 for no artificial limit")
    parser.add_argument("--fast-until", type=int, default=0, metavar="PERCENT",
                        help="send each file up to this percent at full speed, then apply --rate")
    args = parser.parse_args()
    if args.rate < 0:
        parser.error("Rate cannot be negative")
    if not 0 <= args.fast_until <= 100:
        parser.error("--fast-until must be from 0 to 100")
    with tempfile.TemporaryDirectory(prefix="navigator-offline-fixture-") as directory:
        server = FixtureServer(args.port, args.rate, Path(directory), args.fast_until)
        print(f"Server: http://127.0.0.1:{server.server_port}; user: fixture; password: empty", flush=True)
        print(f"Title: {PRIMARY}; alternate: {ALTERNATE}", flush=True)
        for identifier, payload in server.payloads.items():
            print(f"{identifier}: {len(payload)} bytes, SHA-256 {hashlib.sha256(payload).hexdigest()}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            server.server_close()


if __name__ == "__main__":
    main()
