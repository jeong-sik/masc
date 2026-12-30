(** The stored result an Execute call names as its command's standard input. *)

type t =
  { content : string
  ; reference : Tool_output.artifact_ref
      (** The store's own reference to [content], which the Gate input carries. *)
  }

type refusal =
  | Missing
  | Unreadable of Tool_result.tool_failure_class * string
  | Too_large of { sha256 : Agent_core_sha256.t; actual : int; maximum : int }
(** Only a size refusal can suggest paging the same result. The bounded read
    stops at a prefix. The page reader still has to verify the full digest. *)

val read : base_path:string -> Agent_core_sha256.t option -> (t option, refusal) result
(** Read the whole result the call names. [Ok None] is a call that names none.
    Called on the caller's turn, so a result the store does not hold refuses
    the call before the Gate is asked and before a background run is accepted,
    and an approved call reads the bytes its approval named: the sha256 is part
    of the Gate input. *)
