(** The outcome of one add-on act, as the worker answers it and the host
    reads it.

    A worker answers an act with an object whose ["status"] is one of three
    names. The type comes from the extracted [Lane_action_laws], so an
    outcome added to the proof stops this library from building until it
    has a name. The host and the workers both use these functions, so the
    name a worker writes is the name the host reads. *)

type package_status = Lane_action_laws.package_status =
  | Package_confirmed
  | Package_failed_before_effect
  | Package_outcome_unknown

val all_of_package_status : package_status list

val status_name : package_status -> string

val status_json : package_status -> Yojson.Safe.t

val status_of_json : Yojson.Safe.t -> (package_status, string) result
(** Only one of the three names, as a JSON string, reads. Any other value
    is an error: the host never guesses an outcome. *)
