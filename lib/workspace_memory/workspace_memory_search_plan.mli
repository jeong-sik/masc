(** A Curator search is a request for evidence, never an assignment. Only
    the host supplies the original words, owner filter and source identities.
    Plans are scoped to one captured inventory and prompt generation. *)

type query = private
  { alternatives : string list
  ; per_query : int
  ; expansion_unavailable : bool
  }

type t = query Workspace_memory_ledger.Fact_map.t

val input : (string * Workspace_memory_ledger.pending_fact) list -> Yojson.Safe.t
(** New statements, request-local IDs and the shared search resource bounds.
    No source paths, ledger IDs, Keeper names or previously classified text. *)

val originals : Workspace_memory_ledger.pending_fact list -> t
(** If expansion failed, look up the stored words at the standard depth.
    This differs from the model choosing no alternatives. *)

val output_schema : Yojson.Safe.t

val decode
  :  selected:(string * Workspace_memory_ledger.pending_fact) list
  -> Yojson.Safe.t
  -> (t, string) result
(** Exactly one plan per selected fact. Resolve by id, independent of answer
    order. Reject malformed terms, non-positive result counts and plans above
    the host's shared-memory query or result limits before ranking. An explicit
    empty alternatives list still requests the original search. *)
