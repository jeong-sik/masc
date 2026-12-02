(** Boundary classifier for unstructured container daemon and shell stderr.

    Quarantines raw substring inspection of Docker daemon, OCI/runc runtime,
    and bash stderr behind declarative rule tables and closed typed outputs. *)

type mount_failure = { mount_path : string }

type exec_stderr_hint =
  | Missing_cwd_directory

val max_mount_path_log_len : int
(** Maximum length in bytes preserved for an extracted mount path. *)

val find_char_from : string -> Char.t -> int -> int option
(** [find_char_from s ch pos] is the index of the first occurrence of [ch] in
    [s] at or after [pos], or [None] if absent. *)

val extract_quoted_value_after : string -> string -> string option
(** [extract_quoted_value_after output marker] extracts a non-empty
    double-quoted value immediately following [marker] in [output], bounded to
    {!max_mount_path_log_len} bytes, or [None] when [marker] or a quoted value
    is absent. *)

val looks_daemon_originated_mount_failure : string -> bool
(** [true] iff [output] carries both the container-init marker and a
    Docker/OCI/runc daemon origin marker. *)

val classify_mount_failure : string -> mount_failure option
(** Classify a Docker/OCI daemon mount failure and extract its bounded
    [mount_path]. Returns [None] when [output] is not daemon-originated or has
    no extractable mount path. *)

val classify_exec_stderr_hint : string -> exec_stderr_hint option
(** Classify actionable shell stderr hints (e.g. bash missing-cwd error).
    Returns [None] when no rule matches. *)
