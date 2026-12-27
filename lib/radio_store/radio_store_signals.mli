(** What the station has to tell its presenters over Patchbay: each signal from
    the moment that it is wanted until its receipt. [Radio_signals_laws] says
    which one goes next and what a failure or a new request changes. *)

module Laws = Radio_signals_laws

type kept := Radio_store_signal.kept
type payload := Radio_store_signal.payload

(** {1 Requests} *)

(** [wakes] says that the sender has something new to look at. *)
type posted = { id : string; wakes : bool }

val post :
  Radio_store_database.writing -> binding:string -> Laws.kind -> payload -> key:string -> ?coalesce:string ->
  ?again:bool -> returns:(string -> string option) -> at:float -> unit -> (posted, string) result
(** [coalesce]: it takes the place of the waiting signals that have the same
    word. [again]: it may wait again after another took its place. [returns]
    gives the return line of an output. *)

val needed : Radio_store_database.t -> string -> (bool, string) result

val prepare_shift :
  ?interruptible:bool -> Radio_store_database.writing -> channel:string -> start:int -> until:int -> host:string -> payload ->
  returns:(string -> string option) -> at:float -> (posted option, string) result
(** Tells a presenter of the coming shift, unless that was done or is on its
    way. [interruptible] reserves a new preparation for a sender
    that can yield the line. A restored one keeps its prior evidence. *)

val once_for_host :
  Radio_store_database.writing -> binding:string -> host:string -> Laws.kind -> (unit -> (payload, string) result) ->
  key:string -> coalesce:string -> returns:(string -> string option) -> at:float -> (posted, string) result
(** Keep the receipt even if the presenter gained or lost their own
    microphone. Read the programme history only on the first post. *)

val call_in_voice :
  Radio_store_database.writing -> binding:string -> channel:string -> host:string -> payload -> key:string ->
  returns:(string -> string option) -> at:float -> (posted, string) result
(** Calls a presenter while somebody speaks. A presenter who got a line of their
    own, or lost it, since the first call is not called twice. *)

(** What became of an invitation to prepare. [Not_early]: there is none. *)
type opened = Not_early | Stays | Wakes

val open_invitation :
  Radio_store_database.writing -> guest:string -> key:string -> outputs:string list ->
  returns:(string -> string option) -> at:float -> (opened, string) result
(** Its question goes on the air. *)

(** {1 Sending} *)

val due :
  Radio_store_database.t -> busy:string list -> early:bool -> most:int -> now:float -> (kept list, string) result
(** What may be sent now, the most important first. [busy] lines have another
    signal on its way. [early] lets questions go before they are on the air. *)

val eligible : Radio_store_database.t -> string -> early:bool -> now:float -> (bool, string) result
(** Recheck one selected signal using the same clock, panel and
    playback rules as {!due}, in the transaction that will claim it. *)

val claim : Radio_store_database.writing -> kept -> (bool, string) result
(** Before an attempt. [false] when it was sent or stopped since it was read. *)

val delivered : Radio_store_database.writing -> string -> receipt:string -> at:float -> (bool, string) result
(** [false] when the receipt comes too late to count. *)

type failure =
  | Refused of string  (** MASC will not take it. *)
  | Lost of { reconnected : bool; never_left : int option }
      (** Nobody knows. [reconnected]: MASC came back meanwhile. [never_left]
          is for an attempt that did not reach MASC, and only when nobody could
          have the signal before it: the count of attempts until then. After an
          earlier attempt that may have arrived it is [None], or a guest is
          asked twice. *)

val failed : Radio_store_database.writing -> string -> failure -> at:float -> (unit, string) result

type interruption = Preempted | Expired

val interrupt : Radio_store_database.writing -> kept -> interruption -> (bool, string) result
(** Stop only the same pending preparation and prevent retry. A
    reservation may already have reached MASC. In that case keep
    accepting a definitive result. A preemption costs no attempt.
    [false] when the attempt changed or no longer waits. *)

val hold :
  Radio_store_database.writing -> string -> expired:bool -> outputs:string list ->
  returns:(string -> string option) -> at:float -> (bool, string) result
(** It cannot go yet. That is no attempt. [true] when it moved to the shared cue
    and the sender has something new to look at. *)

val put_off : Radio_store_database.writing -> string -> until:float -> (unit, string) result

val outputs_changed : Radio_store_database.writing -> outputs:string list -> now:float -> (unit, string) result
(** Looks at once at the invitations that waited for an output. *)

val masc_is_back : Radio_store_database.writing -> now:float -> (unit, string) result
(** Makes the calls that failed before at once. For a station that plays. *)

(** {1 Ends} *)

val presenter_speaks :
  Radio_store_database.writing -> channel:string -> host:string -> at:float -> (unit, string) result
(** Ends the calls for them, and the offers to the standby roster. *)

val withdraw : Radio_store_database.writing -> Laws.kind -> ask:string -> reason:string -> (unit, string) result

val call_back : Radio_store_database.writing -> coalesce:string -> at:float -> (unit, string) result
(** Those with this word are not sent any more. Each gets a receipt that says
    that it is superseded. *)

val withdraw_talk : Radio_store_database.writing -> channel:string -> reason:string -> (unit, string) result
(** Every question and every decision on a channel that a guest or a presenter
    was still to hear of. *)

(** {1 Questions} *)

val how_many_wait : Radio_store_database.t -> (int, string) result

val urgent : Radio_store_database.t -> line:string -> now:float -> (kept list, string) result
(** Those for which a preparation on its way has to leave the line. *)

val last_delivered : Radio_store_database.t -> binding:string -> coalesce:string -> (kept option, string) result

val cued : Radio_store_database.t -> string -> outputs:string list -> until:float -> (bool, string) result
(** Whether a cue to prepare came or can still come before an instant. *)

val watching : Radio_store_database.t -> string list -> ((kept * Laws.watch) list, string) result
(** The same receipt watch with the original line and assignment, inside
    the caller's snapshot. *)

val watched : Radio_store_database.t -> string list -> ((string * Laws.watch) list, string) result
(** Those of the signals whose right receipt may still come. *)
