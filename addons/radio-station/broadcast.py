"""Run the station independently of Keeper turn duration and listener presence."""

import asyncio
import json
import sqlite3
import time

from lineup import SLOT_SECONDS
from newsroom import Phase
from patchbay_signal import deliver
from reel import AudioError, RATE
from transmitter import Transmitter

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
        # Prepare the schedule only after the saved transmission cursor
        # accepts this clock. A restart must not open past editions.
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
        start = self.room.lineup.start(second)
        following = None
        try:
            packet = self.air.emit(second, self.dial.publish)
            if packet is None:
                if self.air.resume_at is not None and self.fault != "station_clock_rollback":
                    self.fault = "station_clock_rollback"
                    self.dial.pause_until(self.air.resume_at)
                return
            self.room.tick(second)
            following = self.room.grid(start + SLOT_SECONDS)[0]
            self.fault = None
        except sqlite3.Error:
            self.fault = "station_storage_unavailable"
            packet = self.air.recover_output(second, self.dial.publish)
        finally:
            if self.air.pending_pauses:
                self.air.record_pauses()
        self.dial.describe(packet, {
            "name": self.room.lineup.name, "rate": RATE, "second": second, "source": packet.source,
            "label": packet.label, "edition": self.air.edition if self.air.start == start else None,
            "next": following, "elapsed": second - start, "duration": SLOT_SECONDS,
            "reason": self.fault or self.air.reason,
        })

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
        started = self.clock()
        self.room.receipt(delivery, started, None)
        try:
            receipt = await deliver(self.workspace, self.port, INSTALLATION, binding(page["keeper"]),
                                    delivery, "radio_station_" + page["purpose"])
        except (OSError, ValueError, RecursionError):
            receipt = None
        if receipt is not None:
            self.room.receipt(delivery, started, receipt)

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
            # Once the signed request is in flight it can already have reached
            # MASC. Let the bounded delivery record its receipt, even on handoff.
            if job.done() or (key[0] == "render" and key not in wanted):
                if not job.done():
                    job.cancel()
                try:
                    await job
                except asyncio.CancelledError:
                    # Retiring a stale job is expected. Cancellation of the
                    # station itself must reach operate before new work starts.
                    if asyncio.current_task().cancelling():
                        raise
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
        now = self.clock()
        return {**self.room.log(start, now=now), "coverage": self.air.coverage(start, now)}
