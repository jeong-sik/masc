(** Planning for the station's recordings. Build outside the playout
    transaction and check the result again before publication. *)

type t

val build : Radio_sounds_reel.t -> Radio_station.Config.t -> at:float -> (t option, string) result
(** After the first [Reel.refresh] attempt, read one resolved roster,
    one library and the measurements of its approved recordings. A failed
    load reports interrupted supply. [None] means a successful refresh
    found no station library. No cache repairs or database writes. *)

val current : t -> Radio_station.Config.t -> at:float -> (bool, string) result
(** Same local day, roster revision and library publication. The caller
    must also know the settings file is current. *)

val checked_at : t -> float
val editions : t -> (string * string) list
(** One alert identity per channel. Never a page cursor. *)

type reader = Operator | Member of string

val admitted : Radio_station.Config.t -> reader -> bool
(** The reader may inspect the editor and the monthly forecast. *)

val status :
  t -> Radio_station.Config.t -> at:float -> reader:reader -> channel:string ->
  ((string * Yojson.Safe.t) list, string) result
(** Only the operator and newsroom see the monthly summaries and
    month-specific editions. *)

val page :
  t -> Radio_station.Config.t -> at:float -> reader:reader -> channel:string -> month:string ->
  offset:int -> limit:int -> edition:string option -> (Yojson.Safe.t, Radio_store.Command.trouble) result
(** The first page does not require an edition. An explicitly supplied
    edition must match, even on the first page. *)
