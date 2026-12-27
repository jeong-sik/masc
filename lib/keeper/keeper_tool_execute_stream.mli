(** What the dashboard is shown of one command while it runs: that it started,
    what it prints, and how it ended.

    Showing it never decides anything about the call. A watcher that raises is
    logged and the command goes on; only cancellation passes through. *)

type t

val during :
  keeper_name:string ->
  task_id:string option ->
  command:string ->
  unsettled:Yojson.Safe.t ->
  (t -> 'a) ->
  'a
(** Announce [command], run the function, and announce the end exactly once.
    [unsettled] is the status shown when the function ended without
    {!finish} or {!settle}: a cancelled or raising caller has no trustworthy
    exit status. This closes the observation, not the remote effect. *)

val finish : t -> Yojson.Safe.t -> unit
(** Announce the end with this status. Later calls do nothing. *)

type printer
(** The command's output on its way to the dashboard, redacted. The redaction
    is line-buffered, so it is boundary-safe when a credential is split across
    process chunks, and it scans every byte once. *)

val printer : t -> Keeper_secret_redaction.t -> printer
val print : printer -> [ `Stdout of string | `Stderr of string ] -> unit

val settle : printer -> stdout:string -> stderr:string -> Yojson.Safe.t -> unit
(** Show the partial last lines the redaction still held, {!finish} with the
    status, and record the whole output, which the caller has redacted. *)
