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

(** {1 Programmes} *)

type said = About of Radio_station_config.about * string | Host of string | Panel of string list
(** One thing that [station.toml] says of a programme. *)

val unsaid : said list
(** Everything that can be said, empty. *)

val key : said -> string
(** What the file calls it. *)

val now : Radio_station_table.table -> said -> (said, string) result
(** The same thing as the programme's table has it: empty when it is left out. *)

val channels :
  string ->
  (Radio_station_config.t
   * (Radio_station_config.channel * (string * int) list * Radio_station_table.table list) list, string) result
(** Each channel of this [station.toml] with the place of its table, as
    {!Toml_line_editor.edit_entry_at} counts it, and the tables of its
    programmes in the order of the file. *)

val programme :
  string -> channel:string -> start_hour:int -> said list -> (string, string) result
(** Say something else about the programme of this channel that starts at this
    hour, in the lines below its own header. *)

val save : Addon_records.Writes.t option -> string -> was:string -> string -> (unit, string) result
(** Check the expected contents and permissions before staging and again
    immediately before rename. Only a change writes a new, owner-only file.
    As with the station itself, writers must serialize the final check and
    rename. An independent editor does not share that protocol. *)
