open Alcotest

module Sse = Masc.Sse
module Session = Masc.Session

let run_domains_together count fn =
  let ready = Atomic.make 0 in
  let go = Atomic.make false in
  let domains =
    List.init count (fun index ->
      Domain.spawn (fun () ->
        ignore (Atomic.fetch_and_add ready 1);
        while not (Atomic.get go) do
          Domain.cpu_relax ()
        done;
        fn index))
  in
  while Atomic.get ready < count do
    Domain.cpu_relax ()
  done;
  Atomic.set go true;
  List.iter Domain.join domains

let with_test_workspace f =
  let workspace = Masc_test_deps.setup_test_workspace () in
  let auth = Masc_test_deps.sse_credential "sse-test-agent" in
  Fun.protect
    ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace workspace)
    (fun () -> f ~workspace ~credential:auth)

let register_exn ?kind ?(on_disconnect = ignore) ~credential:auth session_id ~last_event_id =
  (* Pre-create the MCP session so registration validates an existing
     session rather than auto-bootstrapping one (security/sse-auth-validation). *)
  let (_ : Session.McpSessionStore.mcp_session) =
    Session.McpSessionStore.get_or_create ~id:session_id ()
  in
  match Sse.register ~may_read:(fun _ -> true) ?kind ~on_disconnect ~credential:auth session_id ~last_event_id with
  | Ok result -> result
  | Error e ->
      fail
        (Printf.sprintf "Sse.register failed: %s"
           (Sse.registration_error_to_string e))

let test_unregister_if_current () =
  with_test_workspace (fun ~workspace:_ ~credential:auth ->
    let open Masc.Sse in
    let session_id = "test_session" in
    let _noop _ = () in

    let (id1, _) = register_exn ~credential:auth session_id ~last_event_id:0 in
    check bool "registered" true (exists session_id);

    (* Re-register same session_id (simulates reconnect) *)
    let (id2, _) = register_exn ~credential:auth session_id ~last_event_id:0 in
    check bool "still registered" true (exists session_id);

    (* Old connection cleanup must not unregister the new connection *)
    unregister_if_current session_id id1;
    check bool "new connection survives old cleanup" true (exists session_id);

    (* Current connection cleanup should unregister *)
    unregister_if_current session_id id2;
    check bool "unregistered" false (exists session_id);
    ())

let test_cleanup_stale_respects_touch () =
  with_test_workspace (fun ~workspace:_ ~credential:auth ->
    let open Masc.Sse in
    let stale_sid = "stale_session_" ^ string_of_int (Random.int 1000000) in
    let alive_sid = "alive_session_" ^ string_of_int (Random.int 1000000) in
    let _noop _ = () in
    let (_id1, _) = register_exn ~credential:auth stale_sid ~last_event_id:0 in
    let (_id2, _) = register_exn ~credential:auth alive_sid ~last_event_id:0 in

    Unix.sleepf 0.05;
    touch alive_sid;

    cleanup_stale ~max_age_s:0.02 ();
    check bool "stale removed" false (exists stale_sid);
    check bool "touched connection survives" true (exists alive_sid);

    unregister alive_sid;
    ())

let test_concurrent_register_unregister () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_test_workspace (fun ~workspace:_ ~credential:auth ->
    let open Masc.Sse in
    let n = 50 in
    let prefix = "conc_" ^ string_of_int (Random.int 1000000) ^ "_" in
    let _noop _ = () in
    let count_before = client_count () in
    (* N fibers register, then unregister concurrently.
       Switch.run waits for all forked fibers before returning. *)
    Eio.Switch.run (fun sw ->
      for i = 0 to n - 1 do
        Eio.Fiber.fork ~sw (fun () ->
          let sid = prefix ^ string_of_int i in
          let (_id, _) = register_exn ~credential:auth sid ~last_event_id:0 in
          Eio.Fiber.yield ();
          unregister sid)
      done);
    (* All fibers have completed — count should be restored *)
    let count_after = client_count () in
    check int "count restored" count_before count_after;
    ())

let test_client_count_linearized_under_domain_contention () =
  with_test_workspace (fun ~workspace:_ ~credential:auth ->
    let open Masc.Sse in
    let worker_count = 24 in
    let prefix = "count_linearized_" ^ string_of_int (Random.int 1_000_000) ^ "_" in
    let _noop _ = () in
    let session_id index = prefix ^ string_of_int index in
    let count_before = client_count () in
    Fun.protect
      ~finally:(fun () ->
        for index = 0 to worker_count - 1 do
          unregister (session_id index)
        done)
      (fun () ->
        run_domains_together worker_count (fun index ->
          ignore (register_exn ~credential:auth (session_id index) ~last_event_id:0));
        check int "count after concurrent register" (count_before + worker_count)
          (client_count ());
        run_domains_together worker_count (fun index ->
          unregister (session_id index));
        check int "count restored after concurrent unregister" count_before
          (client_count ()));
    ())

module Conn = Server_mcp_transport_http_conn

(* A connection over an in-memory httpun connection, as the transports
   publish one. Nothing reads it, so it stays open until it is closed. *)
let open_conn ~sw ~clock ~session_id ~client_id =
  let reqd_ref = ref None in
  let connection = Httpun.Server_connection.create (fun reqd -> reqd_ref := Some reqd) in
  let request = "GET /events HTTP/1.1\r\nHost: localhost\r\n\r\n" in
  let len = String.length request in
  ignore
    (Httpun.Server_connection.read connection (Bigstringaf.of_string request ~off:0 ~len) ~off:0 ~len
     : int);
  match !reqd_ref with
  | None -> fail "the in-memory connection parsed no request"
  | Some reqd ->
    let response =
      Server_sse_response.respond ~sw ~clock ~stalled_after_s:600.0
        (Masc.Http_reqd.of_httpun reqd) (Httpun.Response.create `OK)
    in
    Conn.make_sse_conn ~session_id ~client_id ~response ()

(* Registers and publishes a connection the way the SSE transports do, with
   [Conn.stop_removed_sse_conn] as its hook. [before_close] runs inside the
   hook: after the registry removed the client, before anything is closed. *)
let connect ~sw ~clock ~credential:auth ?(before_close = fun () -> ()) session_id =
  ignore (Session.McpSessionStore.get_or_create ~id:session_id ());
  let owned = Atomic.make None in
  let on_disconnect removal =
    before_close ();
    Conn.stop_removed_sse_conn ~session_id owned removal
  in
  match
    Sse.register_with_client ~may_read:(fun _ -> true) ~kind:Sse.Observer ~on_disconnect ~credential:auth session_id
      ~last_event_id:0
  with
  | Error e -> fail (Sse.registration_error_to_string e)
  | Ok (client, _) ->
    let info = open_conn ~sw ~clock ~session_id ~client_id:client.Sse.id in
    check bool "connection published" true (Conn.register_sse_conn_if_newer ~session_id ~info);
    Atomic.set owned (Some info);
    client.Sse.id, info

(* #47514. The registry removes A, then runs A's hook. A reconnect under A's
   session id lands first, as B. The hook closes A only: B keeps the session's
   client and its published connection. The session's connect guard is
   cleared, as it was when the transport stopped the session by id. *)
let test_successor_survives_removal ~prepare ~remove () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_test_workspace (fun ~workspace:_ ~credential:auth ->
    Eio.Switch.run @@ fun sw ->
    let clock = Eio.Stdenv.clock env in
    ignore (Sse.close_all_clients () : int);
    let session_id = "successor-" ^ string_of_int (Random.bits ()) in
    let successor = ref None in
    let reconnect () =
      if Option.is_none !successor then
        successor := Some (connect ~sw ~clock ~credential:auth session_id)
    in
    let _, removed = connect ~sw ~clock ~credential:auth ~before_close:reconnect session_id in
    let others = prepare ~credential:auth session_id in
    Fun.protect ~finally:(fun () -> List.iter Sse.unregister (session_id :: others))
      (fun () ->
        check bool "the guard admits the first connect" true
          (Result.is_ok (Conn.check_sse_connect_guard session_id));
        check bool "the guard holds back a second connect" true
          (Result.is_error (Conn.check_sse_connect_guard session_id));
        remove ~credential:auth session_id;
        match !successor with
        | None -> fail "no successor registered inside the removal hook"
        | Some (successor_id, next) ->
          check bool "the removed connection closed" true (Atomic.get removed.Conn.closed);
          check bool "the successor connection stays open" false
            (Atomic.get next.Conn.closed);
          check bool "the successor stays published" true
            (Conn.is_active_sse_session session_id);
          check (option int) "the session's client is the successor" (Some successor_id)
            (Option.map (fun (client : Sse.client) -> client.id)
               (Sse.SMap.find_opt session_id (Atomic.get Sse.clients).entries));
          check bool "the removal cleared the session's guard" true
            (Result.is_ok (Conn.check_sse_connect_guard session_id))))

let no_others ~credential:_ _session_id = []

let remove_idle ~credential:_ _session_id =
  Unix.sleepf 0.05;
  Sse.cleanup_stale ~max_age_s:0.02 ()

let newcomer session_id = session_id ^ "-newcomer"

(* The removed connection is the oldest. The fillers bring the registry to
   the cap, so the newcomer evicts it. *)
let fill_to_cap ~credential:auth session_id =
  Unix.sleepf 0.01;
  newcomer session_id
  :: List.init (Sse.max_clients - Sse.client_count ()) (fun index ->
    let filler = session_id ^ "-filler-" ^ string_of_int index in
    ignore (register_exn ~credential:auth filler ~last_event_id:0);
    filler)

let evict_at_cap ~credential:auth session_id =
  ignore (register_exn ~credential:auth (newcomer session_id) ~last_event_id:0)

let () =
  run "sse"
    [
      ("unregister_if_current", [test_case "guards reconnect" `Quick test_unregister_if_current]);
      ("cleanup_stale", [test_case "uses idle time" `Quick test_cleanup_stale_respects_touch]);
      ("removal_hook", [
        test_case "idle cleanup keeps a reconnected successor" `Quick
          (test_successor_survives_removal ~prepare:no_others ~remove:remove_idle);
        test_case "cap eviction keeps a reconnected successor" `Quick
          (test_successor_survives_removal ~prepare:fill_to_cap ~remove:evict_at_cap);
      ]);
      ("concurrency", [
        test_case "concurrent register/unregister" `Quick test_concurrent_register_unregister;
        test_case "client_count linearized under domain contention" `Quick
          test_client_count_linearized_under_domain_contention;
      ]);
    ]
