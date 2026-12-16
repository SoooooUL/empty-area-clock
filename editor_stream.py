#!/usr/bin/env python3
"""Static wallpaper pixel-stream companion for the clock position editor.

The editor layer shows this stream as a full-output background while capturing
pointer drags through the same ui.pixelStream control. FrameServer protocol
handling is adapted from Noctalia's official wallhaven plugin (MIT, Noctalia
contributors); only a single static wallpaper frame is produced here.
"""

from __future__ import annotations

import argparse
import array
import fcntl
import mmap
import os
from pathlib import Path
import shutil
import signal
import socket
import struct
import subprocess
import threading
import time

VIDEO_EXTS = {".mp4", ".webm", ".mkv", ".avi", ".mov", ".m4v"}


def load_frame(path: Path, width: int, height: int) -> bytes:
    if not path.is_file():
        raise RuntimeError(f"wallpaper missing: {path}")
    size = width * height * 4
    magick = shutil.which("magick")
    convert = magick or shutil.which("convert")
    if path.suffix.lower() in VIDEO_EXTS:
        ffmpeg = shutil.which("ffmpeg")
        if not ffmpeg:
            raise RuntimeError("ffmpeg not found for video wallpaper")
        result = subprocess.run(
            [ffmpeg, "-v", "error", "-i", str(path), "-vf",
             f"scale={width}:{height}:force_original_aspect_ratio=increase,crop={width}:{height}",
             "-frames:v", "1", "-pix_fmt", "rgba", "-f", "rawvideo", "-"],
            check=True, capture_output=True,
        )
        raw = result.stdout
    elif convert:
        result = subprocess.run(
            [convert, str(path), "-auto-orient", "-resize", f"{width}x{height}^",
             "-gravity", "center", "-extent", f"{width}x{height}!", "-depth", "8", "rgba:-"],
            check=True, capture_output=True,
        )
        raw = result.stdout
    else:
        raise RuntimeError("ImageMagick (magick/convert) or ffmpeg not found")
    if len(raw) != size:
        raise RuntimeError(f"expected {size} RGBA bytes, got {len(raw)}")
    return raw


class FrameServer:
    def __init__(self, path: Path, width: int, height: int, frame: bytes):
        if not (0 < width <= 4096 and 0 < height <= 4096 and width * height <= 4194304):
            raise ValueError("invalid frame size")
        self.path = path
        self.width = width
        self.height = height
        self.frame = frame
        self.stopped = threading.Event()
        self.clients: set[socket.socket] = set()
        self.clients_lock = threading.Lock()
        self.last_client = time.monotonic()
        self.ever_connected = False
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        try:
            if self.path.exists():
                probe = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
                try:
                    probe.connect(str(self.path))
                except OSError:
                    self.path.unlink(missing_ok=True)
                finally:
                    probe.close()
            self.path.parent.mkdir(parents=True, exist_ok=True)
            self.server.bind(str(self.path))
            os.chmod(self.path, 0o600)
            self.server.listen(4)
            self.server.settimeout(0.25)
        except Exception:
            self.server.close()
            self.path.unlink(missing_ok=True)
            raise
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def receive(self, client: socket.socket) -> tuple[int, int] | None:
        while not self.stopped.is_set():
            try:
                data, ancillary, flags, _ = client.recvmsg(8, socket.CMSG_SPACE(16), socket.MSG_CMSG_CLOEXEC)
            except socket.timeout:
                continue
            except OSError:
                return None
            for level, kind, value in ancillary:
                if level == socket.SOL_SOCKET and kind == socket.SCM_RIGHTS:
                    descriptors = array.array("i")
                    descriptors.frombytes(value[: len(value) // descriptors.itemsize * descriptors.itemsize])
                    for descriptor in descriptors:
                        os.close(descriptor)
            if len(data) != 8 or ancillary or flags & (socket.MSG_TRUNC | socket.MSG_CTRUNC):
                return None
            return struct.unpack("<II", data)
        return None

    def stream(self, client: socket.socket) -> None:
        if self.receive(client) != (1, 1):
            return
        size = len(self.frame)
        descriptor = os.memfd_create("empty-area-clock-editor", os.MFD_CLOEXEC | os.MFD_ALLOW_SEALING)
        try:
            os.ftruncate(descriptor, size)
            fcntl.fcntl(descriptor, fcntl.F_ADD_SEALS, fcntl.F_SEAL_SHRINK | fcntl.F_SEAL_GROW | fcntl.F_SEAL_SEAL)
            with mmap.mmap(descriptor, size, access=mmap.ACCESS_WRITE) as buffer:
                buffer[:] = self.frame
                attached = False
                while not self.stopped.is_set() and self.receive(client) == (2, 0):
                    if not attached:
                        message = struct.pack("<IIII", 1, 0, self.width, self.height)
                        rights = [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", [descriptor]))]
                        if client.sendmsg([message], rights) != len(message):
                            return
                        attached = True
                    if client.send(struct.pack("<II", 2, 0)) != 8:
                        return
        finally:
            os.close(descriptor)

    def handle_client(self, client: socket.socket) -> None:
        try:
            with client:
                client.settimeout(0.5)
                self.stream(client)
        except (OSError, ValueError):
            pass
        finally:
            with self.clients_lock:
                self.clients.discard(client)
                idle = not self.clients
            if idle:
                self.last_client = time.monotonic()

    def serve(self) -> None:
        while not self.stopped.is_set():
            try:
                client, _ = self.server.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            try:
                credentials = client.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i"))
            except OSError:
                client.close()
                continue
            if struct.unpack("3i", credentials)[1] != os.geteuid():
                client.close()
                continue
            self.ever_connected = True
            with self.clients_lock:
                self.clients.add(client)
            threading.Thread(target=self.handle_client, args=(client,), daemon=True).start()

    def stop(self) -> None:
        self.stopped.set()
        try:
            self.server.close()
        except OSError:
            pass
        try:
            self.path.unlink(missing_ok=True)
        except OSError:
            pass


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--socket", required=True)
    parser.add_argument("--image", required=True)
    parser.add_argument("--width", type=int, required=True)
    parser.add_argument("--height", type=int, required=True)
    parser.add_argument("--transparent", action="store_true", help="Serve an all-transparent RGBA frame for pointer capture only")
    args = parser.parse_args()
    socket_path = Path(args.socket)
    try:
        if args.transparent:
            frame = bytes(args.width * args.height * 4)
        else:
            frame = load_frame(Path(args.image), args.width, args.height)
        server = FrameServer(socket_path, args.width, args.height, frame)
    except Exception as error:
        print(f"empty-area-clock editor stream: {error}", flush=True)
        return 1

    stop = threading.Event()

    def shutdown(_signum, _frame):
        stop.set()

    signal.signal(signal.SIGTERM, shutdown)
    signal.signal(signal.SIGINT, shutdown)
    started = time.monotonic()
    try:
        while not stop.is_set():
            now = time.monotonic()
            with server.clients_lock:
                active = len(server.clients)
            if server.ever_connected and active == 0 and now - server.last_client > 2.5:
                break
            if not server.ever_connected and now - started > 25.0:
                break
            stop.wait(0.1)
    finally:
        server.stop()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
