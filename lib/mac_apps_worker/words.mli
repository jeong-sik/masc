(** How a Keeper is told of what is on the screen. *)

open Mac_apps.Mac_port

(** {1 Comparing} *)

val composed : string -> string
(** With its letters whole. *)

val same_text : string -> string -> bool

val same_name : string -> string -> bool
(** But for capitals. *)

val contains : string -> string -> bool
(** The second is in the first, but for capitals. *)

(** {1 Telling} *)

val longest_name : int
(** Bytes of a name that a list shows, and some of a value. *)

val cut_at : int -> string -> string
(** At most so many bytes, with [" …"] in place of the rest. *)

val quoted : most:int -> string -> string
val name : string -> string
(** In quotation marks, and cut when it is long. *)

val called : ?number:int -> Tree.told -> string
(** Such as [[12] button "Save"]. *)

val state : Tree.told -> string
(** What it holds and how it stands: [ = "on", disabled]. *)

val known : ?number:int -> Tree.told -> string
(** All that tells it from another: [[12] button "Delete" in the row "Rye"]. *)

val which : ?number:int -> Tree.told -> string
(** The same, and what it holds only where a press or the lack of a name makes it
    matter: the same element is called the same a moment later. *)

val at : point -> string
val seconds : float -> string
val titled : window -> string
(** Such as [window 87 "Reminders"]. *)
