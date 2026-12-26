(** One language-server question, answered by a server that runs inside a
    Keeper's sandbox (RFC keeper-lsp-runs-inside-the-sandbox, A2; D1, D2).

    One stdio session runs one server for one question. The session is a
    {!Keeper_sandbox_remote.Stdio_request} in the [Effect] box with an empty
    environment; the caller does not choose the box. Its budget is the
    question's deadline: start, [initialize], waiting for analysis and the
    question all run inside it. On an OpenSSH endpoint it starts when the
    endpoint is ready; connecting comes before it. When the question is done
    the session returns, and the shim stops the server.

    No LSP [shutdown] or [exit] is sent. A server that never answered
    [shutdown] would hold an answered question until the request deadline,
    and closing the session stops the server either way.

    Every path here is the endpoint's: the caller resolves the project root
    and reads the document on the sandbox side before it asks (D3), because
    a read takes the same endpoint lease this session holds. The Gate is the
    caller's too: [on_dispatch] runs under the endpoint lease before any
    request byte is written, and declining it sends nothing. *)

type 'e failure =
  | Not_prepared of Keeper_sandbox_remote.Stdio_request.refusal
      (** The endpoint cannot run this session (Docker, no interactive stdin,
          an invalid budget). Nothing was sent. *)
  | Session_failed of 'e Keeper_sandbox_remote_stdio.failure
      (** The session did not run, or its carrier failed. A spent whole-call
          budget ([Host_timeout], or the guest's [Budget_spent]) is reported
          as [Session_budget_expired] instead. *)
  | Session_budget_expired
      (** The shim stopped the server at the session budget, or the host
          spent its whole-call budget on the carrier. *)
  | Server_exited of
      { exit : int option
      ; signal : int option
      }
      (** The server's side ended before the answer (its output ended or a
          write to it failed), and the shim saw it end on its own: [exit] or
          [signal] as the trailer reports it. *)
  | Shim_failed of { shim_error : string }
      (** The server's side ended before the answer, and the shim reports
          its own failure: it refused to set up the box (a read root it
          cannot grant, an environment or scratch it cannot make) or could
          not deliver all output. The server may never have started. *)
  | Question_failed of Lsp_questions.error
      (** The question failed for a reason the session's record does not
          change: an error answer, a request deadline, unreadable output, or
          no session record at all. *)

val ask :
  endpoint:Keeper_sandbox_remote.t ->
  timeout_sec:float ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  servers:Lsp_process_manager.servers ->
  language:Lsp_process_manager.language ->
  workspace_root:string ->
  document:Lsp_questions.document ->
  request:Lsp_questions.request ->
  on_dispatch:(unit -> (unit, 'e) result) ->
  (Lsp_questions.answer, 'e failure) result
(** [timeout_sec] is the session budget. The server's argv is [servers
    language]. [workspace_root] is the project root on the endpoint: the
    server's cwd and its [rootUri]. A root outside the Keeper's endpoint
    workspace is refused as [Not_prepared], before anything is sent.
    [document]'s path is the endpoint's, so the answer's locations are too. *)
