(** The station companion's bulletin command. A supplied observation
    and a live HTTP response use the same parser and edition format. *)

type source = Weather | Traffic
type refusal
val reason : refusal -> string
(** Stable diagnostic code, never an address, source text or exception. *)

val read : source -> string -> (Yojson.Safe.t, refusal) result
val fetch :
  source -> Radio_outside_web.send -> now:(unit -> float) -> (Yojson.Safe.t, refusal) result
(** Use only the configured source. Ask for the receipt time after the
    entire response has arrived. *)
