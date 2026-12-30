(** Dashboard read model for autonomous keeper turns.

    The current {!Turn_record.t} owns the closed turn kind, keeper/agent
    identity, generation, and exact AGENT_CORE raw-trace run reference. This reader
    selects only [Autonomous] records and projects only that recorded run.
    Final text and typed execution steps come from the same exact raw trace;
    it never scans or concatenates provider runs. Tool steps carry a canonical
    execution id only when the declared execution ledger row matches the exact
    raw invocation occurrence.
    Ambiguous or missing evidence remains unlinked. *)

type turn =
  { turn_id : string
  ; started_at : float
  ; final_text : string option
  ; trace : Keeper_chat_blocks.trace_step list
  }

type snapshot
(** The existing retention-bounded recent TurnRecord rows, strictly decoded.
    A read handle does not register an append mutex or a Keeper store cache. *)

val read_snapshot_result :
  config:Workspace.config -> keeper_name:string -> (snapshot, string) result
(** Read the current bounded physical rows and all storage boundaries. *)
val snapshot_has_records : snapshot -> bool
val project_snapshot_result :
  config:Workspace.config -> keeper_name:string -> snapshot ->
  (turn list, string) result
(** The exact-run autonomous turns of a previously read snapshot, oldest first.
    A record with no exact run, a trace outside the Keeper's store, a missing
    or retired trace and a trace of another run are absent. A trace that cannot
    be inspected, read or parsed is an [Error], never a shorter history. *)
