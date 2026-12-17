(** Runs the walk a patch cable starts at [walk:<id>.in.run], and sends its
    result out on the same patch's [out.answered], [out.blocked] or
    [out.failed] cables (RFC a-patch-cable-runs-a-named-keeper-walk §3.5).

    One event runs one walk once, whichever cables of the patch bring it: the
    receipt ({!Patch_walk_receipt}) is keyed by the patch, the walk and the
    event's id. The receipt is written before any model is called, with the
    text the walk is given. A walk with [memory = "digest"] is given its
    host's memory as it stood then ({!Keeper_patch_walk_memory}), and the
    receipt keeps which memory that was. A walk that names a reviewer is
    taken with it: the receipt keeps the reviewer's declaration, tools and
    memory too, and the walk's answer is reviewed before it is an answer
    (§3.7). The answer is stored, then the receipt settles with the cables
    the result goes out on, then the result is sent, then the receipt is
    closed. An answer that cannot be stored ends the walk failed.
    A cable that could not take the result is sent it again until the patch
    is edited; then it gets nothing. Every tool call is written to
    [calls.jsonl] in the folder of the receipt's answers
    ([<masc_dir>/patchbay/walk-answers/<key-hex>]) and to no Keeper's record.

    A walk a stopped server cut keeps its receipt: the same event finds it
    held, and the next start takes it up ({!recover}).

    @stability Evolving *)

(** The patches as one reading found them. *)
type reading = {
  patch : Patchbay_toml.patch_doc option;
      (** The enabled patch with the id asked for; [None] when none has it. *)
  send :
    cable_ids:string list ->
    happened_at:float ->
    outcome:string option ->
    Patchbay_signal.trigger_envelope ->
    ((string * Patch_walk_laws.send_result) list, string) result;
      (** Routes the walk's end through those cables of [patch] in one step
          ({!Patchbay_engine.step_walk_end}) and answers, for each cable, what
          became of it. The step goes by this reading: a patch saved since
          leads the result to no other receiver. [outcome] is the answer's
          text, for the Keepers the cables reach. [Error] when nothing can be
          said of any cable: every one is sent again. *)
}

(** How a result leaves. Reads the patches once; [Error] when they could not
    be read. *)
type exits = patch_id:string -> (reading, string) result

(** What a walk runs on. *)
type ground = {
  fork : (unit -> unit) -> unit;
      (** Runs the work on a fiber that outlives the routing pass. *)
  memory : keeper:string -> (Keeper_patch_walk_memory.t, string) result;
      (** What a walk hosted by [keeper] is given of its memory now. Asked
          only for a walk with [memory = "digest"], a reviewer included. *)
  run :
    patch_id:string ->
    Patchbay_walks.walk ->
    memory:Keeper_patch_walk_memory.t option ->
    reviewer:Keeper_patch_walk_run.reviewer option ->
    event:string ->
    record_tool_call:(Keeper_patch_walk_tools.call -> unit) ->
    Keeper_patch_walk_run.finished;
      (** The walk, and its review when it names a reviewer and answered
          ({!Keeper_patch_walk_run.run}). *)
}

val live_ground : config:Workspace.config -> (ground, string) result
(** The server's: its root switch, {!Keeper_patch_walk_memory.read}, and
    {!Keeper_patch_walk_run.run} with one pool for every walk of this
    process. [Error] when no server switch takes
    work. *)

val dispatch_run :
  ground:(unit -> (ground, string) result) ->
  config:Workspace.config ->
  exits:exits ->
  headline:string ->
  patch_id:string ->
  walk:Patchbay_walks.walk ->
  reviewer:Patchbay_walks.reviewer ->
  Patchbay_signal.trigger_envelope ->
  Patchbay_passage.outcome
(** Starts the walk one [Trigger_patch_walk] asks for. The walk is given
    [headline] and the records the event points at
    ({!Patchbay_fusion_brief.read}, which a deliberation is given too).
    [reviewer] is the walk that reviews its answers, as the trigger names
    it. The receipt fixes both: each one's declaration, tools and memory
    ({!Patch_walk_key.policy}).

    A walk that names a reviewer ends with [out.answered] only when its
    review passed the answer: the answer is stored with that pass and the
    receipt settles [Answered_reviewed]. A blocked draft, and a draft whose
    review failed, is stored nowhere.

    The answer is what became of the request, for the passage record:
    - [Delivered] with the receipt id: the receipt was written and the walk
      was handed to [ground]'s fiber.
    - [Already_held] with the receipt id: a receipt already named the event,
      so nothing was started. A result that receipt still owed is sent.
    - [Refused]: [ground] gave none, a record the event points at gave no
      text, the memory of the host or of the reviewer's host could not be
      read, or the receipt could not be read or written. No walk ran and no
      [out.failed] rings.
    - [Not_delivered No_pointer]: the event carries no pointer. [ground] is
      not asked. *)

val reviewed_answer :
  ground:(unit -> (ground, string) result) ->
  config:Workspace.config ->
  exits:exits ->
  patch_id:string ->
  walk:Patchbay_walks.walk ->
  reviewer:Patchbay_walks.reviewer ->
  event_id:string ->
  event:string ->
  (string, string) result
(** Runs [walk] on the text of [event] in the caller's fiber and gives the
    answer its review passed, for a caller that keeps its own record of the
    event and sends the answer itself: a Slack guest's message, which its
    guest inbox claims, answers and takes up after a restart (RFC
    a-patch-cable-runs-a-named-keeper-walk §3.9). No receipt is written and
    no answer is stored, so the same event given twice runs twice.

    [Error] says why there is no such answer, for the log. A walk that names
    no reviewer is one: its answer is never given. A blocked draft is not in
    the reason.

    A walk that was blocked, failed or raised also sends its end on the patch's
    [out.blocked] or [out.failed] cables, as the patch stands when the walk
    ends. That is tried once: an end a receiver could not take then is
    logged and lost. The event sent carries the same id for the same
    [event_id], so a receiver that took it from an earlier run finds it
    again. When no walk ran, because [ground] gave none or a memory could
    not be read, no cable rings.

    A walk cancelled with the caller's fiber has no end: what it raised, be it
    [Cancelled] or an exception of its own, is raised on and no cable rings.
    The caller then runs the event again.

    Each tool call is written to [calls.jsonl] as {!dispatch_run} writes it,
    in the folder the patch, the walk and [event_id] name. {!prune} removes
    that folder [retention_days] after it last changed. *)

val publish_owed :
  ground:(unit -> (ground, string) result) ->
  config:Workspace.config ->
  exits:exits ->
  unit
(** Settles and sends again each result this process knows a receipt still
    owes, and takes up each receipt {!recover} left listed. It reads no
    receipt when none is listed. *)

val recover :
  ground:(unit -> (ground, string) result) ->
  config:Workspace.config ->
  exits:exits ->
  unit
(** Takes up what a stopped server left, once at the start. A settled receipt
    sends its stored result again. A claimed one is decided by
    {!Patch_walk_restart.on_restart}:
    - its answer is stored: the receipt settles with it, as plain or as
      passed by its review, and no model is called;
    - no whole answer is stored: the walk runs again with the text the
      receipt keeps, and so does its review, since no draft is stored.
      When the patch is gone or disabled, has lost its operator authority,
      or declares the walk or its reviewer otherwise than when the walk was
      taken, no model is called and the walk ends failed ([walk_error]). A
      walk with [memory = "digest"] runs again only while its host's memory
      is what the receipt recorded, and a reviewer with one only while its
      host's is; once either memory has changed the walk ends failed the
      same way.

    A receipt that cannot be taken up yet, because the patches, the server
    switch, or the memory of the host or of the reviewer's host are not
    there, stays listed for {!publish_owed}. *)

val prune : config:Workspace.config -> retention_days:int -> unit
(** Removes the answers and call records of closed receipts past
    [retention_days] ({!Patch_walk_answer_prune.prune}). Receipts stay. *)
