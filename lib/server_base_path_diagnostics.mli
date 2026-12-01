(** Diagnose runtime base-path facts with a single authoritative [.masc] root.

    The runtime no longer treats a cwd-local [.masc] tree as a second live
    authority. Cwd-relative fields remain {b observational only} so health
    and startup payloads can explain where the process was launched from
    without reviving stale-path warnings or abort paths. *)

(** {1 Diagnostic record}

    All fields are observed at detection time; the record is immutable. *)
type t = {
  process_cwd : string;
  input_base_path : string option;
  effective_base_path : string;
  effective_masc_root : string;
  current_task_path : string;
      (** Effective current Task selection directory under [effective_masc_root]. *)
  current_task_shape : string;
      (** One of [absent], [directory], or the invalid shape/error class
          observed at startup. *)
  current_task_error : string option;
      (** Underlying filesystem error when the path exists but cannot be
          used as the expected directory. *)
  env_masc_base_path : string option;
  resolution_source : string option;
  effective_has_masc_dir : bool;
  roots_diverge : bool;
      (** [true] when the normalised process cwd differs from
          [effective_base_path]. *)
  strict_mode_requested : bool;
  startup_rejected : bool;
  startup_abort_eligible : bool;
  warning : string option;
}

(** {1 Detection} *)

(** [detect ?cwd ?env_masc_base_path ?strict ?input_base_path
    ?resolution_source ~effective_base_path ~effective_masc_root ()]
    observes paths from disk + env and returns a populated {!t}.

    - [cwd] defaults to the current working directory, with the same deleted-cwd
      fallback used by {!Config_dir_resolver.current_working_dir}.
    - [strict] defaults to the [MASC_BASE_PATH_STRICT] env flag
      (accepts [1|true|yes]).
    - [resolution_source] falls back to
      [MASC_BASE_PATH_RESOLUTION_SOURCE] env var.

    All paths are normalised through [Unix.realpath] with best-effort
    fallback to the absolute form. *)
val detect :
  ?cwd:string ->
  ?env_masc_base_path:string ->
  ?strict:bool ->
  ?input_base_path:string ->
  ?resolution_source:string ->
  effective_base_path:string ->
  effective_masc_root:string ->
  unit ->
  t

(** [effective_base_path] and [effective_masc_root] as {!detect} reports
    them, each resolved now. The request-entry workspace precondition
    compares a request's expected workspace with this pair, so it and
    [/health] never disagree about which workspace the server serves. *)
val served_paths :
  cwd:string ->
  effective_base_path:string ->
  effective_masc_root:string ->
  string * string

(** [true] when startup must stop instead of serving with malformed runtime
    state such as a file or inaccessible path at the selection directory. *)
val startup_should_abort : t -> bool

(** {1 Reporting} *)

(** Multi-line startup output suitable for [Log.Server.info] — skips
    fields that are [None] or uninformative. *)
val startup_lines : t -> string list

(** Emit [diag.warning] once per process lifetime at WARN (or DEBUG
    after the first call). No-op when [warning = None]. *)
val log_startup_warning : t -> unit

(** JSON serialisation. Option fields are omitted when [None] (not emitted
    as [null]). *)
val to_yojson : t -> Yojson.Safe.t
