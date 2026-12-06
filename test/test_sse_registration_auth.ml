(** Regression tests for SSE registration session validation. The credential
    is the one the gate admitted; [Sse.register] checks the session it names
    and returns a typed [registration_error] on failure.

    Security fix: validate_registration uses Session.McpSessionStore.peek
    instead of get_or_create, so a client-provided session_id cannot
    auto-bootstrap a new session. Unknown session_ids now return
    Unknown_session; session creation remains in the initialize handler. *)

open Alcotest

module Sse = Masc.Sse
module Session = Masc.Session

let setup () =
  let workspace = Masc_test_deps.setup_test_workspace () in
  let auth = Masc_test_deps.sse_credential "sse-reg-test-agent" in
  (workspace, auth)

let cleanup workspace = Masc_test_deps.cleanup_test_workspace workspace

let test_valid_token_registers () =
  let workspace, auth = setup () in
  Fun.protect ~finally:(fun () -> cleanup workspace) (fun () ->
    let session_id = "valid-reg-session" in
    let (_ : Session.McpSessionStore.mcp_session) =
      Session.McpSessionStore.get_or_create ~id:session_id
        ~agent_name:"sse-reg-test-agent" ()
    in
    match Sse.register ~may_read:(fun _ -> true) ~on_disconnect:ignore ~credential:auth session_id ~last_event_id:0 with
    | Ok (client_id, _stream) ->
        check bool "registered" true (Sse.exists session_id);
        check bool "positive client id" true (client_id > 0);
        Sse.unregister session_id
    | Error e ->
        fail
          (Printf.sprintf "valid registration should succeed: %s"
             (Sse.registration_error_to_string e)))

let test_unknown_session_rejected () =
  let workspace, auth = setup () in
  Fun.protect ~finally:(fun () -> cleanup workspace) (fun () ->
    (* No session created; the client-provided id must not auto-create. *)
    let session_id = "unknown-session" in
    match Sse.register ~may_read:(fun _ -> true) ~on_disconnect:ignore ~credential:auth session_id ~last_event_id:0 with
    | Ok _ -> fail "registration with unknown session should fail"
    | Error (Sse.Unknown_session { session_id = sid }) ->
        check string "unknown session id" session_id sid
    | Error e ->
        fail
          (Printf.sprintf "expected Unknown_session, got: %s"
             (Sse.registration_error_to_string e)))

let test_expired_session_rejected () =
  let workspace, auth = setup () in
  Fun.protect ~finally:(fun () -> cleanup workspace) (fun () ->
    (* [session.max_age_sec] is half a second here, the way the loader leaves
       a runtime.toml value, so the session expires after a short sleep. *)
    Masc_test_deps.with_file_owned_values
      [ Env_config_runtime.Session.max_age_env, "0.5" ]
    @@ fun () ->
    let session_id = "expired-session" in
    (* Create the session bound to the token owner. *)
    let (_ : Session.McpSessionStore.mcp_session) =
      Session.McpSessionStore.get_or_create ~id:session_id
        ~agent_name:"sse-reg-test-agent" ()
    in
    Unix.sleepf 0.6;
    match Sse.register ~may_read:(fun _ -> true) ~on_disconnect:ignore ~credential:auth session_id ~last_event_id:0 with
    | Ok _ -> fail "registration with expired session should fail"
    | Error (Sse.Session_expired { session_id = sid }) ->
        check string "expired session id" session_id sid
    | Error e ->
        fail
          (Printf.sprintf "expected Session_expired, got: %s"
             (Sse.registration_error_to_string e)))

let test_session_owner_mismatch_rejected () =
  let workspace, _auth = setup () in
  Fun.protect ~finally:(fun () -> cleanup workspace) (fun () ->
    (* Session belongs to agent-a; token belongs to agent-b. *)
    let session_id = "owner-mismatch-session" in
    let (_ : Session.McpSessionStore.mcp_session) =
      Session.McpSessionStore.get_or_create ~id:session_id ~agent_name:"agent-a"
        ()
    in
    let auth = Masc_test_deps.sse_credential "agent-b" in
    match Sse.register ~may_read:(fun _ -> true) ~on_disconnect:ignore ~credential:auth session_id ~last_event_id:0 with
    | Ok _ -> fail "registration with session owner mismatch should fail"
    | Error (Sse.Session_owner_mismatch { session_agent; token_agent }) ->
        check string "session agent" "agent-a" session_agent;
        check string "token agent" "agent-b" token_agent
    | Error e ->
        fail
          (Printf.sprintf "expected Session_owner_mismatch, got: %s"
             (Sse.registration_error_to_string e)))

let () =
  Mirage_crypto_rng_unix.use_default ();
  run "sse_registration_auth"
    [
      ( "register",
        [
          test_case "admitted credential registers" `Quick test_valid_token_registers;
          test_case "unknown session rejected" `Quick test_unknown_session_rejected;
          test_case "expired session rejected" `Quick test_expired_session_rejected;
          test_case "session owner mismatch rejected" `Quick
            test_session_owner_mismatch_rejected;
        ] );
    ]
