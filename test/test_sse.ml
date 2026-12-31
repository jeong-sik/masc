open Alcotest

module Sse = Masc.Sse
module Mcp_session_store = Masc.Mcp_session_store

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
  let auth = Masc_test_deps.gate_principal "sse-test-agent" in
  Fun.protect
    ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace workspace)
    (fun () -> f ~workspace ~principal:auth)

let register_exn ?kind ?(on_disconnect = ignore) ~principal:auth session_id ~last_event_id =
  (* Pre-create the MCP session so registration validates an existing
     session rather than auto-bootstrapping one (security/sse-auth-validation). *)
  Mcp_session_store.touch ~id:session_id ();
  match Sse.register ~may_read:(fun _ -> true) ?kind ~on_disconnect ~principal:auth session_id ~last_event_id with
  | Ok result -> result
  | Error e ->
      fail
        (Printf.sprintf "Sse.register failed: %s"
           (Sse.registration_error_to_string e))

let test_unregister_if_current () =
  with_test_workspace (fun ~workspace:_ ~principal:auth ->
    let open Masc.Sse in
    let session_id = "test_session" in
    let _noop _ = () in

    let (id1, _) = register_exn ~principal:auth session_id ~last_event_id:0 in
    check bool "registered" true (exists session_id);

    (* Re-register same session_id (simulates reconnect) *)
    let (id2, _) = register_exn ~principal:auth session_id ~last_event_id:0 in
    check bool "still registered" true (exists session_id);

    (* Old connection cleanup must not unregister the new connection *)
    unregister_if_current session_id id1;
    check bool "new connection survives old cleanup" true (exists session_id);

    (* Current connection cleanup should unregister *)
    unregister_if_current session_id id2;
    check bool "unregistered" false (exists session_id);
    ())

let test_cleanup_stale_respects_touch () =
  with_test_workspace (fun ~workspace:_ ~principal:auth ->
    let open Masc.Sse in
    let stale_sid = "stale_session_" ^ string_of_int (Random.int 1000000) in
    let alive_sid = "alive_session_" ^ string_of_int (Random.int 1000000) in
    let _noop _ = () in
    let (_id1, _) = register_exn ~principal:auth stale_sid ~last_event_id:0 in
    let (_id2, _) = register_exn ~principal:auth alive_sid ~last_event_id:0 in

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
  with_test_workspace (fun ~workspace:_ ~principal:auth ->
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
          let (_id, _) = register_exn ~principal:auth sid ~last_event_id:0 in
          Eio.Fiber.yield ();
          unregister sid)
      done);
    (* All fibers have completed — count should be restored *)
    let count_after = client_count () in
    check int "count restored" count_before count_after;
    ())

let test_client_count_linearized_under_domain_contention () =
  with_test_workspace (fun ~workspace:_ ~principal:auth ->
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
          ignore (register_exn ~principal:auth (session_id index) ~last_event_id:0));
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
let connect ~sw ~clock ~principal:auth ?(before_close = fun () -> ()) session_id =
  Mcp_session_store.touch ~id:session_id ();
  let owned = Atomic.make None in
  let on_disconnect removal =
    before_close ();
    Conn.stop_removed_sse_conn ~session_id owned removal
  in
  match
    Sse.register_with_client ~may_read:(fun _ -> true) ~kind:Sse.Observer ~on_disconnect ~principal:auth session_id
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
  with_test_workspace (fun ~workspace:_ ~principal:auth ->
    Eio.Switch.run @@ fun sw ->
    let clock = Eio.Stdenv.clock env in
    ignore (Sse.close_all_clients () : int);
    let session_id = "successor-" ^ string_of_int (Random.bits ()) in
    let successor = ref None in
    let reconnect () =
      if Option.is_none !successor then
        successor := Some (connect ~sw ~clock ~principal:auth session_id)
    in
    let _, removed = connect ~sw ~clock ~principal:auth ~before_close:reconnect session_id in
    let others = prepare ~principal:auth session_id in
    Fun.protect ~finally:(fun () -> List.iter Sse.unregister (session_id :: others))
      (fun () ->
        check bool "the guard admits the first connect" true
          (Result.is_ok (Conn.check_sse_connect_guard session_id));
        check bool "the guard holds back a second connect" true
          (Result.is_error (Conn.check_sse_connect_guard session_id));
        remove ~principal:auth session_id;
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

let no_others ~principal:_ _session_id = []

let remove_idle ~principal:_ _session_id =
  Unix.sleepf 0.05;
  Sse.cleanup_stale ~max_age_s:0.02 ()

let newcomer session_id = session_id ^ "-newcomer"

(* The removed connection is the oldest. The fillers bring the registry to
   the cap, so the newcomer evicts it. *)
let fill_to_cap ~principal:auth session_id =
  Unix.sleepf 0.01;
  newcomer session_id
  :: List.init (Sse.max_clients - Sse.client_count ()) (fun index ->
    let filler = session_id ^ "-filler-" ^ string_of_int index in
    ignore (register_exn ~principal:auth filler ~last_event_id:0);
    filler)

let evict_at_cap ~principal:auth session_id =
  ignore (register_exn ~principal:auth (newcomer session_id) ~last_event_id:0)

(* One agent connects past the cap over and over. The stream another agent
   opened first is the oldest of all, and it stays. *)
let test_cap_spares_another_agent () =
  with_test_workspace (fun ~workspace:_ ~principal:busy ->
    ignore (Sse.close_all_clients () : int);
    let quiet = Masc_test_deps.gate_principal "sse-quiet-agent" in
    let late = Masc_test_deps.gate_principal "sse-late-agent" in
    let name index = "cap-busy-" ^ string_of_int index in
    let past = 3 in
    let sessions =
      "cap-quiet" :: "cap-late" :: List.init (Sse.max_clients + past) name
    in
    Fun.protect ~finally:(fun () -> List.iter Sse.unregister sessions) (fun () ->
      ignore (register_exn ~principal:quiet "cap-quiet" ~last_event_id:0);
      Unix.sleepf 0.01;
      ignore (register_exn ~principal:busy (name 0) ~last_event_id:0);
      Unix.sleepf 0.01;
      for index = 1 to Sse.max_clients - 2 do
        ignore (register_exn ~principal:busy (name index) ~last_event_id:0)
      done;
      check int "the registry is full" Sse.max_clients (Sse.client_count ());
      for index = Sse.max_clients - 1 to Sse.max_clients - 2 + past do
        ignore (register_exn ~principal:busy (name index) ~last_event_id:0)
      done;
      check bool "the other agent keeps its stream" true (Sse.exists "cap-quiet");
      check bool "the busy agent gave up its oldest" false (Sse.exists (name 0));
      check int "the cap holds" Sse.max_clients (Sse.client_count ());
      ignore (register_exn ~principal:late "cap-late" ~last_event_id:0);
      check bool "a third agent gets in" true (Sse.exists "cap-late");
      check bool "and not in place of the one with one stream" true
        (Sse.exists "cap-quiet");
      check int "the cap still holds" Sse.max_clients (Sse.client_count ())))

(* The agent that connects brings its count level with another agent's. The
   other agent's stream is the older one, and it stays. *)
let test_cap_tie_falls_on_the_newcomer () =
  with_test_workspace (fun ~workspace:_ ~principal:busy ->
    ignore (Sse.close_all_clients () : int);
    let quiet = Masc_test_deps.gate_principal "sse-quiet-agent" in
    let late = Masc_test_deps.gate_principal "sse-late-agent" in
    let half = Sse.max_clients / 2 in
    let quiet_name index = "tie-quiet-" ^ string_of_int index in
    let busy_name index = "tie-busy-" ^ string_of_int index in
    let late_name index = "tie-late-" ^ string_of_int index in
    let quiet_sessions = List.init half quiet_name in
    let busy_sessions = List.init (half - 1) busy_name in
    let late_sessions = List.init (Sse.max_clients - (2 * half) + 1) late_name in
    let newest = busy_name (half - 1) in
    let connect ~principal session_id =
      ignore (register_exn ~principal session_id ~last_event_id:0)
    in
    Fun.protect
      ~finally:(fun () ->
        List.iter Sse.unregister
          ((newest :: quiet_sessions) @ busy_sessions @ late_sessions))
      (fun () ->
        List.iter (connect ~principal:quiet) quiet_sessions;
        Unix.sleepf 0.01;
        connect ~principal:busy (busy_name 0);
        Unix.sleepf 0.01;
        List.iter (connect ~principal:busy) (List.tl busy_sessions);
        List.iter (connect ~principal:late) late_sessions;
        check int "the registry is full" Sse.max_clients (Sse.client_count ());
        connect ~principal:busy newest;
        check bool "the other agent keeps every stream" true
          (List.for_all Sse.exists quiet_sessions);
        check bool "the newcomer's agent gave up its oldest" false
          (Sse.exists (busy_name 0));
        check bool "the newcomer is in" true (Sse.exists newest);
        check int "the cap holds" Sse.max_clients (Sse.client_count ())))

(* Each connection without an MCP session gets an id of its own, so the limit
   counts them by the agent that opens them. *)
let test_observers_without_a_session_are_limited () =
  with_test_workspace (fun ~workspace:_ ~principal:busy ->
    let quiet = Masc_test_deps.gate_principal "sse-quiet-agent" in
    let connect ~principal session_id =
      Sse.register_standalone_observer_with_client ~principal ~may_read:(fun _ -> true)
        ~admit:Conn.check_standalone_observer_connect_guard ~on_disconnect:ignore session_id
        ~last_event_id:0
    in
    let limit = Conn.sse_connect_max_in_window () in
    let name index = "observer-" ^ string_of_int index in
    Fun.protect
      ~finally:(fun () ->
        List.iter Sse.unregister ("observer-quiet" :: List.init (limit + 1) name))
      (fun () ->
        check bool "a limit is set" true (limit > 0);
        for index = 0 to limit - 1 do
          check bool (name index) true (Result.is_ok (connect ~principal:busy (name index)))
        done;
        (match connect ~principal:busy (name limit) with
         | Error (Sse.Admission_refused (Sse_reject_reason.Window_limit, wait_s)) ->
           check bool "it says how long to wait" true (wait_s > 0.0)
         | Error (Sse.Admission_refused (reason, (_ : float))) ->
           fail (Sse_reject_reason.to_label reason)
         | Error (Sse.Credential_refused error) -> fail (Sse.registration_error_to_string error)
         | Ok _ -> fail "one more than the limit connected");
        check bool "it is not registered" false (Sse.exists (name limit));
        check bool "another agent still connects" true
          (Result.is_ok (connect ~principal:quiet "observer-quiet"))))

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
      ("cap", [
        test_case "an agent past the cap gives up its own" `Quick
          test_cap_spares_another_agent;
        test_case "a tie falls on the agent that connects" `Quick
          test_cap_tie_falls_on_the_newcomer;
      ]);
      ("limit", [
        test_case "observers without a session count by agent" `Quick
          test_observers_without_a_session_are_limited;
      ]);
      ("concurrency", [
        test_case "concurrent register/unregister" `Quick test_concurrent_register_unregister;
        test_case "client_count linearized under domain contention" `Quick
          test_client_count_linearized_under_domain_contention;
      ]);
    ]
