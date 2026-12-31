(** Pictures of windows, and whether one of them still moves. *)

open Mac_apps.Mac_port

type glimpse
(** A small grey picture of a window. *)

val changed : ?besides:View.area -> glimpse -> glimpse -> View.area option
(** Where the second one shows something else, in pixels of a glimpse. What is
    [besides] that does not count. *)

val movement : ?besides:View.area -> glimpse -> glimpse -> View.area option
(** The same but for the caret of a text, which blinks for as long as anyone looks. *)

type rest = { since : float; looks : glimpse }
(** Nothing has moved in a window from then on, and it looks like this. *)

type quiet =
  | Quiet of rest
  | Moving of { last : glimpse; where : View.area }
      (** Something still did when the time was over, there in a glimpse. *)
  | Unseen of string  (** macOS gives no picture. *)

val both : View.area -> View.area -> View.area
(** The smallest that holds the two. *)

val in_points : View.area -> frame
(** The same part of the window, which begins at 0,0. *)

module Make (Mac : S) : sig
  type t

  val create : unit -> t

  val sharpness : t -> int -> (float, string) result
  (** Of the window with this number: pixels in a point. *)

  val picture : t -> int -> frame -> width:int -> height:int -> (string, string) result
  (** PNG of a part of the window with this number. *)

  val glimpse : t -> window -> (glimpse, string) result

  val watch : t -> Clock.t -> ?rest:rest -> ?besides:View.area -> window -> still:float -> most:float -> quiet
  (** Looks until nothing has moved for so many seconds, or for [most] seconds. The
      time counts from [rest] on, if somebody has watched the window until now. What
      moves in [besides] does not count, nor does the caret of a text. *)

  val changes : t -> window -> (unit -> bool) option
  (** Whether the window looks different from now, each time that it is asked. A text
      that has gone on by a point is enough. [None] when macOS gives no picture. *)

  val keep : t -> window list -> unit
  (** These are all the windows there are. *)
end
