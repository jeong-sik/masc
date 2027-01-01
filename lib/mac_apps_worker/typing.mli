(** The keyboard, and texts that go into a field as a whole. *)

open Mac_apps.Mac_port

module Make (Mac : S) : sig
  type run := Aim.Make(Mac).t

  val text : run -> string -> (Aim.done_, string) result
  (** Where the caret is. A web field must show the insertion with its
      surrounding text intact. Unconfirmed input carries a doubt and is
      never repeated automatically. *)

  val key : run -> Keys.t -> called:string -> times:int -> (Aim.done_, string) result
  (** Where the page is at rest, the item of the menu bar that shows a shortcut stands
      in for it. *)

  val fill : run -> int -> string -> (Aim.done_, string) result
  (** In place of all that the element with this number holds. Only type
      over a confirmed selection of the whole field. Distinguish hidden
      and unreadable results from a value the app reports back. *)
end
