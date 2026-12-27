(** An invitation is for one break. A report that no substitute came
    must account for everyone who could have helped during the wait.
    Read the current line-up in the same transaction as the calls. *)

val line : Radio_station.Config.t -> outputs:string list -> string -> (string, string) result
(** The substitute's own microphone, their panel line or the shared cue.
    Use the same choice when rechecking the invitation for delivery. *)

val invite :
  Radio_store_database.writing -> Radio_station.Config.t -> Radio_store_presenters.t ->
  since:float -> at:float -> busy:string list -> outputs:string list ->
  returns:(string -> string option) -> (bool, string) result
(** After the clock has established room and a sufficiently long wait,
    reserve the first available substitute and post the invitation in the
    same transaction. [busy] includes presenters, guests and other commitments
    at the cut. Exclude unanswered invitations station-wide and offers on
    this channel since the later of the start of the wait and ten minutes
    ago. The result asks the sender to wake after commit. *)

val remember :
  Radio_store_database.writing -> Radio_station.Config.t -> channel:string -> since:float ->
  (unit, string) result
(** Save the regular assignments of the other channels with a new call.
    Never replace that evidence when restoring the same wait. *)

val outcome :
  Radio_store_database.t -> Radio_station.Config.t -> channel:Radio_station.Config.channel ->
  primary:string -> programme:string -> since:float -> reminder:string -> boundary:float ->
  (Radio_shifts_laws.relief, string) result
(** Use the reminder receipt, the replies known by [boundary] and
    who held another microphone continuously through handover. Recheck
    before delivery using the same boundary. *)
