(** The table as a screen: lines of text, each in an ink, and the dice on
    them. The page that the worker serves draws them and rolls the dice; it
    lays out nothing by itself. *)

val columns : int

val lines : Trpg_state.t option -> Yojson.Safe.t list
(** The screen from its top line, or how to open a campaign when there is
    none. *)

val dice : Trpg_state.t -> Yojson.Safe.t list
(** Each die that the screen shows, with what came of its roll. *)

val picture_round : Trpg_state.t -> Yojson.Safe.t
(** The round whose picture the scene on the screen has. [null] in a campaign
    that draws none. *)

val layout : unit -> (string * Yojson.Safe.t) list
(** What the page has to know to draw the lines: how many columns a line has,
    which letters take two of them, and which letters it draws its own way. *)

(** {1 What the page says of the campaigns} *)

val label : Trpg_tally.t -> string
val opened_from : Trpg_tally.t -> Trpg_design.t option -> string option
(** The proposal that the campaign opened from, and why. *)

val next_designs : Trpg_flow.shown -> string list
(** The campaign that opens next, its proposals and the notes on them.
    Nothing when it opens from none and none is there. *)
