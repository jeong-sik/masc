(** What listeners ask a channel for, from the moment that they ask until a
    piece plays for it or a presenter settles it. [Radio_requests_laws] says
    what may still be done to one.

    A piece is the answer to a request only when the request names it. The
    Python station also looks in the scripts for pieces that an old worker
    queued without that; nothing here does. *)

module Laws = Radio_requests_laws

type kept = {
  id : string;
  request : Laws.request;
  listener : string;
  query : string;  (** What they wrote or the link that they gave. *)
  note : string;
  handled_by : string option;
  created_at : float;
  updated_at : float;
}

val state_to_string : Laws.state -> string
val state_of_string : string -> Laws.state option

(** {1 Questions}
    With [since] the start of the programme on the air. *)

val find : Radio_store_database.t -> string -> (kept option, string) result

val pending_count : Radio_store_database.t -> channel:string -> (int, string) result
(** All pending mail including older requests. No listener text is read. *)

val has_pending : Radio_store_database.t -> channel:string -> (bool, string) result
(** Includes requests whose reply is reserved but has not aired. *)

val pending_tracks : Radio_store_database.t -> channel:string -> (string list, string) result
(** All pending requests, even those already being answered. *)

val unanswered :
  Radio_store_database.t -> ?channel:string -> ?since:float -> unit -> (kept list, string) result
(** Those that still need somebody, in the order in which they came. *)

val hold_airtime : Radio_store_database.t -> channel:string -> ?since:float -> unit -> (bool, string) result

type priority = { pending : string list; recording : bool; holds : bool }

val priority :
  Radio_store_database.t -> channel:string -> since:int -> recording:string option -> (priority, string) result
(** One read for the channel clock. [since] is the inclusive lower bound
    in {!Radio_store_instant.parts}. A reply in the queue can still keep an
    older request. [recording] names the request being recorded right now. *)

val songs : Radio_store_database.t -> channel:string -> (string list, string) result
(** The songs that listeners still wait for, which nobody else should play. *)

val carried :
  Radio_store_database.t -> channel:string -> piece:string -> songs_only:bool -> (bool, string) result
(** Whether this piece answers a listener who still waits. *)

val inbox :
  Radio_store_database.t -> ?channel:string -> ?state:Laws.state -> ?since:float -> prepared:string list ->
  most:int -> unit -> (kept list, string) result
(** As a presenter reads them. Scripts under review answer the ones in
    [prepared]. *)

(** {1 A listener's own requests} *)

type submission
val submission : string -> (submission, string) result
(** The listener chooses a random 16-byte value before sending. The same
    attempt keeps it across pages. A separate request gets a new value. *)

type answer = Song | Speech

type progress =
  | Received
  | Declined
  | Answered
  | Waiting of answer
  | On_air of answer * float
  | Completed of answer * float * float
  | Interrupted of answer * float * float
  | Unknown

type receipt = { requested : string; received_at : float; progress : progress }

val follow :
  Radio_store_database.t -> channel:string -> submission list -> (receipt option list, string) result
(** One read in submission order. Only the linked piece gives airtime.
    A submission on another channel and a missing one both give [None].
    Does not read listener names, notes, script text or audio file names. *)

(** {1 Changes} *)

type added =
  | Added of kept
  | Repeated of kept
  | Submission_mismatch
  | Closed
  | Full  (** The channel has two hundred open ones. *)

val full_message : string
(** The reply to the person who asked, when {!add} returns [Full]. *)

val add :
  Radio_store_database.writing -> channel:string -> listener:string -> query:string -> note:string ->
  ?song:string -> ?submission:submission -> accepting:bool -> at:float -> unit -> (added, string) result
(** Read a previous receipt before considering a new admission. Only [Added]
    calls for a notification in the same transaction. *)

val claimable :
  Radio_store_database.t -> string -> channel:string -> ?song:string -> unit ->
  (kept, Radio_store_command.trouble) result
(** Like [check] before taking a reservation. Keep an ordinary refusal
    distinct from an unreadable request. *)

type lookup
(** A pending written request in the presenter's current programme. *)

val lookup :
  Radio_store_database.t -> channel:string -> presenter:string -> programme:string -> string ->
  (lookup, Radio_store_command.trouble) result
val query : lookup -> string

type choice
val offer : Radio_store_database.t -> Radio_store_tracks.kept -> (choice, string) result
val choice_id : choice -> string
(** Only a primary recording on a written request's page gets a choice. *)

val after_search :
  Radio_store_database.t -> lookup -> choice list ->
  (unit -> unit, Radio_store_command.trouble) result
(** Prepare an observation of just the primary recordings returned on this
    page. Run the callback only after the controller receives it. *)
val require_choice :
  Radio_store_database.t -> kept -> presenter:string -> programme:string -> choice_id:string option ->
  Radio_station.Track.t ->
  (unit, Radio_store_command.trouble) result
(** For a written request just read with {!claimable}, require the value the
    presenter returned with this recording. A search alone is insufficient. *)

val check :
  Radio_store_database.t -> string -> channel:string -> ?song:string -> unit -> (kept, string) result
(** Whether a piece with this song, or without one, may answer the request. *)

val attach : Radio_store_database.writing -> string -> Radio_store_piece.kept -> (unit, string) result
(** This piece of the queue answers the request, when {!check} allows it. *)

val settle :
  Radio_store_database.writing -> string -> Laws.settlement -> by:string -> at:float -> (bool, string) result
(** Ends a request without a piece. [false] when it ended in the same way
    before. *)

val aired : Radio_store_database.writing -> Radio_store_piece.kept -> at:float -> (unit, string) result
(** Ends the requests that this piece answers. It starts to play. *)

(** {1 The radio_request_reply tool} *)

type reply

val reply : Yojson.Safe.t -> (reply, Radio_store_command.trouble) result
(** [request_id] and a terminal [status]. Only a play that was already
    recorded by the station can be acknowledged as [played]. *)

val answer :
  Radio_store_database.t -> Radio_station.Config.t -> by:string option -> now:(unit -> float) ->
  mark_effect:(unit -> unit) -> reply -> (Yojson.Safe.t, Radio_store_command.trouble) result
(** Supply the station from its settings file and the authenticated presenter
    ([None] for the operator). Read live timetables, shifts, other commitments
    and the request under one write lock. [mark_effect] is called immediately
    before a change, never on refusal or a repeat of an earlier answer. *)

val invoke :
  Radio_store_database.t -> load:(unit -> (Radio_station.Config.t, string) result) ->
  by:string option -> now:(unit -> float) -> mark_effect:(unit -> unit) ->
  reply -> (Yojson.Safe.t, Radio_store_command.trouble) result
(** Like {!answer}, loading the settings only once the writer lock is held. *)
