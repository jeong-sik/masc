(** The mouse and the menus. A step says what it did, or why it did nothing
    more. *)

open Mac_apps.Mac_port

val longest_for_the_caret : float
(** So many seconds after a press an app can still say that it is where it was. *)

module Make (Mac : S) : sig
  type run := Aim.Make(Mac).t

  val is_pressed_by_its_app : front:bool -> Mac.element -> Steps.press -> bool
  (** It offers to do that, and then it does not matter where the element is. *)

  val press : run -> Aim.Make(Mac).spot -> Steps.press -> (Doubt.t option, string) result
  (** With the mouse, and says what is to doubt about it. *)

  val click : run -> Steps.place -> Steps.press -> (Aim.done_, string) result

  val drag : run -> Steps.place -> Steps.place -> modifier list -> (Aim.done_, string) result
  val hover : run -> Steps.place -> (Aim.done_, string) result
  (** Only in front: no app minds a pointer that rests on it in the back. *)

  val scroll : run -> Eye.Make(Mac).t -> Steps.place -> right:int -> down:int -> (Aim.done_, string) result

  val menu : run -> string list -> int option -> (Aim.done_, string) result
  (** Of the menu bar, or of the element with this number. *)

  val by_shortcut : run -> Keys.t -> (Aim.done_, string) result option
  (** Chooses the item of the menu bar that shows it. [None] only after a
      complete reading finds no such item. An uncertain choice stops the run. *)
end
