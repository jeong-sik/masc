(** What a reader can compare about one current version of a shared
    World fact. Classification and source evidence remain separate
    from the World write path. *)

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

type sources =
  | Classified of Workspace_memory_ledger.t option
  | Resolved of Workspace_memory_ledger_view.view
(** Both inputs must already be filtered for this reader. The classified
    path reads only the requested proposers' ordinary stores after checking
    the current World version. A complete observed view can be reused. *)

val read
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> fact_id:string
  -> revision:int
  -> sources
  -> (comparison option, World_memory_db.error) result
(** A stale, absent or unauthorized World fact gives [None]. Failure to
    read the World database is an error. Missing classifications disclose
    no Keeper memory ID or reason. *)
