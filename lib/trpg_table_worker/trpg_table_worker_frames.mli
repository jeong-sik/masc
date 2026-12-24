(** The table as frames: the screen after each line of its log.

    A line of the log is one write, kept whole or not at all, so no frame shows
    half of a write. A frame holds the dice that the log holds: a replay rolls
    nothing again.

    Frames belong to an edition. A worker names its reader anew each time it
    starts. Another campaign, or a log that no longer starts with the lines
    held, is another edition. A page keeps the frames of one edition only, so a
    screen never shows two logs as one. *)

type t

val create : Trpg_table.Flow.t -> reader:string -> t
(** Reads the table once. *)

val refresh : t -> unit
(** Reads what the table gained, and wakes whoever waits for it. A table that
    cannot be read is a problem that the page shows. *)

val served : t -> (string, string) Trpg_screen_laws.served
(** The edition of the last campaign, how many frames it has, and how many
    times the list of campaigns changed. *)

val await_change : t -> (string, string) Trpg_screen_laws.served -> unit
(** Waits until something else is served. *)

(** {1 Frames} *)

type page = { edition : string; total : int; shown : Yojson.Safe.t list }
type unserved = Unreadable of string | No_campaign of int

val page : t -> campaign:int option -> after:int -> most:int -> (page, unserved) result
(** Frames [after + 1] and on, [most] of them, of this campaign or of the last
    one. A campaign that ended is an edition of its own. *)

(** {1 Pictures} *)

type picture = Drawing | Drawn of Yojson.Safe.t | Refused of string | Not_asked | No_edition

val picture : t -> edition:string -> round:int -> (picture, unserved) result
(** What the picture of a round came to, by the lines read by now. A frame
    names the round and never the picture, which may come after the next
    scene. *)

(** {1 The campaigns} *)

val listing : t -> before:int option -> most:int -> (Yojson.Safe.t, unserved) result
(** The campaigns below number [before], or all of them, the last first, and
    what the page says of the one that opens next. *)
