#!/usr/bin/env python3
"""Pre-roll clip service for the Xiaofang camera.

Keeps a rolling buffer of 5 second MPEG-TS segments pulled from the go2rtc
relay, so a motion event can produce a clip that starts a few seconds BEFORE
the trigger instead of at it.

  GET /clip?dur=30&pre=15   -> mp4 (H.264 copy + AAC), pre-roll + dur seconds live
  GET /health               -> plain text status

Segments live in /dev/shm (RAM). Nothing is written to disk except the clip
being served, which is deleted once the response is finished.
"""

import glob
import http.server
import os
import shutil
import socketserver
import subprocess
import threading
import time
import urllib.parse

SRC = os.environ.get("SRC", "rtsp://127.0.0.1:8554/xiaofang")
PORT = int(os.environ.get("PORT", "8750"))
SEGDIR = os.environ.get("SEGDIR", "/dev/shm/xfseg")
SEGLEN = 5
KEEP = 120  # seconds of history to keep on the ring

_lock = threading.Lock()
_seg_proc = None


def log(msg):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), msg, flush=True)


# ---------------------------------------------------------------- segmenter
def segmenter_loop():
    """Keep exactly one ffmpeg writing 5 s TS segments; restart it on exit."""
    global _seg_proc
    os.makedirs(SEGDIR, exist_ok=True)
    # MPEG-TS has no pcm_alaw mapping, so the camera audio must be
    # re-encoded to AAC inside the segments; the video stays a copy.
    cmd = [
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error",
        "-rtsp_transport", "tcp", "-i", SRC,
        "-map", "0:v:0", "-map", "0:a:0?",
        "-c:v", "copy", "-c:a", "aac", "-b:a", "32k",
        "-f", "segment", "-segment_format", "mpegts",
        "-segment_time", str(SEGLEN),
        "-reset_timestamps", "1",
        "-strftime", "1",
        os.path.join(SEGDIR, "seg_%Y%m%d_%H%M%S.ts"),
    ]
    while True:
        log("starting segmenter")
        try:
            _seg_proc = subprocess.Popen(cmd)
            _seg_proc.wait()
        except Exception as exc:  # noqa: BLE001
            log("segmenter error: %s" % exc)
        finally:
            _seg_proc = None
        log("segmenter exited, restarting in 3 s")
        time.sleep(3)


def prune_loop():
    """Drop segments older than KEEP seconds and stale temp files."""
    while True:
        cutoff = time.time() - KEEP
        for path in glob.glob(os.path.join(SEGDIR, "seg_*.ts")):
            try:
                if os.path.getmtime(path) < cutoff:
                    os.unlink(path)
            except OSError:
                pass
        for path in glob.glob("/tmp/xfclip_*"):
            try:
                if os.path.getmtime(path) < cutoff:
                    os.unlink(path)
            except OSError:
                pass
        time.sleep(SEGLEN)


# ------------------------------------------------------------------- clips
def seg_duration(path):
    """Duration in seconds of a segment, falling back to SEGLEN."""
    try:
        out = subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries", "format=duration",
             "-of", "csv=p=0", path],
            capture_output=True, text=True, timeout=20,
        ).stdout.strip()
        return float(out)
    except (ValueError, OSError, subprocess.SubprocessError):
        return float(SEGLEN)


def recent_segments(pre_seconds):
    """Oldest-first segment paths covering at least pre_seconds of history."""
    files = sorted(glob.glob(os.path.join(SEGDIR, "seg_*.ts")))
    # the newest file is still being written, so skip it
    files = files[:-1]
    chosen = []
    total = 0.0
    for path in reversed(files):
        if total >= pre_seconds:
            break
        chosen.append(path)
        total += seg_duration(path)
    chosen.reverse()
    return chosen


def build_clip(dur, pre):
    stamp = time.strftime("%Y%m%d-%H%M%S")
    live = "/tmp/xfclip_live_%s.ts" % stamp
    combined = "/tmp/xfclip_all_%s.ts" % stamp
    out = "/tmp/xfclip_%s.mp4" % stamp

    segs = recent_segments(pre)
    log("clip request dur=%s pre=%s using %d segment(s)" % (dur, pre, len(segs)))

    # 1. record the live part
    subprocess.run(
        ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error",
         "-rtsp_transport", "tcp", "-i", SRC,
         "-t", str(dur), "-map", "0:v:0", "-map", "0:a:0?",
         "-c:v", "copy", "-c:a", "aac", "-b:a", "32k",
         "-f", "mpegts", "-y", live],
        check=False, timeout=dur + 30,
    )
    if not os.path.exists(live) or os.path.getsize(live) < 10000:
        raise RuntimeError("live recording produced nothing")

    # 2. byte-concatenate: pre-roll segments then the live part
    with open(combined, "wb") as dst:
        for seg in segs:
            try:
                with open(seg, "rb") as src:
                    shutil.copyfileobj(src, dst)
            except OSError:
                pass
        with open(live, "rb") as src:
            shutil.copyfileobj(src, dst)

    # 3. remux to mp4 with AAC audio, same shape as the existing clips
    rc = subprocess.run(
        ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
         "-i", combined,
         "-map", "0:v:0", "-map", "0:a:0?",
         "-c:v", "copy", "-c:a", "aac", "-b:a", "64k",
         "-movflags", "+faststart", out],
        check=False, timeout=120,
    ).returncode
    for path in (live, combined):
        try:
            os.unlink(path)
        except OSError:
            pass
    if rc != 0 or not os.path.exists(out) or os.path.getsize(out) < 10000:
        raise RuntimeError("remux failed rc=%s" % rc)
    return out


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, fmt, *args):  # quieter default logging
        log("%s %s" % (self.address_string(), fmt % args))

    def do_GET(self):  # noqa: N802
        parsed = urllib.parse.urlparse(self.path)
        query = urllib.parse.parse_qs(parsed.query)

        if parsed.path == "/health":
            segs = glob.glob(os.path.join(SEGDIR, "seg_*.ts"))
            body = "segments=%d segmenter=%s\n" % (
                len(segs), "up" if _seg_proc and _seg_proc.poll() is None else "down")
            self._reply(200, "text/plain", body.encode())
            return

        if parsed.path != "/clip":
            self._reply(404, "text/plain", b"not found\n")
            return

        try:
            dur = max(5, min(120, int(query.get("dur", ["30"])[0])))
            pre = max(0, min(60, int(query.get("pre", ["15"])[0])))
        except ValueError:
            self._reply(400, "text/plain", b"bad params\n")
            return

        if not _lock.acquire(blocking=False):
            self._reply(429, "text/plain", b"a clip is already being built\n")
            return
        try:
            path = build_clip(dur, pre)
            size = os.path.getsize(path)
            self.send_response(200)
            self.send_header("Content-Type", "video/mp4")
            self.send_header("Content-Length", str(size))
            self.end_headers()
            with open(path, "rb") as fh:
                shutil.copyfileobj(fh, self.wfile)
            os.unlink(path)
        except Exception as exc:  # noqa: BLE001
            log("clip failed: %s" % exc)
            self._reply(500, "text/plain", ("error: %s\n" % exc).encode())
        finally:
            _lock.release()

    def _reply(self, code, ctype, body):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


if __name__ == "__main__":
    threading.Thread(target=segmenter_loop, daemon=True).start()
    threading.Thread(target=prune_loop, daemon=True).start()
    log("pre-roll service listening on %d, source %s" % (PORT, SRC))
    Server(("0.0.0.0", PORT), Handler).serve_forever()
