(** Who presents a channel. The timetable names a presenter, and a shift can put
    another in their stead or say that they let the programme go.
    [Radio_shifts_laws] decides, and never gives one presenter two channels at
    the same instant. *)

type t = {
  channel : Radio_station.Config.channel;
  on_air : Radio_station.Schedule.on_air;
  presenter : string option;
  shift : Radio_store_shifts.kept option;
      (** The shift that names them, or that says why nobody presents. Its
          status and note are those that the next {!tidy} would write. *)
}

val place : t -> Radio_shifts_laws.slot
(** What the timetable has there, as the laws ask for it. *)

val programme : Radio_station.Config.t -> string -> int -> Radio_shifts_laws.slot option
(** The programme of a channel at an instant. *)

val roster : Radio_station.Config.t -> string list
(** Named hosts, including programme and channel defaults. A person
    can occur more than once. Open hosting adds no named line. *)

val guests : Radio_station.Config.t -> string list
(** Named panelists, including those invited by individual programmes. *)

val is_host : Radio_station.Config.t -> string -> bool
(** Whether the station has them among its presenters. *)

val may : Radio_station.Config.t -> string -> bool
(** {!is_host}, or on the standby roster: whoever may hold a shift. *)

val now :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_station.Config.channel -> at:float -> (t, string) result

val on_duty : t -> host:string -> bool
(** The current presenter holds the microphone. A continuous channel
    may cross its hourly boundary before the next shift is recorded. *)

val microphone : t -> Radio_shifts_laws.microphone
(** Who has this place in the timetable, including the shift behind it. *)

val require_participant :
  Radio_station.Config.t -> by:string option -> (unit, Radio_store_command.trouble) result
(** Check the station roster before looking up any listener data. *)

val for_participant :
  Radio_store_database.t -> load:(unit -> (Radio_station.Config.t, string) result) -> by:string option ->
  (Radio_station.Config.t, Radio_store_command.trouble) result
(** Load the settings, include current channels and check the participant
    inside the transaction that is about to use them. *)

val require_authority :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_station.Config.channel ->
  by:string option -> at:float -> (unit, Radio_store_command.trouble) result
(** Whether this presenter may act for the channel. [None] is the authenticated
    station operator. Check both the other programmes and actual relief work
    still waiting or playing in the current occurrence. *)

val booking_key : Radio_store_shifts.kept -> (string, string) result
(** Key of a scheduled booking. A commitment can close without the
    microphone opening. Never attribute other programmes by time alone. *)

val position :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_station.Config.channel -> at:float ->
  string -> (Radio_shifts_laws.position, string) result
(** The same microphone, roster and outstanding cover as {!require_authority}.
    The playout needs this when a guest or newsreader is about to be heard. *)

val key : t -> (string option, string) result
(** The name of this programme for whatever is made for it. Another presenter or
    another booking is another programme. None between two programmes and on a
    closed channel. *)

(** {1 One presenter among the channels} *)

val channel_of :
  Radio_store_database.t -> Radio_station.Config.t -> string -> at:float ->
  (Radio_station.Config.channel option, string) result
(** The channel that they present. *)

val shift_of :
  Radio_store_database.t -> Radio_station.Config.t -> string -> at:float ->
  (Radio_store_shifts.kept option, string) result
(** The shift that they are on, unless the timetable took it away since. *)

val others : Radio_station.Config.t -> string -> Radio_station.Config.channel list
(** Enabled channels other than the one given. *)

val elsewhere :
  Radio_store_database.t -> Radio_station.Config.t -> channel:string -> at:float -> (string list, string) result
(** Everybody who presents another channel. *)

val occupied :
  Radio_store_database.t -> Radio_station.Config.t -> t -> at:float -> (string list, string) result
(** Presenters, guest voices, news readers and substitutes already in
    another programme. Ignore stale queue entries across a handover. *)

val in_the_way :
  Radio_store_database.t -> Radio_station.Config.t -> host:string -> channel:string -> start:int -> until:int ->
  (string option, string) result
(** Another channel that has them in these hours, by a shift or by the
    timetable. *)

(** {1 What a tick writes} *)

val tidy :
  Radio_store_database.writing -> Radio_station.Config.t -> was_on_air:string list -> now:float -> (unit, string) result
(** After the station was changed. The channels in [was_on_air] that are closed
    or gone leave the air. A shift ends when its programme is gone, or when its
    presenter is no longer one of the station's. *)

val enter :
  Radio_store_database.writing -> Radio_station.Config.t -> Radio_station.Config.channel -> now:float ->
  (t * string option, string) result
(** Ends the shifts of the channel that are over, lets its presenter in and
    notes which programme they are on the air with. Next to what {!now} says
    comes the presenter who is in: nobody while the records still have them on
    another channel. *)
