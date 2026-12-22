(** One-line JSON wire for [masc-radio-decide].

    The radio worker builds one channel's [Radio_clock_laws.world] and sends
    it with the last occurrence that aired, as one JSON object per line. The
    answer is the action [Radio_clock_laws.clock] picks, also one line.

    A request names every field and nothing else. Lengths and seconds are
    whole numbers of seconds, never negative. A request that breaks either
    rule gets an error line, and the next line is read as usual. A reason
    quotes the line's keys and values with OCaml escapes, so every answer is
    printable ASCII. *)

type request = { served : int; world : Radio_clock_laws.world }

val names_line : string
(** The first line the program writes: every field and every name it
    reads or writes. The worker compares it with its own list and does not
    ask a program whose list differs. A model that decides differently
    under the same names passes this check. *)

val request_of_line : string -> (request, string) result

val action_name : Radio_clock_laws.action -> string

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

val answer : string -> string
(** [answer line] is the reply to one request line: [{"action": name}],
    or [{"error": reason}] when the line is not a request. *)

module Input : sig
  (** Strictly decode objects shared by the live request and shadow log.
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
