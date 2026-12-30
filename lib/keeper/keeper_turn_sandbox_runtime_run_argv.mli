(** How the runtime spawns a process and reads its answer: the container
    spelling of a host path, the scrubbed
    environment and the descriptor accounting every spawn shares, the argv
    runners with split output, stdin and pipelines, and the runner of the build
    link requests.

    [Keeper_turn_sandbox_runtime] includes this module. *)

open Keeper_turn_sandbox_runtime_record

val container_path_of_host :
  t ->
  host_path:string -> (string, string) result

val sandbox_environment : unit -> string array

val run_argv_with_status :
  ?timeout_sec:float -> string list -> Unix.process_status * string

val output_for_status : stdout:string -> stderr:string -> string

val run_argv_with_status_split :
  ?timeout_sec:float ->
  ?on_stdout_chunk:(string -> unit) ->
  ?on_stderr_chunk:(string -> unit) ->
  ?output_capture:Process_output_capture.t ->
  string list -> Unix.process_status * string * string

val run_build_link_effects :
  ?timeout_sec:float -> string list list -> Unix.process_status

val run_argv_observed :
  ?timeout_sec:float ->
  ?on_stdout_chunk:(string -> unit) ->
  ?on_stderr_chunk:(string -> unit) ->
  ?output_capture:Process_output_capture.t ->
  ?stdin_content:string ->
  string list ->
  Process_eio.completion * string * string

val run_argv_pipeline_observed :
  ?timeout_sec:float ->
  ?on_stdout_chunk:(string -> unit) ->
  ?on_stderr_chunk:(string -> unit) ->
  first:Process_eio.pipeline_stage ->
  Process_eio.pipeline_stage list ->
  (Process_eio.completion * string * string, string) result
