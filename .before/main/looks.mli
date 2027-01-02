(** What a Keeper sees of the Mac: its windows, a window with the elements in it,
    a part of one, and its menus. *)

open Mac_apps.Mac_port

type shared = { limits : View.limits; clock : Clock.t; pages : Pages.t; ending : Ending.t; active : Active.t }
(** The same for every Keeper. *)

module Make (Mac : S) : sig
  (** {1 Windows} *)

  val the_window : number:int -> (window, string) result

  val window_of_app : string -> (window, string) result
  (** The first window of the app with this name, bundle id or path. *)

  val size : View.limits -> window -> string
  val window_line : View.limits -> window -> string

  (** {1 Elements} *)

  type numbered = { number : int; item : Mac.element Tree.item }

  val numbered : Desk.Make(Mac).t -> pid:int -> Mac.element Tree.item list -> numbered list
  val elements_of : shared -> window -> (Mac.element Tree.seen, string) result

  val read : shared -> Desk.Make(Mac).t -> window -> (Mac.element Tree.seen, string) result
  (** The same, for a Keeper that gets places in the window as it is. *)

  val told : Desk.Make(Mac).t -> View.t -> numbered list -> string list * int
  (** A line for each as long as there is room, and how many are left out. The
      Keeper then knows those with a line. *)

  val has_moved : Desk.Make(Mac).t -> View.t -> numbered -> bool
  (** The Keeper takes it to be where something else is by now. *)

  val tell_list : Desk.Make(Mac).t -> window -> numbered list -> unit
  (** All that is in the window. *)

  val further : shared -> window -> untold:int -> Mac.element Tree.seen -> string list
  (** What the list of this window does not have. *)

  val page_to_come : shared -> window -> Mac.element Tree.seen -> string option
  (** What a Keeper hears of a page that has told of nothing yet. *)

  val was_busy : shared -> window -> bool
  (** Its app took some time to answer. An app that has just opened something can be
      busy with it, and it is waited for, though not for ever. *)

  (** {1 Pictures} *)

  val whole_picture : shared -> Eye.Make(Mac).t -> ?step:int -> window -> (Part.picture, string) result
  val close_up : shared -> Eye.Make(Mac).t -> ?step:int -> window -> View.area -> (Part.picture, string) result

  val tell_size : shared -> Desk.Make(Mac).t -> window -> unit
  (** The Keeper gets places in the window as it is. *)

  val as_it_was : shared -> window -> Doubt.t option
  (** What is to doubt about a picture of this window. *)

  val shown : shared -> window -> (Part.picture, string) result -> Part.t list
  (** The picture of this window, or why there is none. *)

  (** {1 Answers} *)

  val permissions : unit -> string list
  (** What macOS does not let masc do, and who can change that. *)

  val overview : shared -> app:string option -> Part.t list
  val window : shared -> Eye.Make(Mac).t -> Desk.Make(Mac).t -> window -> Part.t list
  val region : shared -> Eye.Make(Mac).t -> Desk.Make(Mac).t -> window -> View.area -> (Part.t list, string) result

  val element :
    shared -> Eye.Make(Mac).t -> Desk.Make(Mac).t -> window -> int -> from:int -> read_on:(int -> string) ->
    (Part.t list, string) result
  (** The element with this number, all that is in it, and its text from this byte
      on. [read_on] says how to get what follows another byte. It is shown in the
      window that it is in, whichever one was asked for. *)

  val menu : window -> string list -> (Part.t list, string) result
  (** What the menu bar has under these titles. *)
end
