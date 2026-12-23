(** Programs that take the terminal from the TUI and give it back: [$EDITOR], the score viewer, and Music Studio. *)

open Masc_tui_store

val editor_file_path : base_path:string -> Cmd.editor_target -> string option
(** Local TOML path for {!Cmd.Edit_keeper_toml} under
    [<base_path>/.masc/config/], or [None] for source read from the server.

    {b Local-only invariant}: Direct local TOML editing via [$EDITOR] is
    strictly gated in {!execute_editor_escape_hatch} to local loopback hosts
    ({!Local_operator_login.is_local_host}) or
    an owned local server. When attached to a remote [--url] host, local TOML
    [$EDITOR] execution is refused without touching local files and an error
    {!Msg.Reply_action_ack} directs the operator to Settings
    ([HTTP /api/v1/config/patch]). *)

val has_pending_editor : Executor_state.t -> bool
(** [true] when an async pre-fetch (e.g. {!Cmd.Edit_wiki_page}) has finished
    and queued an interactive [$EDITOR] handoff waiting for the UI loop. *)

val run_pending_editor :
  ?can_launch:(unit -> bool) ->
  ?can_launch_music:(string option -> bool) ->
  ?can_launch_runtime:(unit -> bool) -> Executor_state.t -> unit
(** Run any queued interactive [$EDITOR] handoff synchronously on the UI loop
    so terminal pause/resume never races frame presentation. When [can_launch]
    returns [false], any stale queued handoff is discarded cleanly without
    suspending the terminal. *)

val execute_terminal_program : Executor_state.t -> Masc_tui_store.Cmd.terminal_program -> unit

val execute_editor_escape_hatch : Executor_state.t -> Masc_tui_store.Cmd.editor_target -> unit
