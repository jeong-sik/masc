"""Send due station signals to Patchbay, one at a time for each destination."""
from __future__ import annotations

import asyncio
import json
import logging
from pathlib import Path
import time

from air import AirEngine
from models import PlaybackMode, SignalKind, StandbyState
from news_wire import notify_desk
from patchbay_signal import NotSent, ReceiptMismatch, deliver
from store import LIVE_ONLY_SIGNALS, RadioStore

LOG = logging.getLogger("radio.signals")

SIGNAL_BATCH_CONCURRENCY = 8
SIGNAL_POLL_SECONDS = 0.15


async def _deliver_one_signal(
    store: RadioStore, workspace: Path, port: int, installation: str, sig: dict,
    *, context: dict | None = None, clock=None, current=None, program: str | Path | None = None,
) -> None:
    if clock is None:
        clock = time.time
    # A controller can attach between outbox selection and this task's
    # first turn. Consume that wake before this connection can fail.
    store.recheck_live_calls(clock())
    # An earlier delivery may have yielded to a cancellation or a revision.
    # Check the mode first: claiming a reservation without sending it
    # would keep an unsent invitation from moving to the shared cue.
    if ((sig["kind"] in LIVE_ONLY_SIGNALS and store.mode() != PlaybackMode.LIVE)
            or not store.begin_signal_delivery(sig)):
        return
    # Preserve the recorded role for eligibility checks. Substitute the
    # committed wire only at the last step before signing the delivery.
    if sig.get("return_binding"):
        sig = dict(sig, binding=sig["return_binding"])
    controller = store.controller_generation
    try:
        options = {"context": context} if context is not None else {}
        if program is not None:
            options["program"] = program
        if sig.get("attempts", 0) > 0:
            options["retry"] = True
        if sig["kind"] in (SignalKind.SCRIPT_REVIEW, SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED):
            options["script_ref"] = json.loads(sig["payload_json"])
        receipt, terminal = await deliver(
            workspace, port, installation, sig["binding"], sig["id"], sig["kind"], **options
        )
    except ReceiptMismatch:
        # The request reached Patchbay. Never release its reserved route or
        # treat the unrelated ID as authority to read a script.
        store.note_receipt_mismatch(sig["id"], current=current)
        store.fail_signal(sig["id"], clock(), controller=controller)
        return
    except NotSent:
        # Only undo a reservation made by this send. A previous timeout
        # still pins the original route even if the next connection fails.
        store.fail_signal(sig["id"], clock(), controller=controller,
                          reserved_attempt=sig["attempts"] if sig["reserved"] else None)
        return
    except asyncio.CancelledError:
        raise
    except Exception as exc:
        LOG.warning("Patchbay signal delivery error (%s)", type(exc).__name__)
        store.fail_signal(sig["id"], clock(), controller=controller)
        return

    if receipt:
        store.mark_signal_delivered(sig["id"], receipt, clock(), current=current)
    elif terminal:
        store.fail_signal(sig["id"], clock(), terminal="rejected_or_unconfigured")
    else:
        store.fail_signal(sig["id"], clock(), controller=controller)


class _SignalDeliveries:
    """Keep a single outstanding receipt per actual Patchbay destination."""

    def __init__(self, wake: asyncio.Event):
        self.wake = wake
        self.jobs: dict[str, asyncio.Task] = {}
        self.preparing: dict[str, dict] = {}

    def start(self, destination, delivery):
        task = asyncio.create_task(delivery)
        self.jobs[destination] = task
        task.add_done_callback(lambda _: self.wake.set())

    def yield_to_live_calls(self, air: AirEngine, now: float):
        # One Keeper can be the current guest and the next presenter.
        # An already sent preparation may still be awaiting its receipt.
        for destination, preparation in self.preparing.items():
            job = self.jobs[destination]
            if job.done() or job.cancelling():
                continue
            for call in air.store.urgent_return_calls(destination, now):
                payload = json.loads(call["payload_json"])
                if (air.return_ready(call, payload, now) is True
                        and air.signal_current(call, payload, now) is True):
                    air.store.fail_signal(preparation["id"], now, terminal="preparation_preempted")
                    # Keep the wire busy until the old transport has shut down.
                    job.cancel()
                    break

    def collect(self):
        failure = None
        for destination, task in list(self.jobs.items()):
            if task.done():
                del self.jobs[destination]
                if task.cancelled():
                    continue
                # Observe every finished delivery before entering the retry
                # delay. A shared storage error needs only one pause.
                error = task.exception()
                if failure is None:
                    failure = error
        if failure is not None:
            raise failure

    async def close(self):
        for task in self.jobs.values():
            task.cancel()
        await asyncio.gather(*self.jobs.values(), return_exceptions=True)


async def pump_signals_once(
    store: RadioStore,
    workspace: Path,
    port: int,
    installation: str,
    *,
    air: AirEngine | None = None,
    now: float | None = None,
    limit: int = 20,
    max_concurrency: int = SIGNAL_BATCH_CONCURRENCY,
    deliveries: _SignalDeliveries | None = None,
    host_has_tools: asyncio.Event | None = None,
    program: str | Path | None = None,
) -> int:
    """Send one due signal per route, sharing slots across the live loop's iterations."""
    if host_has_tools is not None and not host_has_tools.is_set():
        return 0
    clock = air.clock if air is not None else time.time
    ts = float(clock()) if now is None else now
    if deliveries and air:
        deliveries.yield_to_live_calls(air, ts)
    busy = frozenset(deliveries.jobs) if deliveries else frozenset()
    capacity = max(1, max_concurrency) - len(busy)
    if capacity <= 0:
        return 0
    store.recheck_live_calls(ts)
    # Only a live clock can recheck the prospective presenter and cutoff.
    exclude = frozenset() if air else frozenset({SignalKind.SHIFT_PREPARE})
    due = store.due_signals(ts, limit=limit, busy=busy, prepare_panel=bool(air and air.prepare_panel),
                            exclude=exclude)
    if not due:
        return 0
    first_per_binding: dict[str, dict] = {}
    for sig in due:
        destination = sig.get("return_binding") or sig["binding"]
        first_per_binding.setdefault(destination, sig)
    sem = asyncio.Semaphore(max(1, max_concurrency))

    async def _run_one(item: dict) -> None:
        async with sem:
            if host_has_tools is not None and not host_has_tools.is_set():
                return
            # A queue can expire while another delivery holds the semaphore.
            # Retire stale notices before checking the return route and receipts.
            if air is not None and item["kind"] in (
                SignalKind.SCRIPT_REVIEW, SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED,
                SignalKind.PANEL_ASK, SignalKind.PANEL_REPLY,
            ):
                when = float(clock())
                air.expire_queue(when)
                if item["kind"] not in (SignalKind.PANEL_ASK, SignalKind.PANEL_REPLY):
                    air.scripts.reconcile(json.loads(item["payload_json"])["channel"], when)
            if air is not None and item.get("return_binding"):
                when = float(clock())
                ready = air.return_ready(item, json.loads(item["payload_json"]), when)
                if ready is not True:
                    store.hold_signal(item, when, expired=ready is False, outputs=air.wired_outputs)
                    return
            if air and deliveries and item["kind"] == SignalKind.SHIFT_PREPARE:
                destination = item["return_binding"]
                deliveries.preparing[destination] = item
                try:
                    await deliver_signal(air, workspace, port, installation, item, program=program)
                finally:
                    del deliveries.preparing[destination]
            elif air is not None:
                await deliver_signal(air, workspace, port, installation, item, program=program)
            else:
                await _deliver_one_signal(store, workspace, port, installation, item, program=program)

    if deliveries is not None:
        started = 0
        for destination, item in first_per_binding.items():
            if started >= capacity:
                break
            deliveries.start(destination, _run_one(item))
            started += 1
        return started

    results = await asyncio.gather(*(_run_one(item) for item in first_per_binding.values()), return_exceptions=True)
    # Finish the other bindings before retrying a wave whose state was not recorded.
    for result in results:
        if isinstance(result, BaseException):
            raise result
    return len(first_per_binding)


async def deliver_signal(air: AirEngine, workspace: Path, port: int, installation: str, sig: dict,
                         *, program: str | Path | None = None):
    store = air.store
    if sig["kind"] in (SignalKind.SCRIPT_REVIEW, SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED):
        return await _deliver_one_signal(
            store, workspace, port, installation, sig, clock=air.clock, current=air.receipt_current, program=program,
        )
    if not store.signal_pending(sig["id"]):
        return
    if store.mode() != PlaybackMode.LIVE and sig["kind"] in LIVE_ONLY_SIGNALS:
        return
    now = float(air.clock())
    payload = json.loads(sig["payload_json"])
    wire = sig["kind"] == SignalKind.NEWSROOM_BRIEF and payload.get("source") == "wire"
    editorial = sig["kind"] == SignalKind.NEWSROOM_BRIEF and payload.get("source") == "editorial"
    if air.waiting_for_desk(sig, payload, now):
        store.defer_signal(sig["id"], now + 15)
        return
    current = air.signal_current(sig, payload, now)
    if current is None:
        store.hold_signal(sig, now, expired=False, outputs=air.wired_outputs)
        return
    if not current:
        if wire and store.edition_pending(payload["channel"], payload.get("items"), now):
            with store.transaction():
                store.fail_signal(sig["id"], now, terminal="superseded")
                notify_desk(air, payload["channel"], sig["id"], now, payload.get("items"))
            return
        with store.transaction():
            if (editorial and payload.get("reason") == "news_review"
                    and store.edition_pending(payload["channel"], payload.get("items"), now)):
                # If a desk was revoked between shows, do not carry an unread
                # assignment into the next shift as though it had been delivered.
                key = f"news_desk:{payload['channel']}"
                if store.get_meta(key) == sig["binding"]:
                    store.set_meta(key, "")
            if sig["kind"] == SignalKind.STANDBY_OFFER:
                # Match the air tick if recovery won the race at expiry.
                # A timed-out host yields the next invitation to a peer.
                store.expire_stale_standby_offers(payload["channel"], now)
                store.resolve_standby_offer(payload["offer_id"], StandbyState.CANCELLED,
                                            decline_reason="assignment_changed", now=now)
            store.fail_signal(sig["id"], now, terminal="superseded")
        return
    if sig["kind"] == SignalKind.BREAK_DUE and sig["reserved"] and payload.get("prepare_story"):
        ch = air.config.station.channel(payload["channel"])
        if not air.story_due(ch, payload["host"], now):
            # Keep the ordinary call. Only a never-sent hint can be withdrawn.
            del payload["prepare_story"]
            payload["tools"] = air.track_cue_tools(payload)
            sig = dict(sig, payload_json=json.dumps(payload, ensure_ascii=False))
    if sig["kind"] == SignalKind.SHIFT_PREPARE:
        # A slow receipt on the incoming return wire cannot hold the
        # opening cue behind it. The outcome after a timeout is unknown.
        remaining = payload["slot_start"] - air.clock()
        if remaining > 0:
            try:
                async with asyncio.timeout(remaining):
                    await _deliver_one_signal(
                        store, workspace, port, installation, sig, context=payload, clock=air.clock,
                        current=air.receipt_current, program=program,
                    )
                return
            except TimeoutError:
                pass
        store.fail_signal(sig["id"], air.clock(), terminal="preparation_expired")
        return
    # The native sender alone decides which fields may leave the station.
    await _deliver_one_signal(
        store, workspace, port, installation, sig, context=payload, clock=air.clock,
        current=air.receipt_current, program=program,
    )


async def signal_loop(air: AirEngine, workspace: Path | None, port: int | None, installation: str,
                      *, host_has_tools: asyncio.Event | None = None, program: str | Path | None = None):
    store = air.store
    if workspace is None or not port:
        return
    wake_event = asyncio.Event()
    store.register_signal_listener(wake_event.set)
    deliveries = _SignalDeliveries(wake_event)
    try:
        while True:
            if host_has_tools is not None:
                await host_has_tools.wait()
                if not host_has_tools.is_set():
                    continue
            wake_event.clear()
            try:
                deliveries.collect()
                sent = await pump_signals_once(store, workspace, port, installation, air=air,
                                               deliveries=deliveries, host_has_tools=host_has_tools, program=program)
                if sent > 0:
                    continue
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                LOG.warning("Patchbay signal loop error (%s)", type(exc).__name__)
                await asyncio.sleep(SIGNAL_POLL_SECONDS)
                continue
            try:
                await asyncio.wait_for(wake_event.wait(), timeout=SIGNAL_POLL_SECONDS)
            except TimeoutError:
                pass
    finally:
        store.unregister_signal_listener(wake_event.set)
        await deliveries.close()
