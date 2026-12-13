(** The ordinary-memory projection of a Librarian journal row for formation
    replay. It keeps snapshot identities and typed attribution coordinates. *)

module Digest = Agent_core.Checkpoint_objects

type read_range = Through_line of int | Single_line of int

type action =
  | Direct
  | Read of
      { slot : string
      ; turn_log : Keeper_turn_log.Log_id.t
      ; range : read_range option
        (** [None] means the read did not reach a turn-log line. *)
      }
  | Make_room of string
  | Synthesize of string
  | Adopt
  | Skip
  | Checkpoint

type removal = Removed | Revised_into of string | Merged_into of string

type commit =
  { seq : int
  ; at : float
  ; basis : Digest.digest
  ; after : Digest.digest
  ; revision : int
  ; action : action
  ; added : Keeper_memory_os_types.fact list
  ; removed : (string * removal) list
  ; touched : string list
  ; sources : (string * int list) list
    (** Nonnegative offsets from the journal's ordinary sources. Replay
        checks their membership in [action]'s read range. *)
  }

type t = Started of { snapshot : Digest.digest; revision : int } | Committed of commit

val removal_of_effect : Librarian_effects.removal -> removal
(** Apply the same ordinary replacement projection to an archived detail. *)

val of_log : Librarian_log.line -> t
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, Keeper_memory_os_types.wire_error) result
