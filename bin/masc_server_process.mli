(** The server process of one workspace: takes the workspace, runs the server
    on it and ends with it. *)

(** What to do when another process holds the workspace. *)
type previous_owner =
  | Refuse_previous_owner
  | Wait_for_previous_owner

val initialize_served_identity : unit -> unit
(** Reads the identity this process reports and installs the dashboard that
    belongs to it. It hashes the executable and probes the repository, so it
    belongs to the process that serves. *)

val run
  :  ?schema_observation:Schema_observation.mode * string
  -> ?record_default:bool
  -> ?previous_owner:previous_owner
  -> prepare_identity:(unit -> (unit, string * int) result)
  -> host:string
  -> port:int
  -> base_path:string option
  -> accept_store_quarantine:bool
  -> unit
  -> unit
(** Serves until a signal ends the server. A refusal prints one line and exits
    the process.

    [prepare_identity] runs in the process that serves: the runtime events step
    before it may exec this binary again, and what is done before that step is
    done twice (#48156). Its error is the line to print and the exit code.

    [schema_observation] is the mode and the output directory of
    {!Masc_schema_observation_report.around}. [record_default] writes the
    workspace down as the default of later commands once the server answers;
    a workspace that was found from that record is not written again. *)
