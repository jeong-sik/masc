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
