(** Asynchronous side-effect executor for {!Masc_tui_store.Cmd.t}: hands each
    command to the module that performs it. Replies are typed
    {!Masc_tui_store.Msg.t} values on the {!Executor_bus.bus}. *)

open Masc_tui_store

val inspector_halfblock_max_px : int
(** Maximum dimension ([1280]px, matching the server's quantized derivative
    bucket) requested when fetching an Image Inspector preview on non-Kitty /
    non-iTerm2 terminals so large Retina screenshots stay cleanly under
    {!Png_decode.default_max_pixels}. *)

val inspector_fetch_path :
  probe:Masc_tui_term.Probe.observation ->
  term_program:string option ->
  in_tmux:bool ->
  format_png:bool ->
  string ->
  string
(** Resolve the HTTP fetch path for {!Cmd.Fetch_inspector_image}:
    - Halfblock / unsupported terminals: [?format=png&max_px=1280]
    - Kitty / iTerm2 terminals: [?format=png] when [format_png] is [true]
    - Non-attachment URLs are returned unchanged. *)

val execute : Executor_state.t -> Cmd.t -> unit
(** Dispatch one {!Cmd.t}. Asynchronous work forks onto [sw] without blocking
    the caller; {!Cmd.Open_editor_escape_hatch} and {!Cmd.Open_terminal_program}
    coordinate terminal handoff through {!Executor_state.editor_handoff}.

    {!Cmd.Edit_runtime_toml} opens the connected server's TOML source and
    saves through its revision-checked runtime config route.
    {!Cmd.Edit_keeper_toml} only launches [$EDITOR] and writes local TOML when
    {!Local_operator_login.is_local_host} holds for [cli.host] or an owned local server is running.
    Remote [--url] sessions refuse local TOML edits and emit an error
    {!Msg.Reply_action_ack}; {!Cmd.Edit_wiki_page} always uses HTTP GET/PUT
    with CAS and works on both local and remote servers. *)

val execute_all : Executor_state.t -> Cmd.t list -> unit
(** Flatten and dispatch a command list in order. *)

val shutdown : ?preserve_owned_server:bool -> Executor_state.t -> unit
(** Shut down {!Sse_hub}, {!Voice_runner}, and (unless
    [preserve_owned_server = true], e.g. during an in-place restart) stop any
    auto-started local {!Masc_server_lifecycle.owned_server}. *)
