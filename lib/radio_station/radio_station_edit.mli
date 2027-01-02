(** Changes that a person makes to [station.toml] on a page. What they do not
    change stays as it is written, with the comments. A text that comes back is
    one that {!Radio_station_config.of_toml} takes. *)

type value = Flag of bool | Number of int | Text of string

val exact : int -> bool
(** Whether a page, which counts in JavaScript, can hold this number. *)

val settings : string -> ((string * value) list, string) result
(** What a page can show and change: the flags, whole numbers and texts that
    are right in the table [station]. A number that JavaScript would round is
    not among them. *)

val change : string -> (string * value) list -> (string, string) result
(** Gives {!settings} other values. Refuses one that is not there yet, a value of
    another kind, and the same setting twice. *)

val speaker : string -> string -> Radio_station_config.speech -> (string, string) result
(** How somebody speaks, by their name. *)

val speaker_section : string -> string -> bool
(** Whether the speaker has a separate table header in the original file. *)

(** {1 The people} *)

type role = Presenter | Guest | Reporter
(** Whose list of [participants] somebody is on: [hosts], [panelists] or
    [newsroom]. *)

val roles : role list
val role_key : role -> string
(** What a page calls it: [host], [panel] or [newsroom]. *)

val add_person : string -> string -> role list -> credit:string option -> (string, string) result
(** Put a Keeper behind the others on each of these lists, and say what
    listeners see as their name. A list that has the Keeper stays as it is. The
    next installation gives a new person their webhooks and cables. *)

(** {1 The timetable} *)

type said =
  | Start of int
  | End of int
  | About of Radio_station_config.about * string
  | Host of string
  | Panel of string list
(** One thing that [station.toml] says of a programme. *)

val unsaid : said list
(** Everything that can be said, empty. *)

val key : said -> string
(** What the file calls it. *)

val now : Radio_station_table.table -> said -> (said, string) result
(** The same thing as the programme's table has it: empty when it is left out. *)

val channels :
  string ->
  (Radio_station_config.t * (Radio_station_config.channel * Radio_station_table.table list) list, string) result
(** Each channel of this [station.toml] and the tables of its programmes, in the
    order of the file. *)

type edit =
  | Change of { channel : string; start_hour : int; values : said list }
  | Remove of { channel : string; start_hour : int }
  | Add of { channel : string; values : said list }
(** [start_hour] is when the programme starts in the file. *)

val programmes : string -> edit list -> (string, string) result
(** Make all these edits, each in the lines below its programme's own header. The
    station is asked about the result alone, so that programmes can change
    places. Removing a programme preserves the numbers of the other
    programmes, even when those numbers came from their positions.
    Additions cannot reuse numbers removed in the same edit. *)

type problem = Invalid of string | Private of string
(** Only [Invalid] is safe for an operator. It includes contention on
    the directory lock, distinguished from other filesystem errors. *)

val save :
  ?guard:(unit -> (unit, problem) result) ->
  Addon_records.Writes.t option -> string -> was:string -> string -> (unit, problem) result
(** Take the same nonblocking directory lock as the operator's voice editor.
    Check its identity, contents and permissions before staging and again
    immediately before rename. Re-read the published bytes after syncing
    the directory. Only a change writes a new, owner-only file.
    A [guard] checks another input to the edit, such as the voice
    mappings. Check it even for an unchanged file. Both editors
    observe publication from rename so a refusal after staging still
    proves that this edit did not replace the operator's file.
    This serializes cooperating writers. An independent editor that ignores
    the directory lock can still replace the file. *)
