(** What a reader can compare about one current version of a shared
    World fact. The Keeper stores are read by the caller's ledger view,
    separately from the World write and classification path. *)

type proposer =
  { keeper_id : string
  ; complete : bool
  ; members : Workspace_memory_ledger_view.fact_row list
  }
(** [complete] is about membership in the visible ledger, not whether
    the Keeper stores still hold the original statements. *)

type comparison =
  { fact_id : string
  ; revision : int
  ; common_claim : string option
  ; proposers : proposer list
  }

val read
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> fact_id:string
  -> revision:int
  -> Workspace_memory_ledger_view.view
  -> (comparison option, World_memory_db.error) result
(** Use the caller's [Workspace_memory_ledger_view.for_reader] result.
    A stale, absent or unauthorized World fact gives [None]. Failure to
    read the World database is an error. Missing classifications disclose
    no Keeper memory ID or reason. *)
