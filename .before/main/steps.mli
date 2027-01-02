(** What a Keeper wants done, one step after the other. *)

open Mac_apps.Mac_port

type place = Element of int  (** By its number. *) | At of point  (** In coordinates of the window. *)

type press = { button : button; count : int; held : modifier list }

type t =
  | Open of { app : string; file : string option }
  | Click of { on : place; press : press }
  | Drag of { from : place; to_ : place; held : modifier list }
  | Hover of place
  | Scroll of { over : place; right : int; down : int }
  | Fill of { element : int; text : string }  (** That text is then all that it holds. *)
  | Type of string  (** Where the caret is. *)
  | Press of { key : Keys.t; called : string; times : int }
  | Menu of { path : string list; of_ : int option  (** The element whose menu it is, or the menu bar. *) }
  | Wait of float  (** In seconds. *)
  | Wait_for_quiet of { most : float }
  | Wait_for_text of { text : string; most : float }
  | Wait_for_window of { title : string option; most : float }
  | Picture of View.area option

val one : t Argument_shape.t
val region : View.area Argument_shape.t

val opens : t -> bool
(** It opens the window that the others go on in, and needs none before it. *)

val goes_elsewhere : t -> bool
(** Those after it can be in another window. *)

val elements : t -> int list
(** The numbers of those that it uses. *)

val kind : t -> string
(** The word that a call names it with. *)
