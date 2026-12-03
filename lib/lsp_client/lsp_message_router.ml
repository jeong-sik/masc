(** LSP Message Router — route JSON-RPC messages between WebSocket clients
    and LSP server processes.

    Maintains ID mapping between client request IDs and server-side sequential
    IDs, and resolves [Eio.Promise.t] values when responses arrive. *)

type reader_stop = Lsp_process_manager.reader_stop =
  | Output_ended
  | Reader_failed of string

let reader_stop_of_exn = function
  | End_of_file -> Output_ended
  | exn -> Reader_failed (Printexc.to_string exn)
;;

let reader_stop_to_string = function
  | Output_ended -> Printexc.to_string End_of_file
  | Reader_failed reason -> reason
;;

type request_failure =
  | Answered_error of string
  | Disconnected of
      { lang_id : string
      ; stop : reader_stop
      }

let request_failure_to_string = function
  | Answered_error message -> message
  | Disconnected { lang_id; stop } ->
    Printf.sprintf "LSP process %s disconnected: %s" lang_id (reader_stop_to_string stop)
;;

type pending_request =
  { process : Lsp_process_manager.lsp_process
  ; client_id : int
  ; method_ : string
  ; promise : (Yojson.Safe.t, request_failure) result Eio.Promise.t
  ; resolver : (Yojson.Safe.t, request_failure) result Eio.Promise.u
  }

type t =
  { next_server_id : int Atomic.t
  ; pending : (int, pending_request) Hashtbl.t
  ; mutex : Eio.Mutex.t
    (** Guards [pending]. [send_request], [resolve_pending], and [stop_reading]
        may run on different Eio fibers, so every access to the hash table must
        be serialized. *)
  }

let create () : t =
  { next_server_id = Atomic.make 1
  ; pending = Hashtbl.create 16
  ; mutex = Eio.Mutex.create ()
  }
;;

(** Allocate a fresh server-side JSON-RPC ID. *)
let alloc_server_id (router : t) : int =
  Atomic.fetch_and_add router.next_server_id 1
;;

(** Build a JSON-RPC request object. *)
let build_request (id : int) (method_ : string) (params : Yojson.Safe.t) =
  `Assoc
    [ "jsonrpc", `String "2.0"
    ; "id", `Int id
    ; "method", `String method_
    ; "params", params
    ]
;;

(** Build a JSON-RPC notification (no ID). *)
let build_notification (method_ : string) (params : Yojson.Safe.t) =
  `Assoc [ "jsonrpc", `String "2.0"; "method", `String method_; "params", params ]
;;

(** Send a JSON-RPC request to the LSP server process.
    Returns a [Promise.t] that resolves when the response arrives and a
    cancel-safe cleanup thunk that drops the pending entry if the caller
    times out or is cancelled. *)
let send_request_cancellable
      (router : t)
      (proc : Lsp_process_manager.lsp_process)
      ~method_
      ~params
      ~(client_id : int)
  : (Yojson.Safe.t, request_failure) result Eio.Promise.t * (unit -> unit)
  =
  let server_id = alloc_server_id router in
  let request_json = build_request server_id method_ params in
  let payload = Yojson.Safe.to_string request_json in
  let promise, resolver = Eio.Promise.create () in
  let remove_pending () =
    Eio.Cancel.protect (fun () ->
      Eio.Mutex.use_rw ~protect:true router.mutex (fun () ->
        Hashtbl.remove router.pending server_id))
  in
  (* Checked under the lock the reader holds while it records its stop and
     rejects what it owned, so a request is either rejected by the reader or
     refused here; none waits for an answer nothing reads. *)
  let registered =
    Eio.Mutex.use_rw ~protect:true router.mutex (fun () ->
      match Atomic.get proc.reader_state with
      | Lsp_process_manager.Stopped stop -> Error stop
      | Lsp_process_manager.Reading ->
        Hashtbl.add router.pending server_id { process=proc; client_id; method_; promise; resolver };
        Ok ())
  in
  match registered with
  | Error stop ->
    Eio.Promise.resolve resolver (Error (Disconnected { lang_id = proc.lang_id; stop }));
    promise, (fun () -> ())
  | Ok () ->
    (try Lsp_process_manager.write_message proc payload with
     | exn -> (* cancel-guard-ok: retire a possibly partial frame, then re-raise *)
       remove_pending ();
       Eio.Cancel.protect (fun () ->
         match Atomic.get proc.transport_state with
         | Closed -> Lsp_process_manager.shutdown proc
         | Open -> ());
       raise exn);
    promise, remove_pending
;;

(** Send a JSON-RPC request to the LSP server process.
    Returns a [Promise.t] that resolves when the response arrives. *)
let send_request router proc ~method_ ~params ~client_id =
  fst (send_request_cancellable router proc ~method_ ~params ~client_id)
;;

(** Send a JSON-RPC notification to the LSP server process.
    Notifications have no ID and expect no response. *)
let send_notification
      (_router : t)
      (proc : Lsp_process_manager.lsp_process)
      ~method_
      ~params
  =
  let notif_json = build_notification method_ params in
  let payload = Yojson.Safe.to_string notif_json in
  (* Framing is serialized on this physical process, never while holding the
     router's pending table lock or another server's write lock. *)
  try Lsp_process_manager.write_message proc payload with
  | exn -> (* cancel-guard-ok: a partial frame cannot be reused; no retry *)
    Eio.Cancel.protect (fun () ->
      match Atomic.get proc.transport_state with
      | Closed -> Lsp_process_manager.shutdown proc
      | Open -> ());
    raise exn
;;

(** Resolve a pending request by server ID. *)
let resolve_pending
      (router : t)
      ~proc
      (server_id : int)
      (result : (Yojson.Safe.t, request_failure) result)
  =
  Eio.Mutex.use_rw ~protect:true router.mutex @@ fun () ->
  match Hashtbl.find_opt router.pending server_id with
  | Some req when req.process == proc ->
    Hashtbl.remove router.pending server_id;
    Eio.Promise.resolve req.resolver result
  | None | Some _ -> Log.Server.warn "LSP router: response for unowned server_id %d" server_id
;;

(** Record that [proc]'s reader stopped and reject the requests it owned. A
    disconnected process cannot reject another workspace's requests. *)
let stop_reading (router : t) ~(proc : Lsp_process_manager.lsp_process) stop =
  Eio.Mutex.use_rw ~protect:true router.mutex @@ fun () ->
  Atomic.set proc.reader_state (Lsp_process_manager.Stopped stop);
  let failure = Disconnected { lang_id = proc.lang_id; stop } in
  let owned=Hashtbl.fold (fun id req acc ->
    if req.process == proc then (id,req)::acc else acc) router.pending [] in
  List.iter
    (fun (server_id,req) ->
       Hashtbl.remove router.pending server_id;
       Eio.Promise.resolve req.resolver (Error failure);
       Log.Server.debug
         "LSP router: rejecting pending %s (server_id=%d, client_id=%d)"
         req.method_
         server_id
         req.client_id)
    owned
;;

(** Answer one request the language server sent this client.

    The answer is written from its own fiber so the reader keeps draining the
    server's stdout. Another writer can hold [write_mutex] while the server's
    stdin is full; a server blocked on a full stdout reads no stdin, and a
    reader waiting behind that writer would never empty it. *)
let answer_server_request ~sw (proc : Lsp_process_manager.lsp_process) ~id request =
  let payload = Yojson.Safe.to_string (Lsp_jsonrpc.response ~id request) in
  Eio.Fiber.fork ~sw (fun () ->
    try Lsp_process_manager.write_message proc payload with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Lsp_process_manager.Closed_transport ->
      (* Already retired: its reader ends and rejects what it owned. *)
      ()
    | exn ->
      (* A partial frame cannot be reused. Retiring the process ends its
         reader, which rejects every request this process owned. *)
      Eio.Cancel.protect (fun () ->
        match Atomic.get proc.transport_state with
        | Closed -> Lsp_process_manager.shutdown proc
        | Open -> ());
      Log.Server.warn
        "LSP router: answer to a %s server request failed: %s"
        proc.lang_id
        (Printexc.to_string exn))
;;

(** Start a fiber that reads the LSP process stdout: it resolves pending
    request promises, answers the server's own requests and forwards
    notifications. *)
let start_response_reader
      ~sw
      (router : t)
      (proc : Lsp_process_manager.lsp_process)
      ~on_exit
      ~(on_notification : client_id:int -> method_:string -> Yojson.Safe.t -> unit)
  =
  let fiber_promise =
    Eio.Fiber.fork_promise ~sw (fun () ->
      try
        Lsp_process_manager.read_until_released proc @@ fun () ->
        while true do
          let raw = Lsp_process_manager.read_message proc.from_server in
          let json = Yojson.Safe.from_string raw in
          match Lsp_jsonrpc.parse json with
          | Ok (Lsp_jsonrpc.Response { id; outcome }) ->
            resolve_pending router ~proc id
              (Result.map_error (fun message -> Answered_error message) outcome)
          | Ok (Lsp_jsonrpc.Server_request { id; request }) ->
            answer_server_request ~sw proc ~id request
          | Ok (Lsp_jsonrpc.Notification { method_; params }) ->
            on_notification ~client_id:(-1) ~method_ params
          | Error reason ->
            Log.Server.warn "LSP router: unreadable message from %s: %s" proc.lang_id reason
        done
      with
      | exn -> (* cancel-guard-ok: the loop exits and the fiber ends here; cleanup runs under Cancel.protect so contended mutex locks never skip teardown *)
        let stop = reader_stop_of_exn exn in
        Log.Server.debug
          "LSP router: response reader for %s ended: %s"
          proc.lang_id
          (reader_stop_to_string stop);
        Eio.Cancel.protect (fun () ->
          stop_reading router ~proc stop;
          Option.iter (fun f -> f ~stop) on_exit))
  in
  Eio.Fiber.fork ~sw (fun () ->
    match Eio.Promise.await fiber_promise with
    | Ok () -> ()
    | Error exn ->
      Log.Server.warn
        "LSP router: response reader for %s crashed: %s"
        proc.lang_id
        (Printexc.to_string exn))
;;
