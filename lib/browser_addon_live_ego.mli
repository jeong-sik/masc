(** The ego lite task space a browser Add-on worker serves as one live
    connection (RFC-browser-live-ego). The worker owns no browser process:
    one [ego-browser nodejs] process runs the connection's commands, one at
    a time, and the task space is what lasts. Owner IPC end/close/error
    terminates that SDK process, including pending async work, without
    finishing the task space or undoing dispatched browser effects. This
    requires a responsive Node event loop. *)

(** The worker's arguments that carry what it serves, the Space declaration
    as one JSON object. Ego owns the browser;
    the worker owns its SDK session through IPC lifetime. No separate browser
    process cleanup descriptor is used. *)
val arguments : Browser_configuration.served_ego -> string list

(** Runs [command] with [arguments], writes [stdin] to it and answers
    everything it wrote on stdout and stderr together. A run that outlives
    [timeout_s] or writes more than {!Browser_ego_peer.output_limit_bytes}
    is stopped with its process group. *)
val run_command : env:Eio_unix.Stdenv.base -> timeout_s:float -> stdin:string -> command:string ->
  string list -> (string, Browser_ego_peer.run_failure) result

(** The [command nodejs] process that runs a connection's scripts. It is
    started by the first command, under [sw], and connects back to a socket
    in [directory], which only this connection may write to. *)
type session
val session : sw:Eio.Switch.t -> env:Eio_unix.Stdenv.base -> command:string -> directory:string -> session

(** Runs one script in the session's process and answers within the window
    the peer gives, stop included. A script that does not answer in time,
    writes past {!Browser_ego_peer.output_limit_bytes} or is cancelled stops
    the process with its group, and the next script starts another. So does
    the script that comes after the process has left by itself. A window
    no longer than the stop is refused before anything runs. *)
val runner : session -> Browser_ego_peer.runner

(** Uses the same process without a cumulative command window. Native SDK
    waits retain their own timeouts; cancellation stops and reaps the process. *)
val native_runner : session -> string -> (string, Browser_ego_peer.run_failure) result

(** When the session's current process connected, or [None] while none runs:
    before the first script, and after it was stopped or left. The next
    script's process has another time. What a script set through CDP, such as
    a viewport override, lives as long as that process. *)
val sdk_process_started_at : session -> float option

(** Closes the session's socket, so its process leaves its loop and exits,
    and stops what is left of it. *)
val end_session : session -> unit

(** Read ego lite's version, open the task space, register one client and
    serve its commands until the owner retires; then stop only the SDK session.
    Task completion requires explicit [finish_space]. Retained/uncertain Spaces
    preserve browser-backed files and report unconfirmed backend cleanup. The
    caller's work starts once that client is attached. A configured ego that
    cannot start fails this worker's start, except when a read-only listing
    confirms that a Space declared with [operator_space_id] is user-owned.
    Then the space is untouched and Ego is published as unavailable, and a
    clientId-less take_over claims it. A Space declared by name or with
    [agent_space_id] that the operator owns fails the start: only
    [operator_space_id] says the operator lets the Keeper claim it. A
    connection ends with the command after which no Page can be reached in it
    ({!Browser_ego_peer.fate}): the finish of its task, or one that showed that
    ego no longer lists its Space or lists it as the operator's. Its reason is
    published and its answer given before it leaves the list. A clientId-less
    take_over then goes by what ego lists at that moment: it claims the Space
    declared with [operator_space_id] while the operator holds it, and opens
    again a declared name of which the operator holds none and a declared
    number that ego lists as the agent's. It is refused, with the reason, while
    the operator holds a Space declared in another way, when ego no longer
    lists the declared number, and when the listing cannot be read. A claim
    that may have run without an answer that confirms it is told as such. Its
    reason is not published any longer, and the listing is read again: the
    Space is opened if the agent has it, and waits for another take_over if the
    operator still does. When the Space does not open again, the same reason is
    published again and the next take_over looks again. A Space declared by
    number is not opened when ego's listing cannot be read. One worker serves
    one Space (RFC-browser-ego-spaces §4.1).
    Screenshots pass through a private directory this run creates and
    removes. Downloads its agent pages start are saved under [downloads],
    the worker's download folder, and published through [owner]. *)
val run : ?on_lane_ended:(unit -> unit) -> backend:Browser_lane.Backend.t -> env:Eio_unix.Stdenv.base -> owner:Browser_addon_owner.t ->
  downloads:string ->
  Browser_configuration.served_ego -> (unit -> unit) -> unit
(** [on_lane_ended] runs when a connection breaks after the run started: the
    owner is already retired and the lane cannot re-serve, so the worker host
    should stop. The worker binary passes its stop switch; an embedded run
    decides how to end itself (the default does nothing). *)
