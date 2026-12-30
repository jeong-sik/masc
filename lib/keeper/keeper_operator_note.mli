(** One sentence an operator puts into a keeper's next turn.

    An instruction that is true for one turn — "the openssl decision landed,
    task-195 can resume" — had no path that matched its lifetime. Board posts
    need a tool call to be read. Chat operations accumulate in the conversation.
    [Explicit_write] memory reaches the recall block and stays there until the
    librarian replaces it or an exact [Explicit_retract] commit removes it;
    using durable memory for a one-turn instruction is therefore the wrong
    lifetime. #26729 is that shape.

    {1 One turn, and the record stays}

    A note is rendered by the next turn that assembles, then stamped consumed.
    The file is not deleted: deleting it would make "delivered" and "never
    existed" the same observation, and the first question an operator asks is
    whether it went in. [Consumed] answers that.

    Writing a note replaces the previous one. This is not a queue — a queue
    accumulates, which is what the chat path already does and what one-turn
    lifetime exists to avoid. *)

type delivery = Shared_types.Operator_note.delivery =
  | Pending
  | Consumed of
      { at : float
      ; turn : int
      }

type note = Shared_types.Operator_note.t =
  { note_id : string option
  ; text : string
  ; created_at : float
  ; created_by : string
  ; delivery : delivery
  }

type write_error =
  | Unknown_keeper of string
  | Empty_text
  | Missing_author
  | Too_large of
      { bytes : int
      ; max_bytes : int
      }
  | Write_failed of string

val write_error_to_string : write_error -> string

(** Replace this keeper's pending note. Text above the byte cap is rejected
    rather than truncated: a truncated instruction is a different instruction,
    and the operator who wrote it would not know which one arrived. *)
val write :
  config:Workspace.config
  -> keeper:string
  -> text:string
  -> created_by:string
  -> (note, write_error) result

type read_error =
  | Read_unknown_keeper of string
  | No_note
  | Malformed of string
  | Unavailable

val read_error_to_string : read_error -> string

val read : config:Workspace.config -> keeper:string -> (note, read_error) result

(** No instruction is pending only if the record is absent or consumed.
    A damaged or inaccessible record stops assembly. *)
val pending : config:Workspace.config -> keeper:string -> (note option, read_error) result

type admission_error =
  | Read_failed of read_error
  | Assembly_mismatch
  | Already_consumed
  | Replaced
  | Invalid_turn
  | Stamp_unconfirmed

val admission_error_to_string : admission_error -> string

(** Admit the assembled request when its only operator note is the one
    rendered from the pending record, or when both are absent. Consume that
    record under the same lock as replacement. Call after input writers are
    recorded and before dispatch. An error forbids sending this assembly.
    A stamp records assembly, without claiming provider receipt. *)
val admit_request :
  config:Workspace.config
  -> keeper:string
  -> note:note option
  -> blocks:(Prompt_block_id.t * string) list
  -> absolute_turn:int
  -> (unit, admission_error) result

(** The rendered block text, or [None] for an empty note. *)
val render : note -> string option

val to_json : note -> Yojson.Safe.t
