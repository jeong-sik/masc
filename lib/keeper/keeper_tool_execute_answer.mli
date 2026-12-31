(** What an Execute call answers once its command has been dispatched. *)

val execution_time_field : string
(** The member of an Execute payload that holds the milliseconds the call took.
    {!Keeper_execute_background} writes it into its start result under this
    name, as a finished Execute payload does. *)

val answer_of_output : string -> Yojson.Safe.t option
(** The answer of an Execute payload for the repeat guard: the payload without
    its execution time, which measures the call and changes on every run.
    [None] for output that is not a JSON object, such as a failure the tool
    bridge rewrote; the guard then hashes the whole output. *)

type ran =
  { base_path : string
  ; keeper_name : string
  ; started : Tool_timing.started
  ; elapsed_ms : int
  ; observed : Keeper_tool_execute_receipts.command_observation
        (** How far this dispatch got. *)
  ; shim_route : Keeper_tool_execute_receipts.shim_route
        (** Whether this dispatch's route runs through [masc-exec-shim]. *)
  ; receipts : Keeper_sandbox_remote.execution_observation list
        (** Every report of the call, an earlier Observe attempt's included. *)
  ; exit : Keeper_tool_execute_exit_report.t
        (** Read only when a result was observed: a failed transport also comes
            back as a Unix status, which is not the child's exit. *)
  ; redaction : Keeper_secret_redaction.t
  ; stdout : string  (** Redacted, as [stderr] and [output] are. *)
  ; stderr : string
  ; output : string  (** [stdout] followed by [stderr]. *)
  ; output_files : Process_output_capture.files option
        (** The streams as captured, not redacted. *)
  ; projection : Tool_output.model_projection
        (** The projection the result crosses on its way to the model. *)
  ; location : (string * Yojson.Safe.t) list
  ; conditions : (string * Yojson.Safe.t) list
  ; labels : (string * Yojson.Safe.t) list
  ; advice : (string * Yojson.Safe.t) list
        (** What the call should have been, for the model to read. *)
  }

val status : ran -> Yojson.Safe.t
(** The child's exit, or how far the request got when there is none. *)

val execution : ran -> Keeper_tool_execution.t
(** The call's result, with its output inline or stored.

    A process that ran and exited nonzero, or died to a signal, is an observed
    tool result the model reads and reacts to: the payload carries [ok:false],
    the exit status, and stderr exactly once, inside [output] or as
    [stderr_artifact] once the output is stored (masc#28983). Only a dispatch
    with no trustworthy result, and output that could not be preserved, are
    failures. *)
