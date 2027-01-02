(** Decode one station observation without performing I/O or trusting any
    verdict in the log. The source is an archived [clock-shadow.jsonl]. *)

open Radio_clock_laws

type unavailable = Starting | Late | Exited | Other_names | Not_runnable
type answer = Recorded of action | Refused of string | Unanswered of unavailable
type observation = {
  request : Radio_clock_wire.request;
  observed : action;
  evidence : Radio_clock_laws.observation;
  answer : answer;
}

type event = Pair of observation | Between | Fault of string
type t = { at : float; channel : string; event : event }

val decode : string -> (t, string) result
(** [decode line] expects one JSON object with a valid channel, time and
    exactly one event. All nested objects reject duplicate and unknown keys.
    A refused or missing answer is its own event outcome, never a choice. *)

val unavailable_name : unavailable -> string
(** The station's wire spelling. *)
