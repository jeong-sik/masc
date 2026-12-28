(** The last assignment check, under the same lock as the reservation.
    Read the actual timetable, offers, requests and recorded answers.
    The callbacks project that channel at the same instant. *)

type decision = Radio_store_recipients.decision

val listener :
  Radio_store_database.t -> Radio_store_clock.context -> Radio_store_signal.kept ->
  outputs:string list -> (decision, string) result
(** One pending request suffices, even if a newer request was dismissed. *)

val booking :
  Radio_store_database.t -> Radio_store_clock.context -> Radio_store_signal.kept ->
  outputs:string list -> (decision, string) result
(** Resolve the shift at its start, before the invitation expires. *)

val cover :
  Radio_store_clock.context -> Radio_store_standby.kept ->
  busy:(string -> (bool, string) result) -> closing:(unit -> (bool, string) result) ->
  room:(unit -> (bool, string) result) -> (decision, string) result
(** Check a stored offer before showing it. Delivery also checks the
    identity of the recorded message and the route to its recipient. *)

val substitute :
  Radio_store_database.t -> Radio_store_clock.context -> Radio_store_signal.kept ->
  outputs:string list -> busy:(string -> (bool, string) result) ->
  closing:(unit -> (bool, string) result) -> room:(unit -> (bool, string) result) ->
  (decision, string) result
(** The original programme, one free substitute and room behind the full
    queue. [busy] includes open guest questions on other enabled channels.
    [closing] means the current presenter has signed off. *)

val cancel_offer :
  Radio_store_database.writing -> Radio_store_signal.kept -> at:float -> (unit, string) result
(** Retire a stale invitation in the same transaction as its notice.
    An offer which has already expired remains a timeout. *)

val panel :
  Radio_store_database.t -> Radio_store_clock.context -> Radio_store_signal.kept ->
  outputs:string list -> early:bool -> on_duty:(Radio_store_ask.kept -> (bool, string) result) ->
  fits:(Radio_store_piece.kept -> (bool, string) result) ->
  matches:(Radio_store_piece.kept -> (bool, string) result) -> (decision, string) result
(** [on_duty] checks the guest, the presenter's voice, the conversation
    and the time left to answer. A reply stays with the original presenter
    after the guest leaves. Even after the question airs, an answer
    cancelled before playback cannot be announced. A prepared decline
    can itself have withdrawn the question. *)
