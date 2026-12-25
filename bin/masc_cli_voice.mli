(** The voice commands of [masc]. *)

val voice_verify_cmd : int Cmdliner.Cmd.t
(** [masc voice-verify]: asks every configured voice endpoint to answer and
    reports each one. The voice loader reads its configuration through the
    process-wide workspace, so the command takes
    {!Masc_cli_workspace.requested_workspace_published}. *)

val voice_render_cmd : int Cmdliner.Cmd.t
(** [masc voice-render]: reads text on stdin and writes the resulting runtime
    TTS clip to stdout. On failure, [--status-fd] names an inherited descriptor
    for a body-free diagnosis independent of stderr. *)

val voice_local_setup_cmd : int Cmdliner.Cmd.t
(** [masc voice-local-setup]: writes the voice section for a speaking voice and
    a transcription model that need no server, or lists the voices of this
    machine. *)
