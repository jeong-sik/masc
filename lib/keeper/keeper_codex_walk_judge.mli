(** The server's judgement of a Codex candidate for a walk
    (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.4).

    A walk runs on a Codex runtime only when the executable and the model
    that would carry it met every condition of
    {!Runtime_codex_asks_first.admit} in a measuring run
    ({!Codex_asks_first_measure}). The server measures a candidate the first
    time it is asked about and keeps what the run saw while the process
    lives and the executable's file stays the same. No model is called: the
    run drives the executable against stand-ins on loopback, on a made-up
    account, in directories of its own that it removes. *)

(** Why a candidate carries no walk. *)
type not_admitted =
  | No_model
  (** The runtime declares no model. Codex would then drive the model its
      account chooses, and a measurement could not say which one it saw. *)
  | Executable_not_found of string
  (** The command resolves to no file, or the file could not be read; the
      text names the command and why. *)
  | Not_measured of string
  (** The measurement could not be set up, or the measuring run failed; the
      text says why. A candidate that was not measured is not judged at
      all. *)
  | No_recorded_exec_globals
  (** The candidate was measured, and the ground records no global names of
      [exec] to judge it with: no runtime configuration is published. *)
  | Refused of Runtime_codex_asks_first.refusal list
  (** The measuring run broke these conditions. *)

val not_admitted_to_string : not_admitted -> string

(** Where a judgement gets the two things the server keeps outside this
    module. *)
type ground =
  { locate : Runtime_codex_walk_program.t -> (string, string) result
  (** The walk hook program and the probe program, by an absolute path. Each
      is looked for once in a measurement. *)
  ; recorded_exec_globals : unit -> string list option
  (** The global names of [exec] recorded for the installed Codex, read at
      every judgement; [None] when there is no record to read. *)
  }

val server_ground : ground
(** The programs beside the running [masc] executable
    ({!Runtime_codex_walk_program.locate}) and the names
    [[codex_walks]] [exec_globals] records in the published runtime
    configuration ({!Runtime.codex_walk_exec_globals}). *)

val judge_on
  :  ground
  -> command:string
  -> model:string option
  -> (Runtime_codex_asks_first.admitted, not_admitted) result
(** The judgement of the Codex executable [command] resolves to, driving
    [model]. [command] is resolved as the client resolves it when it starts a
    turn ({!Runtime_official_cli_install.spawn_path}, then the real path),
    and the candidate is that file as it is now: its real path, device,
    inode, size, modification time and status-change time. A file that
    changed is another candidate and is measured again.

    The first call for a candidate starts its measurement, a fiber of the
    server's root switch, and waits for it; a call that arrives meanwhile
    waits for the same run. What the measuring run returned is kept, a run
    that failed included: such a candidate carries no walk while the process
    lives, and is not measured at every call. A run that failed while it
    prepared one of its turns, before Codex started in it, is kept the same
    way: the run does not tell the two apart. A measurement this module
    could not set up (a program not found, a directory, the desk or the
    made-up account not made) never entered the run and keeps nothing, nor
    does one that was cancelled; the next call measures again.
    The conditions are judged at every call against the names the ground
    records then, so a change of that list needs no new measurement.

    Called from a fiber, on any domain. Without the server's root switch and
    Eio environment ({!Eio_context}) nothing is measured or kept and the
    answer is [Not_measured]. *)

val judge
  :  command:string
  -> model:string option
  -> (Runtime_codex_asks_first.admitted, not_admitted) result
(** {!judge_on} {!server_ground}. *)
