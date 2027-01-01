(** The keyboard, and texts that go into a field as a whole. *)

open Mac_apps.Mac_port

module Make (Mac : S) : sig
  type run := Aim.Make(Mac).t

  val text : run -> string -> (Aim.done_, string) result
  (** Where the caret is. It is an error when nothing shows of the text. An app that says it
      has taken one as a whole can still put it in later, so its field gets keys only the
      next time. A visible field that accepts a whole insertion, including on a later retry
      by keys, has to show the text with its surroundings or report the changed value as
      a doubt. Moving the caret alone is insufficient. A field that hides its text has to
      show the expected number of letters. A reported selection must fit within the
      mask. For a same-length replacement the caret must be behind the inserted text. For a hidden field neither the success message nor the report of
      an interrupted sequence gives the number of letters typed or requested. *)

  val key : run -> Keys.t -> called:string -> times:int -> (Aim.done_, string) result
  (** Where the page is at rest, the item of the menu bar that shows a shortcut stands
      in for it. *)

  val fill : run -> int -> string -> (Aim.done_, string) result
  (** In place of all that the element with this number holds. Only type
      over a confirmed selection of the whole field. It is an error when the element holds
      what it did before, or nothing, or no longer tells it, and a doubt when it has made
      something else of the text. One that hides its text has to show as many letters, and
      that is a doubt, too. When it hides as many before, it is emptied first. As for
      {!text}, an interrupted sequence in a hidden field reports no counts. *)

  val password : Mac.element -> (string * (int * int)) option
  (** What a field that hides its text shows, and what is selected there. [None] when the next
      letter does not go to those that it has: one that is empty waits for a password, and so
      can one in which all is selected, as after a wrong one. [None], too, for another field,
      and when its app does not say so. *)
end
