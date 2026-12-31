(** Starting the container or guest of a turn: the dispatch of a microvm start
    to its backend, the start of a Docker container (adopt a running one,
    restart a stopped one, or create it), and the entrypoints that start a
    runtime once and report a failure with the side that is at fault or as one
    message. Overlapping Docker starts in this process share the probe and
    result for their persistent name, across turn handles. Commands are
    submitted independently after the start.

    [Keeper_turn_sandbox_runtime] includes this module. *)

open Keeper_turn_sandbox_runtime_record
open Keeper_turn_sandbox_runtime_start_failure

val start_microvm_container :
  ?timeout_sec:float ->
  t ->
  (string,
   github_identity_preparation_error)
  result

type docker_removal =
  | In_use  (** A runtime of this process uses the container or is starting it. *)
  | Removed  (** The daemon no longer lists it. *)
  | Not_removed of string

val remove_docker_container_unless_used :
  timeout_sec:float ->
  container_name:string ->
  container_id:string ->
  docker_removal
(** Remove a persistent container that no runtime of this process uses. A
    start of the same name waits for the removal and then creates the
    container anew. *)

val start_container :
  ?timeout_sec:float ->
  t ->
  (string,
   github_identity_preparation_error)
  result

val ensure_started_with_cause :
  ?validate_running:bool ->
  ?timeout_sec:float ->
  t ->
  (string,
   github_identity_preparation_error)
  result

val ensure_started :
  ?validate_running:bool ->
  ?timeout_sec:float ->
  t -> (string, string) result
