(* When each credential last worked, as the server records it: which requests
   count, and what is left of the record after the process ends. Each case has
   the accounts of the shared fixture, on real files in a temporary directory.
   No network. The clock is a reference the case moves. *)

open Masc
module Rbac = Masc_test_rbac_fixture
module T = Authz_credential_token
module Use = Authz_credential_use

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture value rejected"
;;

let authority = get (Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935)

(* What the server does with each request before it answers it. *)
let ask ?client (t : Rbac.t) meth headers =
  let headers =
    match client with
    | None -> headers
    | Some client -> ("user-agent", client) :: headers
  in
  Server_request_authority.with_current authority (fun () ->
    Server_credential_use.note
      ~zone:t.zone
      ~now_ms:t.now_ms
      (Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) meth "/"))
;;

let session cookie = Use.Session (Authz_browser_session.Cookie.session_id cookie)
let pat token = Use.Pat (T.Pat.id token)

let check_last zone label expected credential =
  Alcotest.(check (option (pair int (option string))))
    label
    expected
    (Option.map
       (fun { Use.at_ms; client } -> at_ms, client)
       (Use.find (Authz_zone.uses zone) credential))
;;

let with_accounts f =
  let clock = ref Rbac.default_now_ms in
  Eio_main.run (fun env ->
    Rbac.with_fixture ~now_ms:(fun () -> !clock) (fun t -> f ~env ~clock t))
;;

let stop (t : Rbac.t) event =
  match
    Authz_zone.commit
      t.zone
      { Authz_zone.author =
          Authz_records.Author.Authenticated (Authz_types.Principal.Human t.admin_user_id)
      ; kind = Authz_record.Kind.Principal
      ; body = get (Authz_principal_event.to_body event)
      }
  with
  | Ok (_ : Authz_zone.committed) -> ()
  | Error error -> Alcotest.failf "not stopped: %s" (Authz_zone.error_detail error)
;;

let disable t user_id = stop t (Authz_principal_event.Disabled { user_id })

let delete (t : Rbac.t) user_id =
  let principals = (Authz_zone.snapshot t.zone).Authz_zone.state.Authz_state.principals in
  match Authz_principal_state.find principals user_id with
  | None -> Alcotest.fail "the person to delete is not there"
  | Some { Authz_principal_state.identity; _ } ->
    stop t (Authz_principal_event.Deleted { user_id; identity })
;;

(* A person looks at the last use to tell a stranger's use from their own, so
   a request that only names a credential must not move it. *)
let test_only_a_credential_that_works_is_recorded () =
  with_accounts (fun ~env:_ ~clock t ->
    let last = check_last t.zone in
    let at_ms = !clock in
    ask t `GET (Rbac.pat_headers (T.Pat.draw (T.Pat.id t.worker_pat)));
    last "a token with the id of another and its own secret" None (pat t.worker_pat);
    ask t `POST (Rbac.worker_headers ~origin:"http://127.0.0.1:8935" t);
    last "a session whose write lacks the CSRF token" None (session t.worker_session);
    ask t ~client:"Firefox" `POST (Rbac.worker_headers ~unsafe:true t);
    last "a session" (Some (at_ms, Some "Firefox")) (session t.worker_session);
    ask t `GET (Rbac.pat_headers t.worker_pat);
    last "a token of a program that names nothing" (Some (at_ms, None)) (pat t.worker_pat);
    ask t ~client:"runner" `GET (Rbac.service_headers t.service_credential);
    last
      "a Service credential"
      (Some (at_ms, Some "runner"))
      (Use.Service_credential (T.Service_credential.id t.service_credential));
    ask t ~client:"game" `GET (Rbac.player_credential_headers t.player_credential);
    last
      "a player credential"
      (Some (at_ms, Some "game"))
      (Use.Player_credential (T.Player_credential.id t.player_credential));
    clock := at_ms + 60_000;
    ask t ~client:"Safari" `GET (Rbac.worker_headers t);
    last "a later use" (Some (at_ms + 60_000, Some "Safari")) (session t.worker_session);
    disable t t.worker_user_id;
    clock := at_ms + 120_000;
    ask t ~client:"curl" `GET (Rbac.worker_headers t);
    last
      "a session of a disabled person"
      (Some (at_ms + 60_000, Some "Safari"))
      (session t.worker_session))
;;

(* The zone as the next process opens it, with the record this one left. *)
let next_process (t : Rbac.t) =
  match
    Authz_zone.open_at_start
      ~changes:None
      ~now_ms:t.now_ms
      ~log_path:t.log_path
      ~store_path:t.store_path
  with
  | Error error -> Alcotest.failf "zone not opened: %s" (Authz_zone.open_error_to_string error)
  | Ok zone ->
    (match Server_credential_use.restore ~base_path:t.base_path zone with
     | Ok () -> zone
     | Error detail -> Alcotest.failf "the record was not read: %s" detail)
;;

let record_path (t : Rbac.t) =
  Filename.concat (Authz_local_operator.auth_dir ~base_path:t.base_path) "credential-use.json"
;;

(* A process that is killed loses the last five minutes and no more, and one
   that is stopped loses nothing. *)
let test_the_record_outlives_the_process () =
  with_accounts (fun ~env ~clock t ->
    let started_ms = !clock in
    let real_clock = Eio.Stdenv.clock env in
    let server_clock = Eio_mock.Clock.make () in
    Eio.Switch.run (fun sw ->
      Server_credential_use.start
        ~sw
        ~clock:server_clock
        ~base_path:t.base_path
        ~now_ms:t.now_ms
        t.zone;
      clock := started_ms + 60_000;
      ask t ~client:"Claude" `GET (Rbac.pat_headers t.worker_pat);
      ask t `GET (Rbac.worker_headers t);
      Eio_mock.Clock.set_time server_clock 300.;
      Eio.Time.with_timeout_exn real_clock 30. (fun () ->
        while not (Sys.file_exists (record_path t)) do
          Eio.Time.sleep real_clock 0.01
        done);
      let killed = next_process t in
      check_last killed "a token" (Some (started_ms + 60_000, Some "Claude")) (pat t.worker_pat);
      check_last killed "a session" (Some (started_ms + 60_000, None)) (session t.worker_session);
      clock := started_ms + 90_000;
      ask t ~client:"Codex" `GET (Rbac.pat_headers t.admin_pat);
      get (Authz_pat.revoke t.zone ~user_id:t.admin_user_id (T.Pat.id t.admin_pat));
      get
        (Authz_browser_session.sign_out
           t.zone
           ~user_id:t.worker_user_id
           (Authz_browser_session.Cookie.session_id t.worker_session));
      delete t t.worker_user_id;
      Alcotest.(check int) "shutdown hooks that failed" 0 (Shutdown.run_registered_hooks ()));
    clock := started_ms + 3_600_000;
    let stopped = next_process t in
    check_last
      stopped
      "a token that ended, which its owner still sees in the list"
      (Some (started_ms + 90_000, Some "Codex"))
      (pat t.admin_pat);
    check_last stopped "a session that was signed out" None (session t.worker_session);
    check_last stopped "a token of a person who was deleted" None (pat t.worker_pat);
    Use.start (Authz_zone.uses stopped) ~now_ms:!clock;
    Alcotest.(check (option int))
      "since when every use is recorded"
      (Some started_ms)
      (Use.since_ms (Authz_zone.uses stopped)))
;;

let test_a_file_that_is_not_the_record () =
  with_accounts (fun ~env ~clock t ->
    ask t `GET (Rbac.pat_headers t.worker_pat);
    let (_ : string) =
      get
        (Authz_local_operator.write_private_file
           ~base_path:t.base_path
           ~filename:(Filename.basename (record_path t))
           {|{"since_ms":0,"uses":[{"kind":"key","id":"a","at_ms":1,"client":null}]}|})
    in
    (match Server_credential_use.restore ~base_path:t.base_path t.zone with
     | Ok () -> Alcotest.fail "a record of an unknown kind of credential was read"
     | Error (_ : string) -> ());
    check_last t.zone "what was recorded before" (Some (!clock, None)) (pat t.worker_pat);
    Eio.Switch.run (fun sw ->
      Server_credential_use.start
        ~sw
        ~clock:(Eio.Stdenv.clock env)
        ~base_path:t.base_path
        ~now_ms:t.now_ms
        t.zone);
    Alcotest.(check (option int))
      "the server starts and records from now on"
      (Some !clock)
      (Use.since_ms (Authz_zone.uses t.zone)))
;;

let () =
  Alcotest.run
    "server_credential_use"
    [ ( "record"
      , [ Alcotest.test_case
            "only a credential that works is recorded"
            `Quick
            test_only_a_credential_that_works_is_recorded
        ; Alcotest.test_case
            "the record outlives the process"
            `Quick
            test_the_record_outlives_the_process
        ; Alcotest.test_case
            "a file that is not the record changes nothing"
            `Quick
            test_a_file_that_is_not_the_record
        ] )
    ]
;;
