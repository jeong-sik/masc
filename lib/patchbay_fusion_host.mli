(** Runs the deliberation a patch cable starts at
    [fusion:<preset>.in.deliberate], and publishes the [out.settled] or
    [out.degraded] it owes.

    One event starts one deliberation on one cable. The request id is a
    digest of the patch, the cable, the preset, the subject and the event's
    id ({!Patchbay_fusion_receipt}), and the receipt under that id is written
    before any model is called, so the same event arriving again starts
    nothing.

    The deliberation reads what the event points at
    ({!Patchbay_fusion_brief}) and runs the profile's panel and judge for no
    Keeper: it writes no Board post and is in no run registry. A patch that
    wires the profile's seats ({!Patchbay_fusion_wiring}) runs that wiring
    in place of the profile's own order. What it
    concluded is stored as evidence ({!Fusion_evidence_store}) under the
    request id, and the event it publishes carries one [fusion_run] pointer
    to that evidence.

    A run that a stopped server cut is not run again: {!recover} publishes
    [out.degraded] for it.

    @stability Evolving *)

(** Publishes the end of a deliberation to the enabled patches. [happened_at]
    is when the end was recorded, as the receipt holds it. [outcome] is what
    it concluded ({!Fusion_evidence_store.read_delivery_text}): the Keepers a
    cable tells of the end get it with the event. [Error] leaves the receipt
    owing the signal, and {!publish_owed} publishes it again. *)
type emit =
  happened_at:float ->
  outcome:string ->
  Patchbay_signal.trigger_envelope ->
  (unit, string) result

(** What a deliberation runs on. *)
type ground = {
  fork : (unit -> unit) -> unit;
      (** Runs the work on a fiber that outlives the routing pass. The
          server's starts it with none of the caller's fiber-local values, so
          a run that a Keeper's tool call caused is not a part of that call. *)
  compute :
    graph:Fusion_seat_graph.t option ->
    Patchbay_fusion_receipt.patchbay_fusion_invocation ->
    (Fusion_orchestrator.compute_outcome, Fusion_seat_graph.error) result;
      (** Runs the panel and judge. [graph] is the seats as the patch wires
          them, [None] for a patch that declares none. [Error] when the
          wiring cannot run, or the profile it needs is not in the policy. *)
}

val live_ground : config:Workspace.config -> (ground, string) result
(** The server's: its root switch and network, and the [fusion] policy as
    runtime.toml has it now. The run is posted to the switch's domain
    ({!Eio_context.root_post}). [Error] when no server switch takes work
    (none is set, or it is stopping), the network is not set, or the policy
    does not parse. *)

val dispatch_deliberate :
  ground:(unit -> (ground, string) result) ->
  config:Workspace.config ->
  emit:emit ->
  headline:string ->
  patch_id:string ->
  cable_id:string ->
  preset:Patchbay_first_class.slug ->
  graph:Fusion_seat_graph.t option ->
  Patchbay_signal.trigger_envelope ->
  Patchbay_passage.outcome
(** Starts the deliberation one [Trigger_fusion_deliberate] asks for.
    [headline] says in one sentence what happened; the prompt is that and
    the records the event points at. [graph] is the effect's.

    The answer is what became of the request, for the passage record:
    - [Delivered] with the request id: a receipt was written and the
      deliberation was handed to [ground]'s fiber. That fiber reads the
      records the event points at, runs the panel and judge, and publishes
      how it ended. A record that gave no text, a wiring that cannot run,
      or a read or a run that raised, ends it as degraded: [out.degraded] is
      published and the receipt is closed.
    - [Already_held] with the request id: a receipt already named the event,
      so nothing was started. A signal that receipt still owed is published.
    - [Refused]: [ground] gave none, or the event's receipt could not be read
      or written. A receipt of another event that cannot be read refuses
      nothing here.
    - [Not_delivered No_pointer]: the event carries no pointer. [ground] is
      not asked. *)

val recover : config:Workspace.config -> emit:emit -> unit
(** Publishes what the receipts of a stopped server still owe. A receipt
    whose run had not ended is closed as degraded, without calling a model.
    Only the first call for a workspace in this process that can read the
    receipt folder does this, and {!dispatch_deliberate} makes that call
    itself before its first receipt, so a run of this process is never taken
    for a cut one. While the folder cannot be read, each call tries again and
    a deliberation that comes then is refused. A receipt that cannot be read,
    or whose stored evidence cannot be read or does not agree with it, is
    logged and left as it is until the next start.

    A signal is published with what its run concluded, read from the stored
    evidence at the digest the receipt names. A listed signal whose outcome
    cannot be read when it is published stays owed, and {!publish_owed}
    reads it again.

    Every signal goes out one fiber at a time: a run's end, an event that
    names an end whose signal is still owed, this recovery and
    {!publish_owed} each read the receipt as it stands and publish only what
    it still owes. *)

val publish_owed : config:Workspace.config -> emit:emit -> unit
(** Publishes again each end this server knows a receipt still owes the
    signal of: one that failed, was cancelled, or is waiting for a patch to
    be read, and one a recovery listed and did not publish. A signal another
    fiber is publishing now is left to it. It reads no receipt when none is
    owed. *)
