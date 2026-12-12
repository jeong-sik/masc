"""An optional foreground listener that survives a restart of the MASC server."""

from collections import deque
from contextlib import closing
from dataclasses import dataclass
from http.client import HTTPConnection, HTTPException
import json
from pathlib import Path
from threading import Event, Lock, Thread
import time
from urllib.parse import urlsplit

from dial import Dial
from lineup import Lineup, SLOT_SECONDS
from reel import AudioError, Bank, Clip, FRAME_BYTES, RATE
from transmitter import Packet, Source, memory_packet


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

    def open(self, connection, path):
        connection.request("GET", path, headers={"Authorization": "Bearer " + self.token})
        response = connection.getresponse()
        if response.status != 200:
            response.close()
            raise OSError("Broadcast endpoint was replaced")
        return response

    def current(self):
        with closing(HTTPConnection("127.0.0.1", self.port, timeout=2)) as status:
            with self.open(status, "/now") as response:
                data = json.load(response)
        if data["rate"] != RATE or type(data["second"]) is not int:
            raise ValueError("Unexpected broadcast format")
        return data

    def frames(self):
        # The native stream retains two one-second packets. A stalled socket
        # beyond that window must rejoin at the live edge.
        size = FRAME_BYTES * RATE
        with closing(HTTPConnection("127.0.0.1", self.port, timeout=2)) as conn:
            with self.open(conn, "/stream") as stream:
                previous = None
                while True:
                    pcm = stream.read(size)
                    if len(pcm) != size:
                        raise OSError("Broadcast stream closed")
                    # The source publishes sound, commits its receipt, then
                    # exposes the new metadata. A quick local client can race
                    # that commit. Do not overwrite the previous second.
                    deadline = int(time.time()) + 1
                    data = self.current()
                    while previous is not None and data["second"] <= previous:
                        remaining = deadline - time.time()
                        if remaining <= 0:
                            raise OSError("No fresh packet metadata")
                        time.sleep(min(0.01, remaining))
                        data = self.current()
                    previous = data["second"]
                    yield Packet(data["second"], Source(data["source"]), data["label"], pcm), data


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
    raise ValueError("The station has no verified spare track for the local listener")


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

    def receive(self, endpoint):
        while not self.stop.is_set():
            try:
                if endpoint is None:
                    endpoint, directory = self.connect()
                    if Path(directory) != self.directory:
                        lineup, backup = reserve(Path(directory))
                        with self.lock:
                            self.directory, self.lineup, self.backup = Path(directory), lineup, backup
                with closing(endpoint.frames()) as frames:
                    for packet, state in frames:
                        if self.stop.is_set():
                            return
                        with self.lock:
                            self.frames.append((packet, state))
            except (HTTPException, OSError, ValueError, KeyError, TypeError, AttributeError):
                pass
            endpoint = None
            self.stop.wait(1)

    def output(self, second):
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
        self.dial.now = state
        self.dial.publish(packet)
        return packet

    def play(self, endpoint, launch):
        reader = Thread(target=self.receive, args=(endpoint,), daemon=True)
        try:
            reader.start()
            self.dial.thread.start()
            launch(self.dial.url)
            while not self.stop.is_set():
                now = self.clock()
                self.output(int(now) - 1)
                self.stop.wait(max(0, int(now) + 1 - self.clock()))
        finally:
            self.stop.set()
            self.dial.close()
