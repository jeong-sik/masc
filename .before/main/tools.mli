(** The tools as a Keeper sees them. *)

type target = Number of int | Of_app of string  (** The window that this app has in front. *)

type part =
  | All
  | Element of { number : int; from : int  (** The byte of its text to begin at. *) }
  | Region of View.area
  | Menu of string list  (** What the menu bar has under this path. *)

type asked =
  | Windows of string option
  | Look of { at : target; part : part }
  | Run of { window : int option; front : bool; steps : Steps.t list }

type t = { name : string; says : string; takes : asked Argument_shape.t; only_looks : bool }

val look_name : string
val all : t list
