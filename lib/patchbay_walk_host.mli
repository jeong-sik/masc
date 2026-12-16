(** Runs the walk a patch cable starts at [walk:<id>.in.run], and sends its
    result out on the same patch's [out.answered], [out.blocked] or
    [out.failed] cables (RFC a-patch-cable-runs-a-named-keeper-walk §3.5).

    One event runs one walk once, whichever cables of the patch bring it: the
    receipt ({!Patch_walk_receipt}) is keyed by the patch, the walk and the
    event's id. The receipt is written before any model is called, with the
    text the walk is given. The answer is stored, then the receipt settles
    with the cables the result goes out on, then the result is sent, then the
    receipt is closed. An answer that cannot be stored ends the walk failed.
    A cable that could not take the result is sent it again until the patch
    is edited; then it gets nothing. Every tool call is written to
    [calls.jsonl] in the folder of the receipt's answers
    ([<masc_dir>/patchbay/walk-answers/<key-hex>]) and to no Keeper's record.

    A walk a stopped server cut keeps its receipt, and the same event finds
    it held.

    @stability Evolving *)

(** How a result leaves. *)
type exits = {
  wiring : patch_id:string -> (Patchbay_toml.patch_doc option, string) result;
      (** The enabled patch as it stands now; [None] when no enabled patch has
          the id. [Error] when the patches could not be read. *)
  send :
    patch_id:string ->
    cable_ids:string list ->
    happened_at:float ->
    outcome:string option ->
    Patchbay_signal.trigger_envelope ->
    ((string * Patch_walk_laws.send_result) list, string) result;
      (** Routes the walk's end through the cables in one step
          ({!Patchbay_engine.step_walk_end}) and answers, for each cable, what
          became of it. [outcome] is the answer's text, for the Keepers the
          cables reach. [Error] when nothing can be said of any cable: every
          one is sent again. *)
}

(** What a walk runs on. *)
type ground = {
  fork : (unit -> unit) -> unit;
      (** Runs the work on a fiber that outlives the routing pass. *)
  run :
    patch_id:string ->
    Patchbay_walks.walk ->
    event:string ->
    record_tool_call:(Keeper_patch_walk_tools.call -> unit) ->
    (Keeper_patch_walk_run.finished, Keeper_patch_walk_run.error) result;
}

val live_ground : config:Workspace.config -> (ground, string) result
(** The server's: its root switch, and {!Keeper_patch_walk_run.run} with one
    pool for every walk of this process. [Error] when no server switch takes
    work. *)

val dispatch_run :
  ground:(unit -> (ground, string) result) ->
  config:Workspace.config ->
  exits:exits ->
  headline:string ->
  patch_id:string ->
  walk:Patchbay_walks.walk ->
  Patchbay_signal.trigger_envelope ->
  Patchbay_passage.outcome
(** Starts the walk one [Trigger_patch_walk] asks for. The walk is given
    [headline] and the records the event points at
    ({!Patchbay_fusion_brief.read}, which a deliberation is given too).

    The answer is what became of the request, for the passage record:
    - [Delivered] with the receipt id: the receipt was written and the walk
      was handed to [ground]'s fiber.
    - [Already_held] with the receipt id: a receipt already named the event,
      so nothing was started. A result that receipt still owed is sent.
    - [Refused]: [ground] gave none, a record the event points at gave no
      text, or the receipt could not be read or written. No walk ran and no
      [out.failed] rings.
    - [Not_delivered No_pointer]: the event carries no pointer. [ground] is
      not asked. *)

val publish_owed : config:Workspace.config -> exits:exits -> unit
(** Settles and sends again each result this process knows a receipt still
    owes. It reads no receipt when none is owed. *)
