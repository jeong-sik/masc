(** The [keeper_code_query] tool: where a name is defined and appears, what a
    file defines, or a language server's answer about one name.

    [question] alone decides which. Without it, [symbol] or [path] is looked
    up in the Keeper's sandbox with rg and Ctags ({!Keeper_code_lookup}, RFC
    keeper-code-question-takes-a-name). That runs none of the project's code,
    so it passes no Gate, and it works in every kind of sandbox.

    With [question], the server runs inside the Keeper's sandbox, for one question (RFC
    keeper-lsp-runs-inside-the-sandbox D1, D2). In order:

    + The path resolves on the endpoint, the way the session's own cwd does
      ({!Keeper_remote_path.host_to_remote}): relative to [cwd] under the
      Keeper root (the default), an endpoint path at or below the root, or
      the Keeper's host path for the same file.
    + The file, its project root and, for [references], the reference index
      are read on the sandbox side ({!Keeper_lsp_sandbox_document}) before
      the session holds the endpoint lease.
    + The Gate judges the question as an effect (D7): the server is a program
      in the box an Execute effect gets, running over code the Keeper may
      have written. A parked question is replayed by the host.
    + One stdio session runs the server and asks ({!Keeper_lsp_sandbox_session}).

    [textDocument/references] answers only the opened file's own occurrences
    when the project's reference index is missing — one where the truth was
    three, measured — so it is checked for before the question is asked, and
    its absence is an answer naming the command that fixes it (#30504).

    Positions are 1-based in and out, the way [Grep] and [Read] report them.
    LSP counts from 0; that conversion happens here rather than in the
    Keeper's head. *)

type authorize =
  input:Yojson.Safe.t ->
  call_summary:string option ->
  (unit -> Keeper_tool_execution.t) ->
  Keeper_tool_execution.t
(** The Gate around the session: runs the continuation once the question is
    allowed, and answers for it otherwise. *)

val call_of_gate_input : Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** The call a parked question was made with, read back from the input the
    Gate stored, for the host replay. *)

val validate_args : Yojson.Safe.t -> (unit, string) result
(** Parse a language-server question, or a request for its outline
    ([symbols], which only the operator's route asks), before looking up the
    Keeper's guest. Path confinement and the choice of project need the
    endpoint and run on every call. *)

val handle_with_endpoint :
  endpoint:Keeper_sandbox_remote.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  servers:Lsp_process_manager.servers ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  authorize:authorize ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** The question {!validate_args} accepts, on [endpoint], which the caller
    resolved for this Keeper. *)

val handle :
  turn_sandbox_factory:Keeper_sandbox_factory.t option ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  authorize:authorize ->
  name:string ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t option
(** [None] for a name this module does not own. A Docker Keeper's [question]
    is refused: its sandbox has no stdio session to run a server in, and the
    server does not run on the host instead (D1, D6). A microVM Keeper's guest is the
    turn's, started through [turn_sandbox_factory] if it is down. *)
