(** Fields that may be shown to readers of a connector message. *)
val display_name : string -> string option
(** One file name. Never use a path or private URL as a display name. *)
