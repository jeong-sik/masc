(** A refused request must leave a line naming the endpoint that produced it.

    A 401/403 is about the credential the client presented, and the client is
    not where it is decided. [Server_auth.respond_auth_error] answers both
    protocols and leaves one line whose details carry the protocol, the path
    and the status. The raw bearer is never part of it. The door of
    multi-account mode writes the same line: [test_server_login_http]. *)

open Alcotest

(* A fresh test process starts the ring empty with [total = 0], so the first
   entry pushed here gets seq 0. A [since_seq] cursor of 0 means "strictly
   newer than 0" and would drop that very entry, so only pass a cursor when
   the ring already held something. The baseline is read before the emit, or
   the cursor would name the line the test is looking for. *)
let baseline_seq () =
  match Log.Ring.recent ~limit:1 () with
  | (entry : Log.Ring.entry) :: _ -> Some entry.seq
  | [] -> None

let auth_lines_since baseline =
  match baseline with
  | Some seq -> Log.Ring.recent ~limit:10 ~module_filter:"Auth" ~since_seq:seq ()
  | None -> Log.Ring.recent ~limit:10 ~module_filter:"Auth" ()

let refusal_line = "HTTP auth rejected: h1 keeper_chat -> 401"

(* This drives [respond_auth_error] itself over a real [Httpun.Reqd], so
   deleting its logging call fails the test: a refused request must reach the
   dashboard log ring the operator reads. The
   responder reads the request authority through a fiber-local, so it runs
   inside an Eio context. *)
let test_respond_auth_error_emits_line () =
  let baseline = baseline_seq () in
  Eio_main.run (fun _env ->
    let reqd_ref = ref None in
    let conn =
      Httpun.Server_connection.create (fun reqd -> reqd_ref := Some reqd)
    in
    let request_text = "GET /api/v1/keeper/chat HTTP/1.1\r\nHost: localhost\r\n\r\n" in
    let len = String.length request_text in
    let bs = Bigstringaf.of_string request_text ~off:0 ~len in
    ignore (Httpun.Server_connection.read conn bs ~off:0 ~len);
    let reqd = Option.get !reqd_ref in
    let request = Httpun.Reqd.request reqd in
    let reqd = Masc.Http_reqd.of_httpun reqd in
    Server_auth.respond_auth_error request reqd
      (Masc_domain.Auth (Masc_domain.Auth_error.InvalidToken "stale-token-x")));
  match
    List.find_opt
      (fun (entry : Log.Ring.entry) -> String.equal entry.message refusal_line)
      (auth_lines_since baseline)
  with
  | None -> fail "respond_auth_error left no refusal line"
  | Some (entry : Log.Ring.entry) ->
    check bool "details carry the protocol, the path and the status, and no more" true
      (Yojson.Safe.equal
         entry.details
         (`Assoc
             [ "protocol", `String "h1"
             ; "route", `String "keeper_chat"
             ; "status", `Int 401
             ; "reason", `String "authentication"
             ]))

(* Whoever sends a request chooses its path, and the ring and the log file keep
   every line, so a stranger must not choose how long a line is. *)
let test_a_long_path_leaves_a_short_line () =
  let baseline = baseline_seq () in
  let path = "/api/v1/auth/" ^ String.make 100_000 'a' ^ "\nprivate-value" in
  Server_auth_context.log_refusal ~protocol:"h2" ~path ~status:401;
  match auth_lines_since baseline with
  | [ (entry : Log.Ring.entry) ] ->
    check string "the message uses only route labels" "HTTP auth rejected: h2 account_api -> 401"
      entry.message;
    check bool "structured details contain only fixed values" true
      (Yojson.Safe.equal entry.details
         (`Assoc [ "protocol", `String "h2"; "route", `String "account_api"
                 ; "status", `Int 401; "reason", `String "authentication" ]))
  | _ -> fail "expected one log entry for the refused request"

(* A credential the server could not read is the server's failure, not the
   client's request. It answers 503, so the client retries and does not
   conclude that its token is wrong (401) or its request malformed (400). *)
let test_a_read_failure_is_unavailable () =
  let status error = Server_auth.http_status_of_auth_error error in
  check bool "an I/O failure answers 503" true
    (status (Masc_domain.System (Masc_domain.System_error.IoError "open: too many open files"))
     = `Service_unavailable);
  check bool "a validation failure still answers 400" true
    (status (Masc_domain.System (Masc_domain.System_error.ValidationError "not a regular file"))
     = `Bad_request);
  check bool "store contention answers 503" true
    (status
       (Masc_domain.System
          (Masc_domain.System_error.LockContention
             { key = "credential"
             ; refusal = Masc_domain.System_error.Attempts_spent { attempts = 3 }
             }))
     = `Service_unavailable)

let test_store_diagnostic_is_logged_only () =
  let check_refusal system_error =
    let error = Masc_domain.System system_error in
    let baseline = baseline_seq () in
    let status, body =
      Server_auth.auth_refusal_response ~protocol:"h1" ~path:"/api/v1/keeper/chat" error
    in
    check int "store outage status" 503 (Httpun.Status.to_code status);
    let expected =
      `Assoc
        [ "error", `String "Credential store is temporarily unavailable."
        ; "auth_error_code", `String "credential_store_unavailable"
        ]
    in
    check string "only the public message and code appear in the response"
      (Yojson.Safe.to_string expected) body;
    let lines =
      auth_lines_since baseline
      |> List.filter (fun (entry : Log.Ring.entry) ->
        String.equal entry.message "HTTP auth rejected: h1 keeper_chat -> 503")
    in
    match lines with
    | [ entry ] ->
        let open Yojson.Safe.Util in
        check string "the refusal log gives only a classification"
          "unavailable" (entry.Log.Ring.details |> member "reason" |> to_string);
        check bool "the diagnostic is absent" true
          (entry.Log.Ring.details |> member "diagnostic" = `Null)
    | _ -> fail "expected one log entry for the refused request"
  in
  check_refusal (Masc_domain.System_error.IoError "failed to read /synthetic/credentials");
  check_refusal
    (Masc_domain.System_error.LockContention
       { key = "fixture-store"
       ; refusal = Masc_domain.System_error.Attempts_spent { attempts = 3 }
       })

let () =
  run "server_auth_refusal_log"
    [ ( "status"
      , [ test_case "a read failure is unavailable, not a bad request" `Quick
            test_a_read_failure_is_unavailable
        ] )
    ; ( "refusal_line"
      , [ test_case "respond_auth_error reaches the log ring" `Quick
            test_respond_auth_error_emits_line
        ; test_case "a long path leaves a short line" `Quick
            test_a_long_path_leaves_a_short_line
        ; test_case "store outages log a fixed classification" `Quick
            test_store_diagnostic_is_logged_only
        ] ) ]
