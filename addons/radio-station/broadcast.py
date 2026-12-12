"""Run the station independently of Keeper turn duration and listener presence."""

import asyncio
import json
import sqlite3
import time

from lineup import SLOT_SECONDS
from newsroom import Phase
from patchbay_signal import deliver
from reel import AudioError, RATE
from transmitter import Packet, Source, Transmitter, memory_packet

INSTALLATION = "radio-station"


def binding(keeper):
    return "page-" + keeper


class Station:
    def __init__(self, room, studio, dial, workspace, port, *, clock=time.time):
        self.room, self.studio, self.dial = room, studio, dial
        self.workspace, self.port = workspace, port
        self.clock = clock
        self.air = None
        self.fault = None
        self.jobs = {}
        self.changed = asyncio.Event()

    async def start(self):
        now = self.clock()
        self.room.tick(now)
        current = self.room.lineup.start(now)
        ready = [r[0] for r in self.room.db.execute(
            "SELECT reel FROM editions WHERE start>=? AND reel IS NOT NULL", (current,))]
        backup = await asyncio.to_thread(self.studio.warm, ready)
        self.air = Transmitter(self.room, self.studio, backup)
        self.dial.thread.start()
        self.tick()
        self.changed.set()

    def tick(self):
        second = int(self.clock())
        try:
            self.air.emit(second, self.dial.publish)
            self.room.tick(second)
            self.fault = None
            active = self.room.get(self.room.lineup.start(second))
            packet = self.air.latest
            if packet and packet.second == second:
                show = self.room.summary(active)
                next_start = active["start"] + SLOT_SECONDS
                following = self.room.grid(next_start)[0]
                self.dial.now = {
                    "name": self.room.lineup.name, "rate": RATE, "second": second, "source": packet.source,
                    "label": packet.label, "edition": show, "next": following,
                    "elapsed": second - active["start"], "duration": SLOT_SECONDS,
                    "reason": self.air.reason,
                }
        except sqlite3.Error:
            # Audio can already be in the buffer when the receipt fails.
            # Dial deduplicates by second. Never record a successful transmission here.
            self.fault = "station_storage_unavailable"
            title, data = memory_packet(self.air.backup, second - self.room.lineup.start(second))
            self.dial.publish(Packet(second, Source.MEMORY, title, data))
            self.dial.now = {"name": self.room.lineup.name, "rate": RATE, "second": second,
                             "source": Source.MEMORY, "label": title, "reason": self.fault}

    async def produce(self, row):
        try:
            reel = await self.studio.produce(json.loads(row["draft"]))
        except (AudioError, OSError) as error:
            outcome = {"error": str(error) if isinstance(error, AudioError) else "studio_storage_unavailable"}
        else:
            outcome = {"reel": reel}
        self.room.rendered(row["start"], row["revision"], self.clock(), **outcome)
        self.changed.set()

    async def notify(self, page):
        delivery = page["delivery"]
        try:
            receipt = await deliver(self.workspace, self.port, INSTALLATION, binding(page["keeper"]),
                                    delivery, "radio_station_" + page["purpose"])
        except (OSError, ValueError, RecursionError):
            receipt = None
        self.room.receipt(delivery, self.clock(), receipt)

    async def reconcile(self):
        now = self.clock()
        wanted = {}
        for row in self.room.pending(now):
            if Phase(row["phase"]) == Phase.APPROVED:
                wanted[("render", row["start"], row["revision"])] = (self.produce, row)
        for page in self.room.outbound(now):
            # Retry an uncertain HTTP receipt under its original delivery identity
            # on the next station minute. The editorial checkpoint has its own ID.
            if page["attempted"] is None or int(page["attempted"] // 60) < int(now // 60):
                wanted[("page", page["delivery"])] = (self.notify, page)
        for key, job in list(self.jobs.items()):
            if job.done() or key not in wanted:
                if not job.done():
                    job.cancel()
                try:
                    await job
                except asyncio.CancelledError:
                    pass
                finally:
                    del self.jobs[key]
        for key, (action, row) in wanted.items():
            if key not in self.jobs:
                self.jobs[key] = asyncio.create_task(action(row))

    async def operate(self):
        try:
            while True:
                self.changed.clear()
                self.tick()
                if self.fault is None:
                    try:
                        await self.reconcile()
                    except sqlite3.Error:
                        self.fault = "station_storage_unavailable"
                # Wake on a submission or the next whole second of the station clock.
                try:
                    await asyncio.wait_for(self.changed.wait(), timeout=1 - self.clock() % 1)
                except TimeoutError:
                    pass
        finally:
            for job in self.jobs.values():
                job.cancel()
            await asyncio.gather(*self.jobs.values(), return_exceptions=True)
            self.jobs.clear()

    def status(self):
        now = self.clock()
        start = self.room.lineup.start(now)
        return {"on_air": self.dial.now, "fault": self.fault, "coverage": self.air.coverage(start, now),
                "outstanding_signals": len(self.room.outbound(now))}

    def log(self, start):
        return {**self.room.log(start), "coverage": self.air.coverage(start, self.clock())}
