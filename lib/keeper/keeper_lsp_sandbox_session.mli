(** One language-server question, answered by a server that runs inside a
    Keeper's sandbox (RFC keeper-lsp-runs-inside-the-sandbox, A2; D1, D2).

    One stdio session runs one server for one question. The session is a
    {!Keeper_sandbox_remote.Stdio_request} in the [Effect] box with an empty
    environment; the caller does not choose the box. Its budget is the
    question's deadline: start, [initialize], waiting for analysis and the
    question all run inside it. When the question is done the session
    returns, and the shim stops the server.

    No LSP [shutdown] or [exit] is sent. A server that never answered
    [shutdown] would hold an answered question until the request deadline,
    and closing the session stops the server either way.

    Paths, the file's text and the workspace root are read here as given;
    resolving them on the sandbox side is layer A3. So is the Gate:
    [on_dispatch] runs under the endpoint lease before any request byte is
    written, and declining it sends nothing. *)

type 'e failure =
  | Not_prepared of Keeper_sandbox_remote.Stdio_request.refusal
      (** The endpoint cannot run this session (Docker, no interactive stdin,
          an invalid budget). Nothing was sent. *)
  | Session_failed of 'e Keeper_sandbox_remote_stdio.failure
      (** The session did not run, or its carrier failed. [Host_timeout] is
          reported as [Session_budget_expired] instead. *)
  | Session_budget_expired
      (** The shim stopped the server at the session budget, or the host
          gave up waiting for the carrier. *)
  | Server_exited of
      { exit : int option
      ; signal : int option
      }
      (** The server's output ended before the answer, and the shim saw it
          end on its own: [exit] or [signal] as the trailer reports it. *)
  | Question_failed of Lsp_questions.error
      (** The question failed for a reason the session's record does not
          change: an error answer, a request deadline, unreadable output, an
          unreadable file. *)

val ask :
  endpoint:Keeper_sandbox_remote.t ->
  timeout_sec:float ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  servers:Lsp_process_manager.servers ->
  language:Lsp_process_manager.language ->
  workspace_root:string ->
  path:string ->
  line:int ->
  character:int ->
  question:Lsp_questions.question ->
  on_dispatch:(unit -> (unit, 'e) result) ->
  (Lsp_questions.answer, 'e failure) result
(** [timeout_sec] is the session budget. The server's argv is [servers
    language]; its cwd is [workspace_root]. *)
