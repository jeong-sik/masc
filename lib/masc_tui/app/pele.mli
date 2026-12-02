(** Offline Pele ([masc-pele]) diagram rasterizer over [masc-pele-protocol:2].

    Sends a JSON scene request on stdin and accepts PNG bytes on stdout only
    when the helper confirms [masc-pele-protocol:2\n]. Owns and removes all
    temporary files via [Fun.protect] and propagates cancellation after
    reaping any spawned child process. Never reads or writes the terminal. *)

type format =
  | Mermaid
  | Svg
  | Graph
  | Chart

type scene = private {
  format : format;
  source : string;
  max_width : int;
  font_size : int;
  now_ms : int64;
  colors : (string * string) option;
}

type crop = {
  left : float;
  top : float;
  right : float;
  bottom : float;
}

type raster = {
  width : int;
  height : int;
  crop : crop option;
}

type phase = Preparing | Loading_fonts | Rasterizing
(** The helper has started the indicated stage. A protocol receipt confirms
    [Preparing]. The later stages require a progress frame. *)

type ending =
  | Exited of Unix.process_status
  | Killed_at_deadline
  | Cancelled

type runner = input:string -> output:string -> errors:string -> ending

val protocol_version : int
(** Supported helper protocol version ([2]). Version 2 is the first protocol
    whose contract includes [Chart]. A helper that knows only version 1 rejects
    the request without a receipt, so {!render} answers with the reinstall
    hint. *)

val protocol_receipt : string
(** Exact confirmation line prefix expected from [masc-pele]:
    ["masc-pele-protocol:2"]. *)

val default_timeout_s : float
(** Default bounded subprocess execution timeout ([10.0] seconds). *)

val colors_of_palette : Masc_tui_term.Palette.t -> string * string
(** Format observed terminal [(foreground, background)] colors as lowercase
    [#rrggbb] hex pairs for {!scene}. *)

val scene :
  format:format ->
  max_width:int ->
  font_size:int ->
  now_ms:int64 ->
  colors:(string * string) option ->
  string ->
  scene
(** Freeze original source, layout metrics, timestamp, and optional palette
    colors into an immutable scene. Raster requests never relayout a scene. *)

val resolve_executable :
  ?getenv:(string -> string option) ->
  ?executable_name:string ->
  string ->
  string
(** Resolve a helper executable name. Paths containing ['/'] are returned
    unchanged. For bare command names (e.g. ["masc-pele"]), searches in order:
    (1) regular executable files ([Unix.S_REG] + [Unix.X_OK]) in [PATH],
    (2) a sibling binary next to [executable_name] (default
    [Sys.executable_name]), and (3) [$HOME/.local/bin/<name>]. Returns the
    original name unchanged if no candidate matches. *)

val command_runner : ?executable:string -> run:(string -> ending) -> runner
(** Run [executable] (default ["masc-pele"]) with its three temp files through
    a supplied shell command runner. *)

val process_runner :
  ?executable:string ->
  ?timeout_s:float ->
  ?clock:_ Eio.Time.clock ->
  ?cancelled:(unit -> bool) ->
  ?on_progress:(phase -> unit) ->
  unit ->
  runner
(** Direct [Unix.create_process] runner with [Unix.O_CLOEXEC] temp descriptors,
    a default timeout ([10.0] seconds), optional [0.] for a render that can run
    until cancelled, and cooperative [?cancelled] polling (killing and reaping the
    child promptly when [cancelled ()] turns [true]), and clean kill-and-reap on
    deadline expiry, [WSTOPPED], or [Eio.Cancel.Cancelled]. [on_progress] observes
    the optional progress frames in the helper's stdout while it is running.
    Callers running
    inside an Eio event loop must pass [?clock] or dispatch onto
    {!Masc_tui_net.Worker_pool} / [Eio_unix.run_in_systhread] so blocking
    syscalls never stall the UI domain. *)

val cache_dir : base_path:string -> string
(** Creates the workspace cache directory for temporary helper files. *)

val render :
  cache_dir:string ->
  ?timeout_s:float ->
  ?clock:_ Eio.Time.clock ->
  ?cancelled:(unit -> bool) ->
  ?on_progress:(phase -> unit) ->
  ?raster:raster ->
  ?runner:runner ->
  scene ->
  (string, string) result
(** Encode [scene] (and optional [raster] geometry) to JSON, execute [masc-pele]
    via [runner] (default {!process_runner}), verify the
    [masc-pele-protocol:2\n] handshake, and return PNG bytes or an explicit,
    bounded, control-stripped failure diagnostic. Always removes temporary files
    before returning. [on_progress] requests phase frames from the helper and
    reports each observed forward phase once. Receipt-only helpers also work.
    [timeout_s:0.] keeps an interactive render running until completion or
    cancellation. Callers inside Eio must pass [?clock] or run on a worker
    domain / systhread. *)
