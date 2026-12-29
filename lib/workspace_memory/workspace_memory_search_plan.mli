(** A Curator search is a request for evidence, never an assignment. Only
    the host supplies the original words, owner filter and source identities.
    Plans are scoped to one captured inventory and prompt generation. *)

type query = private
  { alternatives : string list
  ; per_query : int
  }

type t = query Workspace_memory_ledger.Fact_map.t

val input : (string * Workspace_memory_ledger.pending_fact) list -> Yojson.Safe.t
(** Only the new statements and their request-local ids. No source paths,
    ledger ids, Keeper names or previously classified text. *)

val output_schema : Yojson.Safe.t

val decode
  :  selected:(string * Workspace_memory_ledger.pending_fact) list
  -> Yojson.Safe.t
  -> (t, string) result
(** Exactly one plan per selected fact. Resolve by id, independent of answer
    order. Reject malformed terms and non-positive result counts. An explicit
    empty alternatives list still requests the original search. *)
