(** What leaves the TUI for the desktop: a link or an exported artifact to the system opener, and text to the clipboard. *)

val open_in_browser : Executor_state.t -> string -> unit
(** Opens an address that {!Masc_tui_core.External_url} read, or a page of the
    connected server. When that fails, a toast says why. *)

val artifact_export_dirs :
  ?getenv:(string -> string option) ->
  ?is_dir:(string -> bool) ->
  base_path:string option ->
  unit ->
  string list
(** The folders an export may go to, best first:
    [$HOME/Downloads/masc-artifacts] when [$HOME/Downloads] exists and is a
    directory, then [<base_path>/.masc/exports] when there is a workspace. *)

val save_in_first :
  (string -> (string, string) result) -> string list -> (string, string) result
(** Saves in the first folder that takes the file. [Error] is what the last
    folder answered, or that there is no folder. *)

val build_artifact_export_filename :
  filename_stem:string -> id:string -> ext:string -> string
(** Build a sanitized filename ([<safe_stem>-<short_id><ext>]). [ext] is kept
    for [.html], [.md], [.png], [.jpg], [.webp] and [.gif]. Any other becomes
    [.bin], which {!is_safe_local_export_file} refuses. *)

val is_safe_local_export_file : string -> bool
(** [true] iff [path] is an existing regular file with an extension
    {!build_artifact_export_filename} keeps. *)

val wait_reap_pid :
  ?timeout_s:float -> ?cancelled:(unit -> bool) -> int -> (unit, string) result
(** Poll [pid] with [WNOHANG] up to [timeout_s] (default [3.0]s) or until
    [cancelled ()] becomes [true], sending [SIGKILL] and reaping on timeout or
    cancellation so wedged external helpers never hang TUI exit. *)

val run_cancellable_systhread : closed:bool Atomic.t -> (cancelled:(unit -> bool) -> 'a) -> 'a option

val open_local_export_file : ?timeout_s:float -> ?cancelled:(unit -> bool) -> string -> (unit, string) result

val copy_text_to_clipboard_async : Executor_state.t -> in_tmux:bool -> string -> Masc_tui_term.Clipboard.copy_outcome option

val publish_clipboard_outcome : Executor_state.t -> epoch:Masc_tui_core.Epoch.t -> bytes:int -> Masc_tui_term.Clipboard.copy_outcome -> unit
