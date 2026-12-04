(** A pool of language servers, one per [(lang_id, workspace_root)] pair.
    See [lsp_workspace_pool.mli] for why the root is in the key. *)

type key = Lsp_process_manager.language * string (* language, workspace_root *)

type stage =
  | Writing
  | Awaiting_answer

type failure =
  | Server_not_started of Lsp_process_manager.spawn_error
  | Request_timed_out of
      { what : string
      ; stage : stage
      ; after_sec : float
      }
  | Server_output_ended
  | Server_write_failed of { reason : string }
  | Server_disconnected of { reason : string }
  | Server_answered_error of { message : string }

type error =
  | Server_unavailable of
      { lang_id : string
      ; command : string
      }
  | Server_failed of
      { lang_id : string
      ; failure : failure
      }

let pp_failure fmt = function
  | Server_not_started err -> Lsp_process_manager.pp_spawn_error fmt err
  | Request_timed_out { what; stage = Writing; after_sec } ->
    Fmt.pf fmt "%s write timed out after %.0fs" what after_sec
  | Request_timed_out { what; stage = Awaiting_answer; after_sec } ->
    Fmt.pf fmt "%s timed out after %.0fs" what after_sec
  | Server_output_ended -> Fmt.string fmt "the server's output ended"
  | Server_write_failed { reason } -> Fmt.pf fmt "writing to the server failed: %s" reason
  | Server_disconnected { reason } -> Fmt.string fmt reason
  | Server_answered_error { message } -> Fmt.string fmt message
;;

let pp_error fmt = function
  | Server_unavailable { lang_id; command } ->
    Fmt.pf fmt "language server for %s is not installed: %s not on PATH" lang_id command
  | Server_failed { lang_id; failure } ->
    Fmt.pf fmt "language server %s: %a" lang_id pp_failure failure
;;

let failure_of_stop = function
  | Lsp_message_router.Output_ended -> Server_output_ended
  | Lsp_message_router.Reader_failed reason -> Server_disconnected { reason }
;;

let failure_of_request = function
  | Lsp_message_router.Answered_error message -> Server_answered_error { message }
  | Lsp_message_router.Disconnected { lang_id = _; stop = Lsp_message_router.Output_ended } ->
    Server_output_ended
  | Lsp_message_router.Disconnected { lang_id = _; stop = Lsp_message_router.Reader_failed _ }
    as failure ->
    Server_disconnected { reason = Lsp_message_router.request_failure_to_string failure }
;;

(* [initialize] is the one request whose timeout this pool owns — the same 10s
   [Server_ide_lsp_proxy]'s [Lsp_proxy_limits] gives it. *)
let initialize_timeout_sec = 10.0

(* Transport writes and answer/analysis observations use this request window.
   It bounds a stalled peer, not cumulative turn time or work. The proxy's
   dashboard client owns its own transport request policy. *)
let request_timeout_sec = 30.0

(* [Lsp_message_router] correlates answers by JSON-RPC id; [client_id] only tags
   the pending entry for fan-out to a WebSocket client, which this pool has
   none of. *)
let pool_client_id = -1

type document_readiness = Open_notification | Versioned_diagnostics
type analysis_waiter = {
  process : Lsp_process_manager.lsp_process;
  uri : string;
  version : int;
  promise : (unit, failure) result Eio.Promise.t;
  resolver : (unit, failure) result Eio.Promise.u;
}

(* Where the pool's servers come from. A pool that spawns starts one per
   (language, root) on first use. A pool over a borrowed session holds the one
   process [with_borrowed] installed and starts nothing: the server runs where
   the lender put it, and a missing entry means that session has ended. *)
type source =
  | Spawns of
      { proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t
      ; commands : Lsp_process_manager.servers (* which command starts each language *)
      }
  | Holds_borrowed of
      { key : Lsp_process_manager.language * string
      ; proc : Lsp_process_manager.lsp_process
      }

type t =
  { sw : Eio.Switch.t
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  ; source : source
  ; router : Lsp_message_router.t
  ; table_mutex : Eio.Mutex.t (* guards [servers] and [spawn_locks] *)
  ; servers : (key, Lsp_process_manager.lsp_process) Hashtbl.t
  ; spawn_locks : (key, Eio.Mutex.t) Hashtbl.t
  ; document_versions : int Atomic.t
  ; document_locks : (key * string, Eio.Mutex.t) Hashtbl.t
  ; analysis_locks : (key, Eio.Mutex.t) Hashtbl.t
  ; mutable analysis_waiters : analysis_waiter list
  }

let create ~sw ~clock ~source =
  { sw
  ; clock
  ; source
  ; router = Lsp_message_router.create ()
  ; table_mutex = Eio.Mutex.create ()
  ; servers = Hashtbl.create 8
  ; spawn_locks = Hashtbl.create 8
  ; document_versions = Atomic.make 1
  ; document_locks = Hashtbl.create 8
  ; analysis_locks = Hashtbl.create 8
  ; analysis_waiters = []
  }
;;

(* Table reads and writes are short and must not be abandoned half-done, so
   they hold the mutex with [~protect:true]. Spawning does not — see
   [spawn_locked]. *)
let with_table t f = Eio.Mutex.use_rw ~protect:true t.table_mutex f
let find t key = with_table t (fun () -> Hashtbl.find_opt t.servers key)
(* Under the table lock, which [forget] also takes after the reader records
   its stop: a process is either refused here or forgotten after. *)
let install t key (proc : Lsp_process_manager.lsp_process) =
  with_table t (fun () ->
    match Atomic.get proc.reader_state with
    | Lsp_process_manager.Stopped stop -> Error stop
    | Lsp_process_manager.Reading -> Ok (Hashtbl.replace t.servers key proc))

(* The response reader calls this when the server's stdout ends. Without it a
   dead server stays in the table and every later question waits out
   [request_timeout_sec] against a process that will never answer. *)
let forget t ((language, workspace_root) as key) ~proc ~failure =
  with_table t (fun () ->
    (match Hashtbl.find_opt t.servers key with
     | Some current when current == proc -> Hashtbl.remove t.servers key
     | None | Some _ -> ());
    let failed,remaining=List.partition (fun waiter -> waiter.process == proc) t.analysis_waiters in
    t.analysis_waiters <- remaining;
    List.iter (fun waiter -> Eio.Promise.resolve waiter.resolver (Error failure)) failed);
  Log.Server.info
    "LSP pool dropped %s for %s: %s"
    (Lsp_process_manager.lang_id_of_language language)
    workspace_root
    (Fmt.str "%a" pp_failure failure)
;;

let spawn_lock_for t key =
  with_table t (fun () ->
    match Hashtbl.find_opt t.spawn_locks key with
    | Some lock -> lock
    | None ->
      let lock = Eio.Mutex.create () in
      Hashtbl.replace t.spawn_locks key lock;
      lock)
;;

let document_lock_for t key =
  with_table t (fun () ->
    match Hashtbl.find_opt t.document_locks key with
    | Some lock -> lock
    | None ->
      let lock=Eio.Mutex.create () in
      Hashtbl.add t.document_locks key lock;
      lock)
;;

let analysis_lock_for t key =
  with_table t (fun () ->
    match Hashtbl.find_opt t.analysis_locks key with
    | Some lock -> lock
    | None ->
      let lock=Eio.Mutex.create () in
      Hashtbl.add t.analysis_locks key lock;
      lock)
;;

let observe_analysis t proc ~method_ params =
  let field fields name = match List.filter (fun (key,_) -> String.equal key name) fields with
    | [_,value] -> Some value | [] | _ :: _ :: _ -> None in
  match method_,params with
  | "textDocument/publishDiagnostics", `Assoc fields ->
    (match field fields "uri",field fields "version",field fields "diagnostics" with
     | Some (`String uri),Some (`Int version),Some (`List _) ->
       with_table t (fun () ->
         let ready,remaining=List.partition (fun waiter ->
           waiter.process == proc && Lsp_uri.same_local_document waiter.uri uri
           && waiter.version=version)
           t.analysis_waiters in
         t.analysis_waiters <- remaining;
         List.iter (fun waiter -> Eio.Promise.resolve waiter.resolver (Ok ())) ready)
     | _ -> ())
  | _ -> ()
;;

(* An answer that arrived as the window closed is the answer; the window's
   verdict stands only when none had. *)
let await_within ~clock ~timeout ~what work =
  Watched_work.run
    ~watcher:(fun () ->
      Eio.Time.sleep clock timeout;
      Error (Request_timed_out { what; stage = Awaiting_answer; after_sec = timeout }))
    work
;;

let await_answer ~clock ~timeout ~what promise =
  await_within ~clock ~timeout ~what (fun () -> Eio.Promise.await promise)
;;

let await_request ~clock ~timeout ~what (promise, cancel_pending) =
  Fun.protect
    ~finally:cancel_pending
    (fun () -> await_within ~clock ~timeout ~what (fun () ->
      Eio.Promise.await promise |> Result.map_error failure_of_request))
;;

(* A frame the server has not taken within [timeout] retires the process. A
   deadline that fires mid-frame closes the transport already. One that fires
   while this write still waits for [write_mutex] leaves it open. The holder
   is then an answer to a server request, which has no deadline of its own,
   stuck on the same unread stdin: once a process is installed, every write
   here and the didClose in [ask_document] use [request_timeout_sec], and
   [Eio.Mutex] hands the lock over in arrival order, so every pool write
   queued ahead of this one has an earlier deadline. Retiring ends the
   reader, which drops the process from the table and rejects what it owned;
   the next [ensure] starts anew. *)
let transmit t proc ~timeout ~what f =
  try Ok (Eio.Time.with_timeout_exn t.clock timeout f) with
  | Eio.Time.Timeout ->
    Lsp_process_manager.shutdown proc;
    Error (Request_timed_out { what; stage = Writing; after_sec = timeout })
  | Eio.Io _ as exn -> Error (Server_write_failed { reason = Printexc.to_string exn })
  | End_of_file -> Error (Server_write_failed { reason = "the server closed its input" })
  | Lsp_process_manager.Closed_transport ->
    Error (Server_disconnected { reason = "Language server transport is closed" })
;;

(* NDT-OK: the pid is what it is for — LSP has the server watch this process
   and exit when it goes, which is the only teardown left if masc dies before
   [close] or the switch runs. Nothing branches on the value; it leaves for
   the server and never comes back. A borrowed session's server runs where
   this pid does not exist, so it gets [null]; its stdin closing when the
   lender's session ends is its teardown (RFC keeper-lsp-runs-inside-the-
   sandbox D2). *)
let process_id_of (proc : Lsp_process_manager.lsp_process) =
  match proc.session with
  | Lsp_process_manager.Host_process _ -> `Int (Unix.getpid ())
  | Lsp_process_manager.Borrowed _ -> `Null
;;

let initialize_params ~workspace_root proc =
  `Assoc
    [ "rootUri", `String (Lsp_uri.file_uri_of_path workspace_root)
    ; "rootPath", `String workspace_root
    ; "processId", process_id_of proc
    ; "capabilities", `Assoc ["textDocument",`Assoc ["publishDiagnostics",`Assoc
        ["versionSupport",`Bool true]
        (* An outline read as the tree the server knows, not a flat list
           whose nesting only survives in container names. Every kind is
           named: a client that names none is held to kinds 1-18, and a
           server then sends a struct as a class. *)
      ; "documentSymbol",`Assoc ["hierarchicalDocumentSymbolSupport",`Bool true
          ; "symbolKind",`Assoc ["valueSet",`List (List.init 26 (fun i -> `Int (i + 1)))]]]]
    ]
;;

(* Any exit that is not a successful install — an error, a timeout, or a Keeper
   turn cancelled mid-[initialize] — tears the process down here.
   [Lsp_process_manager.spawn] binds it to the pool's switch, which lives as
   long as the server, so nothing else reclaims it (#21546). The teardown
   handles its own exceptions so it cannot replace the exception on its way
   out. *)
let discard_unless_installed proc installed =
  if not !installed
  then (
    try Lsp_process_manager.shutdown proc with
    | exn -> (* cancel-guard-ok: this is the teardown for a cancelled install, and raising here abandons the process it exists to reclaim *)
      Log.Server.debug
        "LSP pool teardown for %s raised: %s"
        proc.Lsp_process_manager.lang_id
        (Printexc.to_string exn))
;;

(* Reads the process's output, runs [initialize] → [initialized], and installs
   it under [key]. Whatever does not end installed is shut down. *)
let initialize_and_install t ~key ~lang_id ~workspace_root proc =
  let installed = ref false in
  Fun.protect
    ~finally:(fun () -> discard_unless_installed proc installed)
    (fun () ->
      Lsp_message_router.start_response_reader
        ~sw:t.sw
        t.router
        proc
        ~on_exit:(Some (fun ~stop -> forget t key ~proc ~failure:(failure_of_stop stop)))
        ~on_notification:(fun ~client_id:_ ~method_ params ->
          observe_analysis t proc ~method_ params);
      let sent = transmit t proc ~timeout:initialize_timeout_sec ~what:"initialize" (fun () ->
        Lsp_message_router.send_request_cancellable
          t.router
          proc
          ~method_:"initialize"
          ~params:(initialize_params ~workspace_root proc)
          ~client_id:pool_client_id)
      in
      let initialized=Result.bind sent (fun req ->
        await_request ~clock:t.clock ~timeout:initialize_timeout_sec ~what:"initialize" req) in
      match initialized
      with
      | Error failure -> Error (Server_failed { lang_id; failure })
      | Ok _capabilities ->
        let sent=transmit t proc ~timeout:initialize_timeout_sec ~what:"initialized" (fun () ->
          Lsp_message_router.send_notification
          t.router
          proc
          ~method_:"initialized"
          ~params:(`Assoc [])) in
        match sent with
        | Error failure -> Error (Server_failed {lang_id;failure})
        | Ok () ->
        match install t key proc with
        | Error stop -> Error (Server_failed { lang_id; failure = failure_of_stop stop })
        | Ok () ->
        installed := true;
        Log.Server.info "LSP pool started %s for %s" lang_id workspace_root;
        Ok proc)
;;

let start_locked t ~key ~language ~workspace_root ~proc_mgr ~commands =
  let lang_id = Lsp_process_manager.lang_id_of_language language in
  match
    Lsp_process_manager.spawn ~sw:t.sw ~servers:commands ~lang_id ~workspace_root proc_mgr
  with
  | Error err -> Error (Server_failed { lang_id; failure = Server_not_started err })
  | Ok proc -> initialize_and_install t ~key ~lang_id ~workspace_root proc
;;

let ensure t ~language ~workspace_root =
  (* [Lsp_process_manager.spawn] answers [Command_not_found] both when nothing
     is mapped and when the mapped command is missing, telling the two apart
     only by which string it carries. The pool cannot be asked the first
     question — [language] is a variant — and answers the second here, so a
     caller never has to read a string to learn which happened. *)
  let lang_id = Lsp_process_manager.lang_id_of_language language in
  let key = language, workspace_root in
  match t.source with
  | Holds_borrowed { key = lent_key; proc = lent } ->
    (match find t key with
     | Some proc -> Ok proc
     | None ->
       (* The lent server was installed and then forgotten: say why its
          reader stopped rather than that nothing is here. *)
       let failure =
         match Atomic.get lent.Lsp_process_manager.reader_state with
         | Lsp_process_manager.Stopped stop when lent_key = key -> failure_of_stop stop
         | Lsp_process_manager.Stopped _ | Lsp_process_manager.Reading ->
           Server_disconnected
             { reason = "the borrowed session holds no live server for this language and root" }
       in
       Error (Server_failed { lang_id; failure }))
  | Spawns { proc_mgr; commands } ->
    let command, _argv = commands language in
    if not (Executable_path.path_has_executable command)
    then Error (Server_unavailable { lang_id; command })
    else (
      match find t key with
      | Some proc -> Ok proc
      | None ->
        (* [~protect:true]: [initialize] can take seconds, and cancellation used
           to be delivered mid-initialize under [~protect:false], leaving this
           spawn lock locked forever — every later [ensure] for the workspace
           hung. Deferring cancellation lets the cancelled caller finish the
           initialize it started, so the ready server is installed and the next
           caller reuses it instead of paying the seconds again. [await_answer]
           bounds the wait with [initialize_timeout_sec]. *)
        Eio.Mutex.use_rw ~protect:true (spawn_lock_for t key) (fun () ->
          match find t key with
          | Some proc -> Ok proc (* another caller won the race *)
          | None -> start_locked t ~key ~language ~workspace_root ~proc_mgr ~commands))
;;

let ask t ~language ~workspace_root ~method_ ~params =
  match ensure t ~language ~workspace_root with
  | Error _ as err -> err
  | Ok proc ->
    let sent=transmit t proc ~timeout:request_timeout_sec ~what:method_ (fun () ->
      Lsp_message_router.send_request_cancellable t.router proc ~method_ ~params ~client_id:pool_client_id)
    in
    let answered=Result.bind sent (fun req ->
      await_request ~clock:t.clock ~timeout:request_timeout_sec ~what:method_ req) in
    (match answered with
     | Error failure ->
       Error
         (Server_failed
            { lang_id = Lsp_process_manager.lang_id_of_language language; failure })
     | Ok json -> Ok json)
;;

let notify t ~language ~workspace_root ~method_ ~params =
  match ensure t ~language ~workspace_root with
  | Error _ as err -> err
  | Ok proc ->
    transmit t proc ~timeout:request_timeout_sec ~what:method_ (fun () ->
      Lsp_message_router.send_notification t.router proc ~method_ ~params)
    |> Result.map_error (fun failure -> Server_failed
      {lang_id=Lsp_process_manager.lang_id_of_language language;failure})
;;

let ask_document t ~language ~workspace_root ~uri ~text ~readiness ~method_ ~params =
  (* The scope below restores protocol ownership before unlocking even when
     cancelled, so a failed observation must not poison subsequent reads. *)
  let run () = Eio.Mutex.use_ro (document_lock_for t ((language,workspace_root),uri)) (fun () ->
    match ensure t ~language ~workspace_root with
    | Error _ as error -> error
    | Ok proc ->
      let lang_id=Lsp_process_manager.lang_id_of_language language in
      let failed failure=Error (Server_failed {lang_id;failure}) in
      let version=Atomic.fetch_and_add t.document_versions 1 in
      Eio.Switch.run (fun sw ->
        let waiter=match readiness with
          | Open_notification -> None
          | Versioned_diagnostics ->
            let promise,resolver=Eio.Promise.create () in
            let waiter={process=proc;uri;version;promise;resolver} in
            with_table t (fun () -> t.analysis_waiters <- waiter :: t.analysis_waiters);
            Some waiter in
        Eio.Switch.on_release sw (fun () ->
          with_table t (fun () -> t.analysis_waiters <-
            List.filter (fun current ->
              not (current.process == proc && current.version=version)) t.analysis_waiters);
          (* Close only the owned process. A blocked close uses the existing
             transport deadline, then retires that process rather than holding
             a cancelled scope or handing an open document to the next owner. *)
          try Eio.Time.with_timeout_exn t.clock request_timeout_sec (fun () ->
            Lsp_message_router.send_notification t.router proc
              ~method_:"textDocument/didClose" ~params:(`Assoc ["textDocument",`Assoc ["uri",`String uri]]))
          with exn -> (* cancel-guard-ok: release-only teardown; no work resumes *)
            forget t (language,workspace_root) ~proc
              ~failure:(Server_disconnected { reason = Printexc.to_string exn });
            Lsp_process_manager.shutdown proc;
            Log.Server.debug "LSP document close for %s failed: %s" lang_id (Printexc.to_string exn));
        let opened=transmit t proc ~timeout:request_timeout_sec ~what:"textDocument/didOpen" (fun () ->
          Lsp_message_router.send_notification t.router proc ~method_:"textDocument/didOpen"
          ~params:(`Assoc ["textDocument",`Assoc ["uri",`String uri;"languageId",`String lang_id;
            "version",`Int version;"text",`String text]])) in
        let ready=Result.bind opened (fun () -> match waiter with
          | None -> Ok ()
          | Some waiter -> await_answer ~clock:t.clock ~timeout:request_timeout_sec
              ~what:"versioned document analysis" waiter.promise) in
        match ready with
        | Error failure -> failed failure
        | Ok () ->
          let sent=transmit t proc ~timeout:request_timeout_sec ~what:method_ (fun () ->
            Lsp_message_router.send_request_cancellable t.router proc ~method_ ~params ~client_id:pool_client_id) in
          let answered=Result.bind sent (fun req ->
            await_request ~clock:t.clock ~timeout:request_timeout_sec ~what:method_ req) in
          match answered with
          | Ok json -> Ok json
          | Error failure -> failed failure)) in
  match readiness with
  | Open_notification -> run ()
  | Versioned_diagnostics ->
    (* Pyright holds one active References cancellation source per process.
       Keep these reads serial so another URI cannot cancel the first one. *)
    Eio.Mutex.use_ro (analysis_lock_for t (language,workspace_root)) run
;;

(* Shuts every held server down. Closing the pipes is what ends the stderr
   drain and the response reader; the switch cannot do it, because it releases
   after it has waited for exactly those fibers. *)
let close t =
  let held =
    Eio.Mutex.use_rw ~protect:true t.table_mutex (fun () ->
      let held = Hashtbl.fold (fun _key proc acc -> proc :: acc) t.servers [] in
      Hashtbl.reset t.servers;
      Hashtbl.reset t.spawn_locks;
      Hashtbl.reset t.document_locks;
      Hashtbl.reset t.analysis_locks;
      let waiters=t.analysis_waiters in
      t.analysis_waiters <- [];
      List.iter (fun waiter -> Eio.Promise.resolve waiter.resolver
        (Error (Server_disconnected { reason = "Language server pool closed" }))) waiters;
      held)
  in
  List.iter
    (fun proc ->
      try Lsp_process_manager.shutdown proc with
      | exn -> (* cancel-guard-ok: the table is already reset, so raising on the first process abandons every one after it *)
        Log.Server.debug
          "LSP pool close for %s raised: %s"
          proc.Lsp_process_manager.lang_id
          (Printexc.to_string exn))
    held
;;

let with_pool ~clock ~proc_mgr ~servers f =
  Eio.Switch.run (fun sw ->
    let t = create ~sw ~clock ~source:(Spawns { proc_mgr; commands = servers }) in
    Fun.protect
      ~finally:(fun () -> Eio.Cancel.protect (fun () -> close t))
      (fun () -> f t))
;;

let with_borrowed ~clock ~language ~workspace_root ~to_server ~from_server f =
  let lang_id = Lsp_process_manager.lang_id_of_language language in
  let key = language, workspace_root in
  let proc = Lsp_process_manager.borrowed ~lang_id ~to_server ~from_server in
  Eio.Switch.run (fun sw ->
    let t = create ~sw ~clock ~source:(Holds_borrowed { key; proc }) in
    Fun.protect
      ~finally:(fun () -> Eio.Cancel.protect (fun () -> close t))
      (fun () ->
        match initialize_and_install t ~key ~lang_id ~workspace_root proc with
        | Error error -> Error error
        | Ok _installed -> Ok (f t)))
;;

module For_testing = struct
  let await_answer = await_answer
end
