(** The outcome of one add-on act, as the worker answers it and the host
    reads it.

    A worker answers an act with an object whose ["status"] is one of three
    names. The type comes from the extracted [Lane_action_laws], so an
    outcome added to the proof stops this library from building until it
    has a name. The host and the workers both use these functions, so the
    name a worker writes is the name the host reads. *)

(** A host receipt carries a [state], a worker answers with a [package_status]. *)
type state = Lane_action_laws.state =
  | Queued | Running | Confirmed | Failed_before_effect | Outcome_unknown

val state_name : state -> string
val state_of_json : Yojson.Safe.t -> (state, string) result

val unique : (string * 'a) list -> (unit, string) result
val canonical : Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** The host and the submitter match the same input, including object order
    and numerical values written either as integers or as integral floats. *)

type package_status = Lane_action_laws.package_status =
  | Package_confirmed
  | Package_failed_before_effect
  | Package_outcome_unknown

type transfer = Lane_action_laws.transfer =
  | Not_attempted
  | Started
  | Completed
(** Facts about one action's sends and writes. A write has completed
    only after every required sync. A read needs no transfer. *)

val worker_answer :
  transfer -> result:(Yojson.Safe.t, Yojson.Safe.t) result ->
  output:Yojson.Safe.t -> Yojson.Safe.t
(** Encode the worker's observations as a receipt using the extracted
    decision. [Ok] holds the requested result and [Error] the reason
    it could not be obtained. Both travel in the [result] field. *)

val all_of_package_status : package_status list

val status_name : package_status -> string

val status_json : package_status -> Yojson.Safe.t

val required_output_marker : string
(** An action input schema may name the Exact output it needs at the
    root. Only the host knows the installation's selected outputs. *)

val status_of_json : Yojson.Safe.t -> (package_status, string) result
(** Only one of the three names, as a JSON string, reads. Any other value
    is an error: the host never guesses an outcome. *)
