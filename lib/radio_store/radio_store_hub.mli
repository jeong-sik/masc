(** Sole owner of [broadcast.sqlite3]. No connection to the station's
    [radio.sqlite3] is taken while working in the vault. *)

type t
val open_ : state:string -> (t, string) result
val close : t -> unit

val has_audio : t -> channel:string -> at:float -> (bool, string) result
val remaining : t -> channel:string -> at:float -> (string list, string) result

type stop = { id : string; channel : string; at : float }
val end_cues : t -> stop list -> (unit, string) result
(** End exactly these cues or confirm they already ended by the requested
    time. A missing or mismatched cue fails the entire operation. *)
