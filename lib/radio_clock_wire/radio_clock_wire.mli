(** One-line JSON wire for [masc-radio-decide].

    The radio worker builds one channel's [Radio_clock_laws.world] and sends
    it with the last occurrence that aired, as one JSON object per line. The
    answer is the action [Radio_clock_laws.clock] picks, also one line.

    A request names every field and nothing else. Lengths and seconds are
    whole numbers of seconds, never negative. A request that breaks either
    rule gets an error line, and the next line is read as usual. A reason
    quotes the line's keys and values with OCaml escapes, so every answer is
    printable ASCII.

    A line whose only key is ["song"] asks about a presenter's song instead
    (RFC §3.6). Its instants and lengths share one unit, which the worker
    picks. *)

type request = { served : int; world : Radio_clock_laws.world }

val names_line : string
(** The original interface for both channel decisions and song timing. *)

val song_names_line : string
(** The complete greeting for the station's song timing process. *)

val answer_song : string -> string
(** Calculate a song plan or return an error. A whole-channel request
    cannot produce a playout action through this interface. *)

val request_of_line : string -> (request, string) result
val request_json : request -> Yojson.Safe.t
(** The input to [masc-radio-decide], including explicit absences. *)

val action_name : Radio_clock_laws.action -> string
val boundary_name : Radio_clock_laws.boundary -> string
val regime_name : Radio_clock_laws.regime -> string
val slot_name : Radio_clock_laws.slot -> string
val playing_name : Radio_clock_laws.playing -> string
(** Use the live wire names also for observations of a station copy. *)

val choice : request -> Radio_clock_laws.action
(** What the model picks for the request. *)

type material_difference = {
  expected_material : Radio_clock_laws.material;
  observed_material : Radio_clock_laws.material;
}

val assess_with_material :
  request ->
  recorded:Radio_clock_laws.action ->
  observed:Radio_clock_laws.action ->
  evidence:Radio_clock_laws.observation ->
  (Radio_clock_laws.action, Radio_clock_laws.reason) Shadow_comparison_laws.outcome * material_difference option
(** An otherwise matching action may lack its required material. Only this
    discrepancy carries both the required and observed kinds of start. *)

val assess :
  request ->
  recorded:Radio_clock_laws.action ->
  observed:Radio_clock_laws.action ->
  evidence:Radio_clock_laws.observation ->
  (Radio_clock_laws.action, Radio_clock_laws.reason) Shadow_comparison_laws.outcome
(** Replay the model on the stored request before comparing the recorded
    choice to what aired. Only a reproducible difference invokes §6.1. *)

type song = {
  now : int;
  served : int;  (** The booked minute that aired last, 0 for none. *)
  intro : int;  (** The introduction that airs before the song, 0 for none. *)
  length : int;
  least : int;  (** A booked minute that leaves the song less does not end it. *)
  day : int;
  closing : int option;
  booked : int list;  (** Booked minutes with a clip to air, in any order. *)
}

type plan = {
  ends_at : int;  (** The end of the song if no clip airs before it. *)
  clip : int option;  (** The booked minute whose clip airs before the pair. *)
}

val plan : song -> plan

val answer : string -> string
(** [answer line] is the reply to one line: [{"action": name}] to a request,
    [{"plan": {"ends_at": n, "clip": n or null}}] to a song, or
    [{"error": reason}] when the line is neither. *)

module Input : sig
  (** Strictly decode objects shared by the live request and archived log.
      [fields] rejects unknown or repeated names. [read] requires a field
      and passes its qualified name to the value decoder. *)
  type fields = (string * Yojson.Safe.t) list
  type 'a decoder = string -> Yojson.Safe.t -> ('a, string) result

  val fields : string -> string list -> Yojson.Safe.t -> (fields, string) result
  val read : string -> string -> 'a decoder -> fields -> ('a, string) result
  val request_keys : string list
  val request : request decoder
  val action : Radio_clock_laws.action decoder
  val playing : Radio_clock_laws.playing decoder
  val flag : bool decoder
end
