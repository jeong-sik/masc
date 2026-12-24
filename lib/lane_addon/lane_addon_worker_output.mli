(** A Lane Add-on worker's stderr, kept in the system log.

    The host reads the worker's stderr to its end and writes each line as
    one [LaneAddon] system-log entry. The entry's details name the
    installation and the running instance, so the line can be found again
    after the server restarts (the daily system-log file is restored into
    the log ring at startup).

    A worker sets the level of a line by beginning it with a syslog priority
    in angle brackets, as sd-daemon(3) does: ["<0>"] to ["<3>"] is an error,
    ["<4>"] a warning, ["<5>"] and ["<6>"] information, ["<7>"] debug. The
    prefix is not kept in the message. A line without one is information. *)

(** Where a worker runs. *)
type worker =
  | Container of Lane_addon_types.runtime
  | Host_process

val worker_to_string : worker -> string
(** ["docker"], ["apple_container"] or ["host_process"]. *)

type origin = {
  installation_id : string;
  instance_id : string;
  worker : worker;
}

val max_line_bytes : int
(** Bytes of one line kept in its entry. One stderr line is one system-log
    row; a worker that writes without newlines would otherwise grow one row
    without bound. The bytes past the bound are counted in the entry's
    [dropped_bytes] and not kept. *)

val details : origin -> dropped_bytes:int -> Yojson.Safe.t
(** The details of one line's entry: [installation_id], [instance_id],
    [worker], [stream] (["stderr"]) and [dropped_bytes]. *)

val drain : origin -> _ Eio.Flow.source -> unit
(** Read [source] to its end. Each newline ends a line; a last line without
    a newline is kept when the stream ends. Empty lines are not logged.
    Returns at end of stream or when the stream fails; it never raises an
    I/O error. *)
