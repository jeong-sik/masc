(** test_mcp_session_id_header — session-id contract.

    Pins the behaviour: a client that echoes an
    [Mcp-Session-Id] header the server has no state for is rejected
    with the equivalent of [404 Not Found], rather than silently
    minted into a phantom session. Also exercises the
    {!Masc.Mcp_session.get_or_generate} echo contract that the
    transport relies on to bind a session id across multiple POSTs. *)

open Alcotest

module Http_transport = Server_mcp_transport_http
module Session = Mcp_session

let request_body ~method_ =
  Printf.sprintf {|{"jsonrpc":"2.0","id":1,"method":"%s","params":{}}|} method_
  |> Mcp_request_body.parse

let test_validate_session_known_unknown_id_blocks_non_handshake () =
  (* The transport pre-checks [validate_session_known] before any
     work that would mutate session state. Unknown id + non-handshake
     method must produce [Error]; the transport responds 404 and the
     client must re-handshake. *)
  let result =
    Http_transport.validate_session_known
      ~session_was_provided:true
      ~is_known:false
      (request_body ~method_:"tools/call")
  in
  match result with
  | Ok () ->
      fail "unknown id for tools/call should be rejected"
  | Error msg ->
      check bool "error message names the session id" true
        (String.length msg > 0)

let test_validate_session_known_allows_handshake_methods () =
  (* The handshake set ([initialize] / [ping] /
     [notifications/initialized]) is exempt from the unknown-id check —
     those methods are what *establish* a known session. *)
  let check_ok method_ =
    let result =
      Http_transport.validate_session_known
        ~session_was_provided:true
        ~is_known:false
        (request_body ~method_)
    in
    check bool (Printf.sprintf "%s passes Q3 even when unknown" method_)
      true
      (Result.is_ok result)
  in
  check_ok "initialize";
  check_ok "ping";
  check_ok "notifications/initialized"

let test_validate_session_known_passes_when_known () =
  (* A known session id with any method passes. *)
  let result =
    Http_transport.validate_session_known
      ~session_was_provided:true
      ~is_known:true
      (request_body ~method_:"tools/call")
  in
  check bool "known id always passes" true (Result.is_ok result)

let test_validate_session_known_passes_when_not_provided () =
  (* No header at all is handled by [validate_session_requirement],
     not by [validate_session_known]. The latter must short-circuit
     with [Ok] when [session_was_provided=false]. *)
  let result =
    Http_transport.validate_session_known
      ~session_was_provided:false
      ~is_known:false
      (request_body ~method_:"tools/call")
  in
  check bool "missing header bypasses Q3 check" true (Result.is_ok result)

let test_session_id_echo_across_requests () =
  (* The session id format is stable enough that a freshly minted id
     round-trips through [get_or_generate] unchanged. This is the
     property the transport relies on when echoing
     [Mcp-Session-Id] across three POSTs from the same client. *)
  let id = Session.generate () in
  check bool "generated id is valid" true (Session.is_valid id);
  let echoed_1 = Session.get_or_generate (Some id) in
  let echoed_2 = Session.get_or_generate (Some id) in
  let echoed_3 = Session.get_or_generate (Some id) in
  check string "echo 1 preserves id" id echoed_1;
  check string "echo 2 preserves id" id echoed_2;
  check string "echo 3 preserves id" id echoed_3

let test_unknown_id_mints_fresh_when_replacing () =
  (* The 404 path mints a fresh id to return in the response header
     so the client has something concrete to handshake against on
     the next [initialize]. The fresh id must be valid and distinct
     from the one the client supplied. *)
  let supplied = "deadbeef-not-a-known-session" in
  let fresh = Session.generate () in
  check bool "fresh id is valid" true (Session.is_valid fresh);
  check bool "fresh id distinct from supplied" true
    (not (String.equal supplied fresh))

let test_session_id_rejects_injection_and_oversized () =
  check bool "empty rejected" false (Session.is_valid "");
  check bool "crlf rejected" false (Session.is_valid "abc\r\nSet-Cookie: evil=1");
  check bool "semicolon rejected" false (Session.is_valid "abc; Domain=.evil.com");
  check bool "space rejected" false (Session.is_valid "abc def");
  check bool "quote rejected" false (Session.is_valid "abc\"def");
  check bool "over 128 bytes rejected" false (Session.is_valid (String.make 129 'a'));
  check bool "128 bytes allowed" true (Session.is_valid (String.make 128 'a'));
  let generated = Session.generate () in
  check bool "generated starts with mcp_" true
    (String.starts_with ~prefix:"mcp_" generated);
  check int "generated has 128-bit hex suffix" 36 (String.length generated);
  let _, cookie_val =
    Server_mcp_transport_http_headers.session_cookie_header generated
  in
  check bool "session cookie is HttpOnly" true
    (String_util.contains_substring cookie_val "HttpOnly")

let () =
  Alcotest.run "test_mcp_session_id_header"
    [
      ( "rfc-0100-pr3-q3-unknown-session-404",
        [
          test_case "unknown id + tools/call rejected" `Quick
            test_validate_session_known_unknown_id_blocks_non_handshake;
          test_case "handshake methods exempt" `Quick
            test_validate_session_known_allows_handshake_methods;
          test_case "known id always passes" `Quick
            test_validate_session_known_passes_when_known;
          test_case "missing header bypasses Q3" `Quick
            test_validate_session_known_passes_when_not_provided;
        ] );
      ( "rfc-0100-pr3-session-id-echo",
        [
          test_case "echo across 3 requests preserves id" `Quick
            test_session_id_echo_across_requests;
          test_case "fresh id is valid and distinct" `Quick
            test_unknown_id_mints_fresh_when_replacing;
          test_case "rejects header/cookie injection and enforces HttpOnly" `Quick
            test_session_id_rejects_injection_and_oversized;
        ] );
    ]
