(** A cancelled execution leaves observations but no spend commit.
    Recover the raw suffix after this Keeper's last settlement. Rebuild
    each attempt with its original trace, turn and Task binding.

    Independent requests can be settled immediately. If any reading uses
    a conversation cursor, keep the entire suffix together. Publishing even
    one row would hide the others from a retry. The Owner must account for
    those readings and advance the cursor in the same commit, before the
    new execution's deltas are computed. Only that commit authorizes their
    publication. *)

type pending

type outcome =
  { scanned_rows : int
        (** Ledger rows inspected for raw readings and unacknowledged publications. *)
  ; settled_turns : int
  ; settled_readings : int
  ; unplaced_rows : int
        (** Raw rows after the newest resolved row that name no attempt or
            carry no observation to settle. *)
  ; undecodable : string list
        (** Why each raw row after the newest resolved row that does not
            decode -- as a cost row or as its observation -- was not settled,
            oldest first. *)
  ; pending : pending
        (** Readings that need the Owner's cursor before they can be published. *)
  ; unwritten_turns : int
        (** Settled turns with a resolved row that is not in the file. *)
  }

(** The Keeper's raw rows after its newest resolved row, oldest first, from
    rows given newest first. *)
val unsettled_rows : agent_name:string -> Yojson.Safe.t list -> Yojson.Safe.t list

(** Read the day files from [born_at]'s day to [observed_at]'s day newest
    first, until the last settlement and any outstanding committed rows
    are accounted for. [born_at] is when the Keeper was created. *)
val settle
  :  masc_root:string
  -> agent_name:string
  -> cursor:Keeper_usage_resolution.cursors
  -> born_at:float
  -> observed_at:float
  -> (outcome, Dated_jsonl.read_error) result

(** One execution's read of the ledger. A cancelled execution cannot
    hand its read back to the next one. *)
type settled_start

(** Reuse a completed read only when the preceding execution committed
    every reading and the Keeper has not been recreated. A failed read
    returns [None], never a certificate that the ledger was settled. *)
val settle_before_execution
  :  masc_root:string
  -> agent_name:string
  -> created_at:string
  -> cursor:Keeper_usage_resolution.cursors
  -> settled_start option

type recovery

val prepare :
  settled_start option ->
  cursor:Keeper_usage_resolution.cursors ->
  observed_at:float ->
  recovery
(** Fold each cancelled attempt before the live attempts, including counts
    from sessions the new execution never resumes. *)

val cursor : recovery -> Keeper_usage_resolution.cursors
val readings : recovery -> Keeper_turn_spend.resolved list
type publication

val stage :
  recovery ->
  agent_name:string ->
  cursor:Keeper_usage_resolution.cursors ->
  live:Keeper_turn_spend.resolved list ->
  Keeper_turn_spend_ledger.event list ->
  (Keeper_usage_resolution.cursors * publication, string) result
(** Stage the resolved rows with the Owner's final cursor. Only after
    the commit may the caller publish them. Rows the Owner already
    accounted for can be republished but never charged a second time. *)

val publish :
  masc_root:string -> publication -> (unit, Keeper_hooks_agent_core.append_failure) result

(** The execution that [settled_start] started committed its spend and every
    resolved row it wrote is in the file, so its Keeper's next execution in
    this process starts without reading the ledger. *)
val record_committed : settled_start -> unit
