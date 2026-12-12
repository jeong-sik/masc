"""An optional foreground listener that survives a restart of the MASC server."""

from collections import deque
from contextlib import closing
from dataclasses import dataclass
from http.client import HTTPConnection, HTTPException
import json
from pathlib import Path
import sys
from threading import Event, Lock, Thread
import time
from urllib.parse import urlsplit

from dial import Dial, FRAME_MIME, METADATA_BYTES
from lineup import Lineup, SLOT_SECONDS
from reel import AudioError, Bank, Clip, FRAME_BYTES, RATE
from transmitter import Packet, Source, memory_packet


class ListenerNotice(Exception):
    """A local instruction that is safe to print without connection details."""


class IncompatibleStation(ListenerNotice):
    """The selected worker cannot deliver timestamped audio."""


UNAVAILABLE = (HTTPException, OSError, ValueError, KeyError, TypeError, AttributeError, RecursionError)


@dataclass(frozen=True)
class Endpoint:
    port: int
    token: str

    @classmethod
    def local(cls, url):
        parsed = urlsplit(url)
        if (parsed.scheme != "http" or parsed.hostname != "127.0.0.1" or not parsed.port
                or parsed.username is not None or parsed.path != "/" or parsed.query
                or not parsed.fragment or not parsed.fragment.isascii()):
            raise ValueError("Expected a private loopback broadcast address")
        return cls(parsed.port, parsed.fragment)

    def frames(self):
        # A slow socket rejoins at the live edge. Never infer a packet's clock
        # from a separate status request, even on the first frame.
        size = FRAME_BYTES * RATE
        with closing(HTTPConnection("127.0.0.1", self.port, timeout=2)) as conn:
            conn.request("GET", "/frames", headers={"Authorization": "Bearer " + self.token})
            with conn.getresponse() as stream:
                if stream.status == 404 or (stream.status == 200 and stream.headers.get_content_type() != FRAME_MIME):
                    raise IncompatibleStation("Update the station worker to use timestamped /frames audio")
                if stream.status != 200:
                    raise OSError("Broadcast endpoint was replaced")
                previous = None
                while True:
                    header = stream.readline(METADATA_BYTES + 1)
                    if not header.endswith(b"\n"):
                        raise OSError("Incomplete station frame metadata")
                    data = json.loads(header.decode("utf-8"))
                    if (not isinstance(data, dict) or data.get("rate") != RATE
                            or type(data.get("second")) is not int or not isinstance(data.get("label"), str)
                            or (previous is not None and data["second"] <= previous)):
                        raise ValueError("Invalid station frame metadata")
                    source = Source(data["source"])
                    pcm = stream.read(size)
                    if len(pcm) != size:
                        raise OSError("Broadcast stream closed")
                    previous = data["second"]
                    yield Packet(previous, source, data["label"], pcm), data


def reserve(directory):
    """Read only station data. Never import code from an installed package."""
    lineup = Lineup.load(directory / "station.toml")
    folder = directory / "music"
    catalog = {item["track_id"]: item["clip"] for item in json.loads((folder / "index.json").read_bytes())}
    bank = Bank(folder, folder)
    for key in lineup.reserve:
        try:
            clip = Clip(**catalog[key])
            bank.verify(clip)
            return lineup, (clip, bank.read(clip, 0, clip.frames))
        except (AudioError, KeyError):
            continue
    raise ListenerNotice("The station has no verified spare track for the local listener")


class Receiver:
    """An independent, one-second delayed output. It cannot submit any station work."""

    def __init__(self, connect, directory, *, clock=time.time):
        self.connect = connect
        self.directory = Path(directory)
        self.lineup, self.backup = reserve(self.directory)
        self.clock = clock
        self.frames = deque(maxlen=2)
        self.lock = Lock()
        self.stop = Event()
        self.dial = Dial(0)
        self.requested = self.directory
        self.loading = False

    def refresh_spare(self):
        # Loading a replacement can block on storage. Neither the live reader
        # nor the listener clock waits for it. Coalesce successive upgrades.
        while True:
            with self.lock:
                directory = self.requested
                if self.stop.is_set() or directory == self.directory:
                    self.loading = False
                    return
            try:
                replacement = reserve(directory)
            except (ListenerNotice, *UNAVAILABLE):
                replacement = None
            with self.lock:
                if self.requested != directory:
                    continue
                if replacement is not None:
                    self.lineup, self.backup = replacement
                    self.directory = directory
                self.loading = False
                return

    def receive(self, endpoint, stream=None):
        last_notice = None
        while not self.stop.is_set():
            try:
                if endpoint is None:
                    endpoint, directory = self.connect()
                    with self.lock:
                        self.requested = Path(directory)
                        if self.requested != self.directory and not self.loading:
                            self.loading = True
                            Thread(target=self.refresh_spare, daemon=True).start()
                with closing(endpoint.frames() if stream is None else stream) as frames:
                    stream = None
                    for packet, state in frames:
                        last_notice = None
                        if self.stop.is_set():
                            return
                        with self.lock:
                            self.frames.append((packet, state))
            except ListenerNotice as error:
                notice = str(error)
                if notice != last_notice:
                    print(notice, file=sys.stderr, flush=True)
                    last_notice = notice
            except UNAVAILABLE:
                # Raw transport and decoding errors may contain private data.
                pass
            endpoint = None
            self.stop.wait(1)

    def output(self, second):
        last = self.dial.now.get("second")
        if last is not None and second <= last:
            if second < last and self.dial.resume_at is None:
                with self.lock:
                    self.frames.clear()
                self.dial.pause_until(last + 1)
            return
        with self.lock:
            live = next((frame for frame in reversed(self.frames) if frame[0].second == second), None)
            lineup, backup = self.lineup, self.backup
        if live:
            packet, state = live
        else:
            # This locally generated second belongs only to this listener.
            # It never lands in station_status, transmissions or station_log.
            start = lineup.start(second)
            label, pcm = memory_packet(backup, second - start)
            packet = Packet(second, Source.MEMORY, label, pcm)
            state = {"name": lineup.name, "rate": RATE, "second": second, "source": packet.source,
                     "label": label, "edition": lineup.brief(start), "next": lineup.brief(start + SLOT_SECONDS),
                     "elapsed": second - start, "duration": SLOT_SECONDS, "listener_backup": True}
        if self.dial.publish(packet):
            self.dial.describe(packet, state)
            return packet

    def play(self, endpoint, launch):
        try:
            stream = endpoint.frames()
            try:
                # Reject incompatible installations before opening the browser.
                self.frames.append(next(stream))
            except UNAVAILABLE:
                # A transient outage at startup still has a verified local spare.
                endpoint = stream = None
            reader = Thread(target=self.receive, args=(endpoint, stream), daemon=True)
            reader.start()
            self.dial.thread.start()
            launch(self.dial.url)
            while not self.stop.is_set():
                now = self.clock()
                self.output(int(now) - 1)
                # A correction between these reads must not turn one tick
                # into a sleep for the entire rollback.
                self.stop.wait(min(1, max(0, int(now) + 1 - self.clock())))
        finally:
            self.stop.set()
            self.dial.close()
