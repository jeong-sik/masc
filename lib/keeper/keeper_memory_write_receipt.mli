(** Shared wire contract for the writer, its repeat guard and a private read
    of a recorded operation. *)

module Key : sig
  val ok : string
  val error_kind : string
  val effect_disposition : string
  val detail : string
  val outcome : string
  val store : string
  val memory_id : string
  val identity_disposition : string
  val basis : string
  val superseded_memory_id : string
  val supersedes : string
  val unwritable : string
  val source_path : string
  val source_sha256 : string
  val missing_premise_ids : string
  val removed_memory_ids : string
  val support_invalidations : string
  val revision : string
  val recorded_at : string
  val rows_written : string
  val working_state_retained : string
  val what_committed : string
  val rechecked_replacement : string
end

val answer_of_output : string -> Yojson.Safe.t option

type disposition = Inserted | Reobserved

val disposition_name : disposition -> string
val persisted : string
val already_superseded : string
val already_held : string

type replacement = private
  { before : string
  ; after : string
  ; revision : int
  ; disposition : disposition
  ; invalidations : (string * string list) list
  ; summary_retained : bool option
  ; recorded_at : string option
  }

type outcome =
  | Committed of replacement
  | Unchanged
  | Refused
  | Unconfirmed

val replacement : succeeded:bool -> input:Yojson.Safe.t -> output:string -> outcome
(** Only for a settled write with complete inline output. A string input
    is a bounded preview. Never parse it as the original request. *)
