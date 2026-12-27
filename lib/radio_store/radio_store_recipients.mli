(** Recheck the recorded role and actual output immediately before
    delivery. Wait for a disconnected line. Retire a changed assignment. *)

type decision = Radio_recipients_laws.decision = Deliver | Wait | Retire

val together : decision -> decision -> decision

val active_assignment : Radio_store_presenters.t -> Radio_store_signal.kept -> bool
(** An on-air shift and its hours, or a continuous channel. *)

val presenter : Radio_store_clock.context -> Radio_store_signal.kept -> bool
(** A notice addressed to the current presenter and the same booking.
    For an unscheduled channel the programme key spans synthetic hours. *)

val return_to :
  Radio_store_signal.kept -> outputs:string list -> host:string -> (decision, string) result
(** Verify a presenter's recorded private return when present. The
    caller separately checks the notice's original role and recipient. *)

val guest :
  Radio_store_signal.kept -> outputs:string list -> guest:string -> started:bool -> early:bool ->
  (decision, string) result
(** [started] refers to the actual question. A preparation is private,
    even when the shared cue becomes available before its receipt. *)

val incoming :
  Radio_store_database.t -> Radio_store_clock.context -> Radio_store_signal.kept ->
  current:bool -> outputs:string list -> returns:(string -> string option) ->
  reserved:(string -> (bool, string) result) -> (decision, string) result
(** Check the immediate successor against the live timetable and both
    original wires. [reserved] includes commitments to an unanswered
    question and queued guest turns in this booth. Read those in the
    same transaction. No new booking is made. *)
