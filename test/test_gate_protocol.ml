open Alcotest

let make_msg ?(channel = "discord") ?(content = "hello") ?(keeper_name = "luna")
    ?(channel_user_id = "user-1") ?(idempotency_key = "key-1") () : Gate_protocol.inbound_message =
  {
    channel;
    channel_user_id;
    channel_user_name = "user";
    channel_workspace_id = "workspace-1";
    keeper_name;
    content;
    idempotency_key;
    metadata = [];
  }

(* ── Validation tests (pure, no Eio) ────────────────────────── *)

let test_validate_ok () =
  match Gate_protocol.validate ~max_content_length:4000 (make_msg ()) with
  | Ok () -> ()
  | Error _ -> fail "expected valid message"

let test_validate_empty_content () =
  match Gate_protocol.validate ~max_content_length:4000 (make_msg ~content:"  " ()) with
  | Error Gate_protocol.Empty_content -> ()
  | _ -> fail "expected Empty_content"

let test_validate_content_too_long () =
  let long = String.make 101 'x' in
  match Gate_protocol.validate ~max_content_length:100 (make_msg ~content:long ()) with
  | Error (Gate_protocol.Content_too_long 101) -> ()
  | _ -> fail "expected Content_too_long"

let test_validate_counts_preserved_whitespace () =
  let content = "  확인\n\n" in
  let bytes = String.length content in
  (match Gate_protocol.validate ~max_content_length:bytes (make_msg ~content ()) with
   | Ok () -> ()
   | Error _ -> fail "exact byte limit should accept the original message");
  match Gate_protocol.validate ~max_content_length:(bytes - 1) (make_msg ~content ()) with
  | Error (Gate_protocol.Content_too_long length) ->
      check int "reports all original bytes" bytes length
  | Ok () | Error _ -> fail "padding must count toward the content limit"

let test_validate_empty_keeper_name () =
  match Gate_protocol.validate ~max_content_length:4000 (make_msg ~keeper_name:"" ()) with
  | Error Gate_protocol.Empty_keeper_name -> ()
  | _ -> fail "expected Empty_keeper_name"

let test_validate_empty_user_id () =
  match Gate_protocol.validate ~max_content_length:4000 (make_msg ~channel_user_id:"" ()) with
  | Error Gate_protocol.Empty_channel_user_id -> ()
  | _ -> fail "expected Empty_channel_user_id"

let test_validate_empty_idempotency_key () =
  match Gate_protocol.validate ~max_content_length:4000 (make_msg ~idempotency_key:"" ()) with
  | Error Gate_protocol.Empty_idempotency_key -> ()
  | _ -> fail "expected Empty_idempotency_key"

let test_validate_keeper_name_checked_before_content () =
  match Gate_protocol.validate ~max_content_length:4000
    (make_msg ~keeper_name:"" ~content:"  " ()) with
  | Error Gate_protocol.Empty_keeper_name -> ()
  | _ -> fail "keeper_name should be checked before content"

let test_error_json () =
  let json = Gate_protocol.error_json "something broke" in
  let open Yojson.Safe.Util in
  check bool "ok is false" false (json |> member "ok" |> to_bool);
  check string "error" "something broke" (json |> member "error" |> to_string)

let test_internal_error_does_not_carry_its_detail () =
  check string "internal" "internal error"
    (Gate_protocol.gate_error_to_string (Gate_protocol.Internal "details"))

let () =
  Alcotest.run "Gate_protocol"
    [
      ( "validate",
        [
          test_case "accepts valid" `Quick test_validate_ok;
          test_case "rejects empty content" `Quick test_validate_empty_content;
          test_case "rejects too-long content" `Quick test_validate_content_too_long;
          test_case "counts preserved whitespace bytes" `Quick test_validate_counts_preserved_whitespace;
          test_case "rejects empty keeper" `Quick test_validate_empty_keeper_name;
          test_case "rejects empty user_id" `Quick test_validate_empty_user_id;
          test_case "rejects empty idempotency_key" `Quick test_validate_empty_idempotency_key;
          test_case "keeper checked before content" `Quick test_validate_keeper_name_checked_before_content;
        ] );
      ( "redaction",
        [
          test_case "an internal error does not carry its detail" `Quick
            test_internal_error_does_not_carry_its_detail;
        ] );
      ( "json",
        [
          test_case "error_json" `Quick test_error_json;
        ] );
    ]
