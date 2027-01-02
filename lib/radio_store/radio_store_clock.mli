(** A station tick assembled in OCaml. The station holds its database
    transaction while a channel is read and the resulting action applied. *)

module Laws = Radio_clock_laws

include module type of struct include Radio_store_clock_context end

type 'a front = {
  id : string;
  private_question : bool;
  voice_ready : bool;
  item : 'a;
}

type 'a clip = { item : 'a; seconds : float }

type 'a available = {
  stage_audio : bool;
  outputs : string list;
      (** Actual output names from the station manifest. An empty list
          explicitly denotes a host with no reported lines, as in
          {!Radio_store_script.wired}. *)
  turn_running : bool;
  recording_request : (string * string) option;
  first : 'a front option;
  announced : 'a option;
  chime : 'a option;
  answer_by : float option;
  next_minute : float option;
  served : int option;
  timed : (Laws.occurrence * 'a) option;
  opening : 'a clip option;
  song : 'a clip option;
  news : 'a clip option;
  report : 'a clip option;
  part : 'a clip option;
  ambience : 'a option;
}

type 'a decision = private {
  world : Laws.world;
  served : int;
  deadline : float;
  reason : Laws.boundary;
  action : Laws.action;
  start : 'a option;
}

val inspect :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_station.Config.channel -> at:float ->
  (context, string) result
(** Read the presenter, programme key and playing row without entering
    a shift. Supply a channel from the given station, including its
    temporary channels, in the same transaction. The caller decides
    whether a disabled channel belongs in this operation. *)

val programme_end : context -> float option
(** A continuous channel has no programme boundary. *)

type broadcast = private {
  regime : Laws.regime;
  slot : Laws.slot;
  air : Laws.playing;
  stage_audio : bool;
  segment : string option;
  queue : string list;
}

val broadcast :
  Radio_store_stage.t -> Radio_station.Config.t -> channel:string -> at:float ->
  (broadcast, string) result
(** Observe the recorded programme, active segment, queue in playout order
    and multimedia stage in one station snapshot. The tick still checks
    eligibility and in-memory offers before deciding the next sound. *)

val read :
  Radio_store_database.writing -> Radio_station.Config.t -> channel:string -> at:float ->
  observe:(context -> ('a available, string) result) ->
  ('a decision, string) result
(** Supply the settings file's station and the tick's Unix time. Dynamic
    channels and timetables are read in this transaction. [observe] reads
    the same programme and time without mutating the station.
    The station's own records determine whether a panel question still
    holds the floor. It must have aired, the reply window must be open
    and the guest must still be available for this programme.

    A presenter script can reserve its pending request only in the
    editorial programme it was written for. The clock checks assignment
    and review lines at this cut. The first submission starts the hold.
    An approved draft awaiting audio leaves room for fill.

    [first] is the queue head after expiry and withdrawals, including a
    private question still awaiting its recording. Its id must be first
    in playout order. [None] requires an empty queue. An expired piece
    still in that channel also fails the read. The caller settles other
    eligibility checks before offering a head. The database supplies the
    link to the last completed recording. Use this same head for
    the opening and the following sound (radio RFC #60381, section 3.5).
    The shadow worker observes the queue before removal and cannot supply
    this input directly.
    The first id and the channel's playing row are read in this transaction.
    The station's material catalogue classifies a still active row.
    [recording_request] names the programme and request being recorded.
    [answer_by] and [next_minute] are absolute deadlines. [served] and the
    booked occurrence are identifiers in whole seconds. In a forecast at
    the projected end the preceding sound has already left the air.

    [start] is the exact offer for the chosen action, with no second lookup.
    It is absent on continue, stop or silence. An unavailable start fails the
    read so the caller cannot silently substitute a different sound. *)

val replay :
  Radio_store_stage.t -> Radio_station.Config.t -> channel:string -> at:float ->
  observe:(context -> stage_audio:bool -> ('a available, string) result) ->
  ('a decision, string) result
(** Evaluate the same decision as {!read} in a read transaction. [stage_audio]
    comes from the stage at [at]. Supply all other observations for this
    exact cut, including the settled front and any in-memory offers.
    This neither expires queued pieces nor applies the chosen start. *)
