(** A real native Runtime/MCP installation with a scripted browser adapter.
    No installed browser/profile is opened. The script observes the actual
    advertised-tool request and its answer passes through selected hooks. *)
type t
val detach : t -> unit
(** Wait for confirmed settlement of this fixture's workers. Idempotent.
    Successful native Detach is authoritative even when a never-created
    worker leaves no retained Inspect record. *)
val with_worker :
  ?clients:Browser_lane.client_info list ->
  ?downloads:(string * Yojson.Safe.t) list ->
  env:Eio_unix.Stdenv.base -> config:Masc.Workspace.config ->
  respond:(route:Browser_lane.route -> Browser_lane.verb -> Browser_lane.answer) ->
  (t -> 'a) -> 'a
(** One scripted worker of the ego source that lists [clients],
    with its own one-source package and answered by [respond].
    Owns attachment and confirmed detach of every one, and restores the prior
    PATH and Runtime snapshot. Owns the Eio test context, an inert browser
    configuration and full environment for that lifetime; scripted workers
    never invoke the configured browser executables.
    Callers must not already hold [Eio_context.with_test_env]'s non-reentrant
    global test lock.
    The invoking test declares the native launcher executable as a Dune dep.
    Fixture responses describe the scripted adapter, not real-browser support.
    [downloads] maps a download grant id to the publication the scripted
    worker returns when the server claims that grant; commit and release are
    acknowledged. *)

(** One scripted worker of a package that serves [serves], reporting
    [clients] in its snapshot. Its package exports the browser command only
    when [exports]. *)
type worker = { serves : Browser_lane.Backend.t; clients : Browser_lane.client_info list; exports : bool }

type snapshot_state = Snapshot_clients of Browser_lane.client_info list | Snapshot_unavailable
  | Snapshot_ego_refused of { space : string; ids : int list }
(** [Snapshot_unavailable] returns an incorrect reply type without stopping
    the serving worker, so its controller identity is unknown to the host. *)

(** A worker as attached: its exact instance, answered polls, and every typed
    command received before client admission. Snapshot controls do not issue
    browser commands. *)
type attached = {
  serves : Browser_lane.Backend.t;
  instance_id : string;
  polled : unit -> string list;
  commands : unit -> (Browser_lane.route * Browser_lane.verb) list;
  set_snapshot : snapshot_state -> unit;
  close_space : string -> unit;
      (** The Space of this name, opened through this worker's package
          ({!opened_space}), is gone from the scripted ego: the worker that
          serves it lists no connection. A worker started for the name
          afterwards makes it again and lists its connection. *)
  drop_space : string -> unit;
      (** The Space of this name is gone from the scripted ego while nobody
          used it: the worker that serves it lists its connection until it is
          asked for the Space's status, and none after that. A worker started
          for the name afterwards makes it again. *)
  end_space : string -> unit;
      (** The worker that serves the Space of this name ends on its own, as
          one whose process died does. A worker started for the name
          afterwards serves it again. *)
  hold_space : string -> unit;
      (** A worker started for the Space of this name does not answer its
          start until {!release_space}: its installation stays coming up. *)
  release_space : string -> unit;
  fail_observation : string -> unit;
      (** The worker that serves the Space of this name answers no snapshot
          and keeps running. The runtime observes a browser worker by its
          snapshot, so each observation of it fails, and so does every other
          reading of its connections. A worker started for the name
          afterwards observes again. *)
  lose_reply : string -> unit;
      (** The reply to the next command the worker that serves the Space of
          this name receives is lost: its transport fails, the command is not
          recorded, and the worker keeps serving. *)
  declare_space : name:string -> profile:string -> string;
      (** The operator attaches one more installation of this worker's
          package, told to serve the Space of this name ({!opened_space}),
          and this answers its instance without waiting for its start. It is
          the caller's to detach. *)
}

(** A Space the scripted ego opens for a worker whose declaration names it:
    that worker lists [client] and nothing else. A worker told to serve a name
    that is not listed here, or one listed under another [profile], ends
    before it answers its start. *)
type opened_space = { name : string; profile : string; client : Browser_lane.client_info }

val with_workers :
  ?received:(serves:Browser_lane.Backend.t -> route:Browser_lane.route -> unit) ->
  ?opened:opened_space list ->
  env:Eio_unix.Stdenv.base -> config:Masc.Workspace.config -> workers:worker list ->
  respond:(serves:Browser_lane.Backend.t -> route:Browser_lane.route -> Browser_lane.verb ->
    Browser_lane.answer) ->
  (attached list -> 'a) -> 'a
(** {!with_worker} for several workers at once, each of its own package.
    [received] is told of every command a worker receives, before the worker
    checks that it lists the client; [respond] answers only those whose
    client it lists. Every worker that attached is detached and settled when
    [run] returns or a later attach fails. Readiness waits only while startup
    is pending; an observed failed or stopping worker fails the fixture before
    invoking [run], retaining its native failure detail. [opened] is what an
    installation attached during [run] with a [space = { name, profile }]
    binding serves; such an installation is the caller's to detach. A command
    to the connection of such a Space is recorded, as every received command
    is, with the commands of the worker whose package it was opened with. It
    is answered by [respond] only when the worker that received it serves
    that Space; any other worker answers that the browser is disconnected. *)
