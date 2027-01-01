(** The keyboard, and texts that go into a field as a whole. *)

open Mac_apps.Mac_port

module Make (Mac : S) : sig
  type run := Aim.Make(Mac).t

  val text : run -> string -> (Aim.done_, string) result
  (** Where the caret is. It is an error when nothing shows of the text. An app that says it
      has taken one as a whole can still put it in later, so its field gets keys only the
      next time. A page that shows something other than the text with its surroundings is a
      doubt. *)

  val key : run -> Keys.t -> called:string -> times:int -> (Aim.done_, string) result
  (** Where the page is at rest, the item of the menu bar that shows a shortcut stands
      in for it. *)

  val fill : run -> int -> string -> (Aim.done_, string) result
  (** In place of all that the element with this number holds. Only type
      over a confirmed selection of the whole field. It is an error when the element holds
      what it did before, or nothing, or no longer tells it, and a doubt when it hides what
      it holds, or has made something else of the text. One that hides as many letters as
      the text has is emptied first. *)
end
