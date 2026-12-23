(** What leaves the TUI for the desktop: a link or an exported artifact to the system opener, and text to the clipboard. *)

val is_safe_external_url : string -> bool
(** [true] only for [http://] or [https://] URLs free of ASCII control
    characters and whitespace. *)

val resolve_artifact_export_dir :
  ?getenv:(string -> string option) ->
  ?is_dir:(string -> bool) ->
  base_path:string ->
  unit ->
  string
(** Resolve dynamic local artifact export directory (zero hardcoded home paths):
    [$HOME/Downloads/masc-artifacts] when [$HOME/Downloads] exists and is a
    directory, otherwise [<base_path>/.masc/exports]. *)

val build_artifact_export_filename :
  filename_stem:string -> id:string -> ext:string -> string
(** Build a sanitized filename ([<safe_stem>-<short_id>.html|.md]) rejecting
    extensions outside [.html] and [.md]. *)

val is_safe_local_export_file : string -> bool
(** [true] iff [path] is an existing regular file ending in [.html] or [.md]. *)

val wait_reap_pid :
  ?timeout_s:float -> ?cancelled:(unit -> bool) -> int -> (unit, string) result
(** Poll [pid] with [WNOHANG] up to [timeout_s] (default [3.0]s) or until
    [cancelled ()] becomes [true], sending [SIGKILL] and reaping on timeout or
    cancellation so wedged external helpers never hang TUI exit. *)

val run_cancellable_systhread : closed:bool Atomic.t -> (cancelled:(unit -> bool) -> 'a) -> 'a option

val open_url_sync : ?timeout_s:float -> ?cancelled:(unit -> bool) -> string -> (unit, string) result

val open_local_export_file : ?timeout_s:float -> ?cancelled:(unit -> bool) -> string -> (unit, string) result

val copy_text_to_clipboard_async : Executor_state.t -> in_tmux:bool -> string -> Masc_tui_term.Clipboard.copy_outcome option

val publish_clipboard_outcome : Executor_state.t -> epoch:Masc_tui_core.Epoch.t -> bytes:int -> Masc_tui_term.Clipboard.copy_outcome -> unit
