(** The fields of one stored chat row, each read on its own.

    A reader answers [Error detail] for a value it cannot take and leaves the
    caller to report it. None of these fields decides whether the row is kept:
    a row whose [turn_ref] does not decode is still the message someone wrote.
    The fields that do decide are read in {!Keeper_chat_store_line_decode}. *)

open Keeper_chat_types

type t

val of_list : (string * Yojson.Safe.t) list -> t
(** The fields of one JSON object, by name. A name written twice is read as its
    first value, as [List.assoc_opt] reads it. *)

(** {1 A field by its JSON type} *)

val json : string -> t -> Yojson.Safe.t option

val text : string -> t -> string
(** [""] when the field is absent or not a string. *)

val nonblank : string -> t -> string option
(** The text of a field that is a string and is not only whitespace, as
    stored. *)

val float : string -> t -> float option

val optional : ('a -> ('b, 'e) result) -> 'a option -> ('b option, 'e) result
(** Reads the value when there is one. *)

(** {1 The fields of a row} *)

val audio : t -> (audio_clip option, string) result

val attachments : t -> attachment list option
(** An entry without an id, data or a known media type is left out: a made-up
    type would send the file to the model as something it is not. [None] when
    nothing is left. *)

val mentions : t -> (Keeper_identity.Keeper_id.t, string) result list
(** One answer for each entry, so that one bad mention does not lose the
    others. *)

val blocks : t -> (chat_block list option, string) result
val turn_ref : t -> (Ids.Turn_ref.t option, string) result

val failure_kind :
  role:Role.t option -> t -> (Keeper_request_failure.Failure_kind.t option, string) result
(** Only a [Request_failure] row has one. *)

val stream_lifecycle : t -> (stream_lifecycle_event list option, string) result

val approval_lifecycle : t -> (approval_lifecycle option, string) result
(** Refused when the phase and the artifact do not go together: a replay phase
    names the artifact of the call it replayed, and no other phase has one. *)
