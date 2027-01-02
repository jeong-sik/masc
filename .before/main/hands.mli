(** What somebody at the Mac does with the mouse and the keyboard. macOS does not say
    what comes of it. Whoever goes to another app or window presses something, or holds
    Command, Option or Control. *)

open Mac_apps.Mac_port

type t

type deed =
  | Went_somewhere  (** They have pressed something, or used a shortcut. *)
  | Wrote  (** The other keys alone. Return can open something, too. *)
  | Nothing

val create : unit -> t

val glance : float
(** So many seconds between two looks at the keys. *)

val half_second : float
(** macOS tells of a press or a key at the end of the half second that it was in, and
    gives the time at which that began. *)

module Make (Mac : S) : sig
  val look : t -> Clock.t -> unit
  (** Whether a key for a shortcut is held now. macOS says so only while it is, and what
      has come from afar only until this program sends something. *)

  val last_shortcut : t -> Clock.t -> float
  (** When a key for one was held, the last time so far. *)

  val are_writing : unit -> bool
  (** What they did last was with a key. *)

  val what_they_did :
    t -> Clock.t -> sure:bool -> since:float -> pressed_since:float -> last_shortcut:float option -> deed
  (** So far as macOS has told. To be [sure] it waits until that is all that they have
      done by now. A press before [pressed_since] does not count, and the keys of a
      shortcut after [last_shortcut] are for something else: they count as nothing. *)

  val have_pressed_since : Clock.t -> float -> bool
  (** So far as macOS has told. *)

  val are_far_away : t -> Clock.t -> since:float -> bool
  (** Whether somebody has pressed or typed something on another computer that shows this
      Mac. It can be any other program, too, so this is only to leave them alone. What
      macOS has not told so far is missing, as in {!have_pressed_since}. *)
end
