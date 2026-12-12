(** [masc voice-verify], and what [masc voice-local-setup] runs once its
    arguments are resolved. *)

val voice_verify_cmd : workspace_published:unit Cmdliner.Term.t -> int Cmdliner.Cmd.t
(** The [voice-verify] command: ask every configured voice endpoint to answer
    and report each one. [workspace_published] is the caller's term that makes
    the workspace [--base-path] names, when one is named, the one in-process
    readers find. The voice loader reads its configuration through those
    readers, and the type alone does not say so. The command runs the term
    after its own options have parsed and before its body starts; a command
    line that is rejected never reaches it. [main_eio] owns that publication
    and passes its own term. *)

val voice_render_cmd :
  base_path:string Cmdliner.Term.t -> port:int Cmdliner.Term.t -> int Cmdliner.Cmd.t
(** Read text on stdin and write the resulting runtime TTS clip to stdout.
    On failure, [--status-fd] names an inherited descriptor for a body-free
    diagnosis independent of stderr. *)

val voice_local_voices_exit : unit -> int
(** Print the voices macOS [say] has as one JSON object; returns an exit code.
    Talks to no server. *)

val voice_local_setup_exit :
  runtime_config_path_for_base_path:(string -> string)
  -> string
  -> port:int
  -> string option
  -> string option
  -> int
(** [voice_local_setup_exit ~runtime_config_path_for_base_path base_path ~port
    speak_voice hear_model] writes the voice section for a local
    speaking voice, a local transcription model, or both; returns an exit
    code. While a server holds the workspace and announces [port], the changes
    go through its voice route with the revision they were decided on.
    Otherwise this process writes the file
    [runtime_config_path_for_base_path] names for the normalized [base_path].
    Nothing is written and 1 is returned when the writer cannot be found or
    read, when the workspace has no runtime.toml to write into, when a
    standalone voice file is in use, when a speaking voice is asked for and
    [macos-say] already names another provider, or when the writer refuses the
    change. 1 is also returned, with no claim about what was stored, when the
    server's answer to a setup request does not arrive. The empty request
    returns 2 only after those earlier checks have passed. [main_eio] passes
    its own path function, which its other commands share. *)
