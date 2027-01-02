(** Where a run works. An app has one caret and one focus, and the screen has one
    front. So a run has the app to itself, and with [front] the screen, too. *)

open Mac_apps.Mac_port

module Make (Mac : S) : sig
  type turns
  (** Who has which app, and who has the screen. *)

  val turns : unit -> turns

  val until_a_run : turns -> unit
  (** Waits until one goes on. *)

  val look_at_their_hands : Looks.shared -> turns -> unit
  (** {!Hands.Make.look}, which is to be called again after each {!Hands.glance} while a
      run goes on. *)

  type t

  val during : Looks.shared -> Desk.Make(Mac).t -> turns -> front:bool -> longest:float -> (t -> 'a) -> 'a
  (** Waits until no other run has the screen, if it works in front. When it is
      over, each display shows its space again, and the window that somebody was in
      is in front, with the cursor where it was. Whoever has taken the screen back
      by then keeps it as it is. An app in which they can be typing a password stays in
      front. *)

  val behind_others : t -> (unit -> 'a) -> 'a
  (** What is done here can bring an app to the front, as when it shows an alert or
      opens a link, or a window of the run's app over the one that somebody works
      in. When they are in another window of that app, it can take the screen to
      another space. What was there comes back, unless the run has the screen or
      somebody at the Mac has gone there. macOS does not say who did it. An app of the
      run that has opened a window came up by itself, and any other one while nobody
      used the mouse or the keyboard. Keys alone do not take anybody to the app of the
      run, or to another window of it, shortly after the run has done something. While
      they only look on, another window of the app stays over theirs until the turn is
      over, or until they come back from another app. An app that another run has is left
      to that one, in front, too. *)

  val does : t -> (unit -> 'a) -> 'a
  (** What is done here is for the app, and what comes up in the next seconds can have
      come of it. What has done so at once gives way. *)

  val give_way : t -> unit
  (** The same before all of it is done, for what has come up by now. *)

  val look_again : t -> unit
  (** In the middle of what is done there, as if it were done in two parts: somebody can
      come to the app of the run meanwhile, or leave it. *)

  val take_turn : t -> int -> unit
  (** Waits until no other run is in the app with this pid. The one that it had
      is free then, and its keyboard is where somebody at the Mac had it. *)

  val work_in : t -> window -> (unit, string) result
  (** From now on in this window. An error when it has to come to the front for that and
      somebody has taken the screen back. *)

  val place : t -> window option
  (** The window, as it was when the run came there. *)

  val window : t -> (window, string) result
  (** The window as it is. *)

  val keep_it_listed : t -> window -> bool
  (** In another space macOS tells what is in one window of an app, the one that the app
      works in. This one is it again when another one has opened there. False when its app
      does not go back to it, as when it waits for an answer in the other one. *)

  val aim : t -> unchanged:int list -> (Aim.Make(Mac).t, string) result

  val note : t -> unit
  (** What is open now is not new to the run, in whatever space it is. Only the
      first time counts, and to have a turn does it, too. *)

  val is_new : t -> window -> bool
  (** It has opened since. *)

  val has_started : t -> int -> unit
  (** The app with this pid, which macOS starts for the run, or gives a file to. *)

  val keyboards_to_give_back : Looks.shared -> turns -> unit -> unit
  (** Of whoever is in the app of a run now, or has been there in its turn: theirs is on
      top of what has come of the run. Another app that a run has told that it is in front
      goes on in the window on top when somebody comes back to it. To be asked for before
      {!Ending.now}, which cuts the runs short, and called after it. *)

  val in_time : t -> (unit, string) result
  (** An error when its [longest] seconds are over. Those that it waits for its turns
      do not count. *)

  val look_after : Looks.shared -> turns -> unit
  (** Each app that a run has told that it is in front, and that no run is in now. When
      somebody has come there, the window that they see has the keyboard, and not the one
      of the run. An app that no run has used for a while is in the back again, for all it
      knows, and it is that window which comes up with it later. *)
end
