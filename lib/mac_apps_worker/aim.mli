(** What a step is aimed at: an element by its number, or a place in the window.
    Before anything goes there it is looked at again, because the app may have
    moved on since the Keeper saw it. *)

open Mac_apps.Mac_port

type landing = { window : int; at : point;  (** In coordinates of that window. *) on : Tree.told option }

(** What a step has come to, where there is more to say than that it is done. *)
type outcome =
  | Landed of landing  (** Where the pointer was, or where the element is that was used without one. *)
  | Goes_on_in of window
  | Part_opened  (** A sheet or a popover, which its window shows. *)
  | Rests_after of float  (** Nothing moves after so many seconds. *)

type done_ = { said : string;  (** For the Keeper. *) doubt : Doubt.t option; outcome : outcome option }

val moment : float
(** What an app wants between two events, in seconds. *)

val longest_slide : float
(** From one space to another. *)

val not_told : int -> string
(** Why an element with this number cannot be used: the Keeper has not read of it. *)

module Make (Mac : S) : sig
  type goal =
    | In_field of Mac.element
    | At_place of point
        (** A field can be there of which the app has not told, or something lies over the one
            that is, and can have the press. *)

  type caret = { goal : goal; before : Mac.element option }
  (** What was pressed or filled in, and what had the keyboard before that. *)

  type t = {
    desk : Desk.Make(Mac).t;  (** What the Keeper knew before the run. *)
    limits : View.limits;
    clock : Clock.t;
    ending : Ending.t;
    active : Active.t;
    pages : Pages.t;
    front : bool;  (** As if by hand, with the app in front. *)
    unchanged : int list;  (** Those of the run that {!is_unchanged} was true of before it did anything. *)
    pid : int;
    window : int;
    touched : (int, unit) Hashtbl.t;
        (** The elements that the run has used. They can have another name since. *)
    missing : caret option ref;
        (** The caret that did not come with the last press, or to the last field of a page
            that was filled in. *)
    pressed : Mac.element option ref;  (** The last field to which it did come. *)
    in_time : unit -> (unit, string) result;  (** An error says that nothing more begins in this run. *)
  }

  val app : t -> Mac.element
  val current : t -> (window, string) result
  val until : t -> most:float -> (unit -> bool) -> bool

  val shows : t -> Mac.element -> most:float -> (unit -> bool) -> bool
  (** The same for something that this element tells of. In a page at rest it does so
      only when somebody asks for it. *)

  val try_to_write : Mac.element -> string -> Mac.element value -> unit
  (** What macOS makes of it shows in what is read next. *)

  val try_to : Mac.element -> string -> unit
  (** The same for an action. *)

  val call_to_the_front : int -> (unit, trouble) result
  (** The app with this pid. It comes a moment later, in the space that shows if it
      has a window there. macOS lets this go by while a field for a password has the
      keyboard in the app in front. *)

  val bring_to_front : ?itself:Mac.element -> t -> (unit, string) result
  (** The app, and the space that the window is in. [itself] is the window, for one
      that macOS need not list. A closed window or a transition that has
      not reached its Space cannot confirm arrival. *)

  val still_in_front : t -> (unit, string) result

  val attend : t -> window -> Doubt.t option
  (** The app takes what comes to this window as it does in front, and the window
      has its keyboard. What is to doubt when the app does not say so. *)

  val focused : t -> Mac.element option
  (** What has the keyboard in the app, if it says. *)

  val says_that_it_has_it : Mac.element -> bool
  (** The element itself does. In the back its app can say so a moment later. *)

  val has_the_keyboard : t -> Mac.element -> bool

  val is_in_the_text_with_the_keyboard : t -> Mac.element -> bool
  (** The caret can be in any other part of that text. *)

  val give_the_keyboard : ?press:(unit -> bool) -> t -> Mac.element -> unit
  (** A field of this app, which stays where it is. Whether the field took it shows in
      what is read next, and below a sheet it does not. [press] presses the field, if it
      may, and says whether it did. *)

  val has_moved : t -> caret -> bool
  (** Something has the keyboard that did not have it then. *)

  val is_missing : t -> caret -> bool
  (** The caret stands where it was before that. It can also have gone to
      something that a press has opened, and the field can be gone itself, as
      an item of a list that closes when one is chosen. *)

  val shows_caret : t -> caret -> most:float -> (unit -> bool) -> bool
  (** Waits so long at most until this holds. A page at rest tells of the caret when
      it is asked. *)

  val takes_keys : t -> window -> window
  (** This window of the run, or the sheet or the popover of it that has the
      keyboard. *)

  val is_unchanged : Desk.Make(Mac).t -> int -> bool
  (** It has a name, or holds what the Keeper was told. A step can change that for
      another one, so this is asked before the first of them. *)

  val usable : t -> int -> (Mac.element Tree.item, string) result
  (** The element with this number, if it is still what the Keeper was told and
      the app has not disabled it. An omitted AXEnabled can mean the view
      does not offer this property. It cannot clear a disabled state. A
      read error or a malformed answer also prevents the action. *)

  val into_view : t -> Mac.element Tree.item -> (Mac.element Tree.item, string) result
  (** After scrolling, check the target and its enabled state again
      before sending input. *)

  type unread = {
    why : string;
    takes_it : bool;  (** It takes what comes to this place, and what is meant gets nothing. *)
  }
  (** Something that the app has not told of can be there, too. *)

  type spot = {
    window : window;  (** The one that gets the events: a sheet has its own. *)
    shown_in : int;  (** The number of the one whose picture shows it. *)
    on_screen : point;
    there : Mac.element option;  (** What of the window is at this place. *)
    under : Mac.element Tree.item option;  (** The same, or what gives it its name. *)
    unread : unread option;
    may_be_a_field : bool;
        (** A field is at this place, or can be, and nobody says whether it gets the press. *)
  }

  val at_item : t -> Mac.element Tree.item -> (spot, string) result
  (** Its middle, for a press. It scrolls into view if it has to. An error when something
      else of its window stays over it there. *)

  val at_coordinates : t -> point -> (spot, string) result

  val spot : t -> Steps.place -> (spot, string) result
  (** For a wheel, or a pointer that presses nothing. What a page at rest says of the place
      is enough for them. *)

  val both : t -> Steps.place -> Steps.place -> (spot * spot, string) result
  (** For a press that ends at the other one. Both are in view at the same time. *)

  val reachable : t -> spot -> (unit, string) result
  (** In front nothing else lies over it. In the back an event names its window. *)

  val known : t -> spot -> (unit, string) result
  (** An error when something [unread] can take it. *)

  val towards : t -> window -> towards

  val own_window : Mac.element -> otherwise:window -> window
  (** A sheet and a popover are windows of their own, and so is a palette. *)

  val landing : t -> Mac.element Tree.item -> outcome option
  (** Where an element is that was used without a pointer. *)

  val done_at : t -> spot -> string -> done_
end
