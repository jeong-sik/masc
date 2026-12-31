(** What an answer is made of, in the order that a Keeper reads it. *)

type picture = {
  png : string;
  window : Mac_apps.Mac_port.window;
  region : View.area;  (** What of the window it shows. *)
  width : int;  (** Of the picture, in pixels. *)
  height : int;
  step : int option;  (** The step that took it, counted from 0. *)
}

type t =
  | Lines of string list
  | Picture of picture
  | Left_out of picture  (** There was no room for it. *)
  | Same of picture  (** The window looks as in the last one, so this one is not sent. *)
  | Untaken of { window : Mac_apps.Mac_port.window; screen : Mac_apps.Mac_port.screen; why : string }

val caption : picture -> string
(** Which part of the window it is, and how large it is drawn. *)
