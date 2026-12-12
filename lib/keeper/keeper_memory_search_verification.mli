(** File evidence returned by a current-memory search after source revalidation. *)

type t =
  { deferred : Keeper_memory_source_current.file_source list
  ; invalidated : Keeper_memory_source_current.observed_invalidation list
  }

type report =
  { fields : (string * Yojson.Safe.t) list
  ; removals : (string * Yojson.Safe.t) list
  ; artifacts : Tool_output.artifact_ref list
  }

val empty : report

val report :
  base_path:string -> keeper_name:string -> limit:int -> t ->
  report
(** [fields] includes any deferrals. [removals] retains only the effects
    of this call for a read that lost its writer before it could answer.
    Both refer to the same [artifacts]. Confirmed removals include the previous digest, path and reason, without
    a claim body. Up to the requested [limit] are shown inline. A longer
    receipt is published in full and its validated reference is retained by
    the tool execution. Publication failure leaves the count and inline rows
    available and tells the caller that the full receipt is unavailable. *)
