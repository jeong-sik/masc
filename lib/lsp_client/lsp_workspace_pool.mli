(** A pool of language servers, one per [(lang_id, workspace_root)] pair.

    [Server_ide_lsp_proxy] keeps its own cache inside each WebSocket
    connection, and every request on that connection carries that connection's
    root, so keying on [lang_id] alone is correct there. This pool is
    server-scoped instead: Keepers ask concurrently from different sandbox
    roots, so the root is part of the key. A server-scoped table keyed on
    [lang_id] alone spawns with the first caller's root and hands later callers
    a language server rooted in someone else's workspace (#28773).

    [workspace_root] goes into the key verbatim. Two spellings of one directory
    ([/a/b] and [/a/b/]) are two keys and start two servers; callers pass the
    sandbox root they already hold rather than a path a Keeper typed. *)

type t

(** A language with no mapped server is not one of these: {!ensure} takes a
    [Lsp_process_manager.language], so "no such language" is settled by the
    caller resolving the file's extension and cannot reach the pool.
    [Lsp_process_manager.spawn] does collapse the two — it answers
    [Command_not_found] both for an unmapped language and for a missing
    command — which is why the pool checks [PATH] itself instead of reading
    that constructor. *)

(** Which wait a deadline ended. *)
type stage =
  | Writing  (** the frame was not taken in time; the process is retired *)
  | Awaiting_answer  (** the answer did not come in time; the process stays *)

(** Why a server whose command {!ensure} found gave no answer value. *)
type failure =
  | Server_not_started of Lsp_process_manager.spawn_error
      (** The process could not be started after {!ensure} found its
          command. *)
  | Request_timed_out of
      { what : string  (** the method, or the protocol step waited on *)
      ; stage : stage
      ; after_sec : float
      }
  | Server_output_ended
      (** The server's stdout reached end of file before the answer: the
          server exited or closed it. Where it ran under a sandbox session,
          the session's own record says which. *)
  | Server_write_failed of { reason : string }
      (** Writing to the server's stdin failed: the server, or whatever
          carried its stdin, closed it. *)
  | Server_disconnected of { reason : string }
      (** The pool stopped talking to the process for another reason: its
          stdout held output that could not be read, or the pool retired the
          process and a write found the transport closed. *)
  | Server_answered_error of { message : string }
      (** The server answered the request without a result: a JSON-RPC
          error, or a reply with neither a result nor a well-formed error. *)

val pp_failure : Format.formatter -> failure -> unit

type error =
  | Server_unavailable of
      { lang_id : string
      ; command : string
      }
      (** The language's command is not on [PATH]. Three of the five commands
          [Lsp_process_manager] maps are absent on the host this was measured
          on, so this is an ordinary answer, not an incident. *)
  | Server_failed of
      { lang_id : string
      ; failure : failure
      }
      (** The command was found, and then the server did not start, did not
          initialize, did not answer, or stopped being reachable. *)

val pp_error : Format.formatter -> error -> unit

(** [with_pool ~clock ~proc_mgr f] runs [f] with a pool and shuts every
    language server down before returning.

    A pool is only handed out this way because the teardown cannot be left to
    the switch. [Lsp_process_manager.spawn] forks a stderr drain and a response
    reader onto the switch, and both block on a read that ends only when the
    pipes close — while the pipes close in [Eio.Switch.on_release], which runs
    after the switch has waited for those fibers. A pool torn down by its
    switch alone hangs there; measured, with two [ocamllsp] processes still
    resident five minutes on. *)
val with_pool
  :  clock:float Eio.Time.clock_ty Eio.Resource.t
  -> proc_mgr:Eio_unix.Process.mgr_ty Eio.Resource.t
  -> servers:Lsp_process_manager.servers
  -> (t -> 'a)
  -> 'a

(** [with_borrowed ~clock ~language ~workspace_root ~to_server ~from_server f]
    runs [f] with a pool that holds one server, reached through flows someone
    else lends: [to_server] is its stdin, [from_server] its stdout. The pool
    reads the output and runs [initialize] ([processId] is [null]: the server
    does not run where this process does) and [initialized], then calls [f].

    The pool starts no server of its own. {!ensure} for another language or
    root fails with [Server_disconnected]; for this one after the server's
    output ended, with [Server_output_ended].

    On return, whether [f] returned or raised, the reader stops and no flow is
    closed, so the lender may then close them. [Error] is a failed
    [initialize], or a server whose output ended before it was installed; [f]
    is not called then. *)
val with_borrowed
  :  clock:float Eio.Time.clock_ty Eio.Resource.t
  -> language:Lsp_process_manager.language
  -> workspace_root:string
  -> to_server:Eio.Flow.sink_ty Eio.Std.r
  -> from_server:Eio.Flow.source_ty Eio.Std.r
  -> (t -> 'a)
  -> ('a, error) result

(** The language server for [(lang_id, workspace_root)], started and
    initialized on first use. Two calls with the same pair get the same
    process; a call with a different root gets a different one.

    Concurrent callers racing on one key are serialized: the loser of the race
    receives the process the winner installed rather than starting a second. *)
val ensure
  :  t
  -> language:Lsp_process_manager.language
  -> workspace_root:string
  -> (Lsp_process_manager.lsp_process, error) result

(** One JSON-RPC request to the server for [(lang_id, workspace_root)], with
    the server started if needed. Frame transmission and answer observation
    each use the existing [request_timeout_sec] transport window. An answer
    timeout reports [Server_failed] without treating the server as dead; an
    interrupted/failed frame retires that physical process because a partial
    header/body cannot be reused. So does a frame the server did not take
    within the window, including one still waiting behind another write. *)
val ask
  :  t
  -> language:Lsp_process_manager.language
  -> workspace_root:string
  -> method_:string
  -> params:Yojson.Safe.t
  -> (Yojson.Safe.t, error) result

type document_readiness =
  | Open_notification
  | Versioned_diagnostics

val ask_document
  :  t
  -> language:Lsp_process_manager.language
  -> workspace_root:string
  -> uri:string
  -> text:string
  -> readiness:document_readiness
  -> method_:string
  -> params:Yojson.Safe.t
  -> (Yojson.Safe.t, error) result
(** Open a fresh document version, prepare it, ask once on that same process,
    and close it even on cancellation. Calls for the same process/document
    serialize through close. [Versioned_diagnostics] reads also serialize on
    the server key: Pyright cancels an earlier References query when another
    arrives, including a query for a different document. Direct reads keep
    their per-document ownership without this References lock.

    [Versioned_diagnostics] waits for [textDocument/publishDiagnostics] for
    this process, exact URI and open version. It does not inspect diagnostic
    text or count. Pyright's first document analysis follows workspace source
    enumeration; asking before it can return only the opened file's references.
    The existing request deadline also bounds this protocol observation;
    missing evidence is an error, never permission to accept a partial answer.
    This is not a universal project-completeness claim for arbitrary servers. *)

(** One JSON-RPC notification to the server for [(language, workspace_root)],
    with the server started if needed. A notification has no answer, so the
    [unit] says it was written, not that the server acted on it. *)
val notify
  :  t
  -> language:Lsp_process_manager.language
  -> workspace_root:string
  -> method_:string
  -> params:Yojson.Safe.t
  -> (unit, error) result

module For_testing : sig
  (** Await an answer under a deadline. An answer that arrived as the window
      closed stands (see [Watched_work]); the timeout [Error] is the result
      only when none had. Takes the clock so it is exercised with a mock
      clock, not the whole pool. *)
  val await_answer :
    clock:float Eio.Time.clock_ty Eio.Resource.t ->
    timeout:float ->
    what:string ->
    ('a, failure) result Eio.Promise.t ->
    ('a, failure) result
end
