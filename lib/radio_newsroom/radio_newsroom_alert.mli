(** Payloads of the station's shared newsroom signal. Only the wire and the
    two editorial news notices belong to this desk. *)

val wire : string
val editorial : string
val review : string
val unavailable : string
val calendar : string

type microphone = { host : string; starts : int; ends : int; items : string list option }
type notice = Review of string list | Silence of string
type owner = Outside | Planning | Calendar | Reserve | Submission | Programme
type t = Other of owner | To_presenter of string * microphone | To_editor of string * string * notice

val read : Radio_store.Signal.kept -> (t, string) result
(** A malformed notice is neither another desk's letter nor an empty edition. *)
