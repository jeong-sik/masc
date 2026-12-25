(** Changes that a person makes to [station.toml] on a page. What they do not
    change stays as it is written, with the comments. A text that comes back is
    one that {!Radio_station_config.of_toml} takes. *)

type value = Flag of bool | Number of int | Text of string

val settings : string -> ((string * value) list, string) result
(** What a page can show and change: the flags, whole numbers and texts that
    are right in the table [station]. A number that JavaScript would round is
    not among them. *)

val change : string -> (string * value) list -> (string, string) result
(** Gives {!settings} other values. Refuses one that is not there yet, a value of
    another kind, and the same setting twice. *)

val speaker : string -> string -> Radio_station_config.speech -> (string, string) result
(** How somebody speaks, by their name. *)

val save : Addon_records.Writes.t option -> string -> was:string -> string -> (unit, string) result
(** Puts a text into the file at this path. Refused when the file does not hold
    [was] any more, so that nobody's change is lost. The file is then
    its owner's alone to read. *)
