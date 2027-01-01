(** Resolve a presenter's words, chosen recording and turn in the
    current programme, before synthesis and again in the writer. *)

type tool = Speak | Play
type request

val request : tool -> Yojson.Safe.t -> (request, Radio_store_command.trouble) result
val channel : request -> string option
val track : request -> Radio_station.Track.t option

type checks = {
  revision : string;
  needs_intro : bool;
  before : unit -> (Radio_store_piece.kept option * bool, string) result;
  (** Last actual sound on this channel and whether anything is queued. *)
  guest : string -> (bool, string) result;
  thread : string -> (bool, string) result;
  excerpt : string -> (bool, string) result;
}

type line = private {
  words : string;
  consent : bool;
  intention : Radio_speech_laws.turn;
  delivery : Radio_station.Config.delivery;
  request_choice_id : string option;
  (** Held through synthesis. Never copied to a script or aired. *)
  about : Radio_store_copy.presenter;
  reflection : Radio_store_copy.reflection option;
}

val copy : line -> Radio_store_copy.t
(** The exact introduction and its links, before and after synthesis. *)

type plan = private {
  channel : string;
  programme : string;
  actor : string option;
  speaker : string;
  listener : string option;
  selected : Radio_store_tracks.kept option;
  speech : line option;
}

type immediate
val planned : immediate -> plan
val use :
  immediate -> (Radio_store_database.writing -> Radio_store_clock.context -> plan ->
    ('a, Radio_store_command.trouble) result) -> ('a, Radio_store_command.trouble) result
(** Consume the turn once in its original writer. *)

type intake =
  | Preview of plan
  | Record of plan
  | Immediate of immediate
  | Filed of Yojson.Safe.t
  | Repeated of Yojson.Safe.t

val prepare :
  Radio_store_database.t -> Radio_store_clock.context -> checks:checks -> actor:string option ->
  request -> (plan, Radio_store_command.trouble) result
(** Read only. Provide the actor's visible guests, current threads
    and excerpt permissions from this same snapshot. *)

val confirm : plan -> plan -> (unit, Radio_store_command.trouble) result
(** Reject a changed speaker, file, earlier song or spoken line. *)

val receive :
  Radio_store_database.writing -> Radio_store_clock.context -> checks:checks -> actor:string option ->
  desk:(plan -> Radio_store_script_submission.desk) -> mark_effect:(unit -> unit) ->
  fits:(Yojson.Safe.t -> bool) -> recorded:plan option -> request ->
  (intake, Radio_store_command.trouble) result
(** Build [desk] for this exact speaker and requested delivery.
    Call with [None] before recording and the bound [Some plan] after
    synthesis. A new answer during recording can require review at the
    second call. [Record] requests synthesis outside the lock. Only
    [Immediate] can enter the queue in this writer, subject to the
    final file and airtime checks. [Preview] stages nothing. Only
    [Filed] asks to wake the sender after commit. *)
