open Alcotest

let test_completed_payloads () =
  List.iter (fun newline ->
    let stream = "\239\187\191" ^ String.concat newline
      [ ": comment"; "id: 7"; "event: message"; "data:one"; "data: two"; "";
        "data"; ""; "data:"; "data:"; "";
        "data:unfinished"; "" ] in
    check (list string) "complete events, no EOF dispatch" [ "one\ntwo"; ""; "\n" ]
      (Sse_wire.data_payloads_of_stream stream)) [ "\n"; "\r\n"; "\r" ]

let test_payload_framing_roundtrip () =
  List.iter (fun payload ->
    check (list string) "formatter/parser preserve payload" [payload]
      (Sse_wire.format_event ~id:3 ~event_type:"message" payload
       |> Sse_wire.data_payloads_of_stream)) [ ""; "hello"; "one\ntwo"; "one\n" ]

let test_fields_are_literal () =
  check (list string) "all payload lines stay in one event" ["a\nb\n\nevent: other"]
    (Sse_wire.format_event "a\rb\r\n\revent: other" |> Sse_wire.data_payloads_of_stream);
  check (list string) "no leading-whitespace or case normalization" [ " value" ]
    (Sse_wire.data_payloads_of_stream
       " data:ignored\nData:ignored\ndata:  value\n\n");
  check (option string) "bare field" (Some "") (Sse_wire.data_payload_line "data\r");
  check (option string) "optional colon space" (Some "value")
    (Sse_wire.data_payload_line "data:value\r")

let test_observer_replay_headers () =
  let open Sse_wire in
  let ordinary = { instance_id = "process-a"; replay = Resumed } in
  check bool "valid metadata round trips" true
    (decode_observer_response (observer_response_headers ordinary) = Ok ordinary);
  check bool "observer requires replay metadata" true
    (Result.is_error (decode_observer_response []));
  List.iter (fun headers ->
    check bool "ambiguous or contradictory metadata is rejected" true
      (Result.is_error (decode_observer_response headers)))
    [ [ "x-masc-sse-instance-id", "process-a"; "X-Masc-Sse-Instance-Id", "process-a"
      ; "x-masc-sse-replay", "resumed" ]
    ; [ "x-masc-sse-instance-id", "process-a"; "x-masc-sse-replay", "resumed"
      ; "X-Masc-Sse-Replay", "fresh" ]
    ; [ "x-masc-sse-instance-id", "process-a"; "x-masc-sse-replay", "resumed-after-gap"
      ; "x-masc-sse-replay-missed-through", "41"; "X-Masc-Sse-Replay-Missed-Through", "41" ]
    ; [ "x-masc-sse-replay-missed-through", "41" ]
    ; [ "x-masc-sse-instance-id", "process-a"; "x-masc-sse-replay", "resumed"
      ; "x-masc-sse-replay-missed-through", "41" ]
    ; [ "x-masc-sse-instance-id", "  "; "x-masc-sse-replay", "fresh" ]
    ; [ "x-masc-sse-instance-id", "process-a, process-b"; "x-masc-sse-replay", "fresh" ]
    ];
  let handshake, cursor = negotiate_observer ~instance_id:"process-a" ~current_event_id:50
      ~headers:[ "x-masc-sse-instance-id", "process-a"; "X-Masc-Sse-Instance-Id", "process-a" ]
      ~last_event_id:(Some 50) in
  check bool "duplicate request instance discards its cursor" true
    (handshake.replay = Reset Unscoped_cursor && cursor = None);
  let negotiate event_id =
    negotiate_observer ~instance_id:"process-a" ~current_event_id:50
      ~headers:[ "x-masc-sse-instance-id", "process-a" ] ~last_event_id:(Some event_id) in
  let at_head, at_head_cursor = negotiate 50 in
  check bool "the current event id is a valid resume" true
    (at_head.replay = Resumed && at_head_cursor = Some 50);
  let ahead, ahead_cursor = negotiate 51 in
  check bool "the next event id is a future-cursor reset" true
    (ahead.replay = Reset Cursor_ahead && ahead_cursor = None);
  check bool "the future-cursor reset round trips" true
    (decode_observer_response (observer_response_headers ahead) = Ok ahead);
  let resumed = observer_response_headers ordinary in
  let requested = Some { instance_id = "process-a"; event_id = 50 } in
  check bool "a matching requested cursor can resume" true
    (validate_observer_response ~cursor:requested resumed = Ok ordinary);
  check bool "a fresh request cannot be answered as resumed" true
    (Result.is_error (validate_observer_response ~cursor:None resumed));
  check bool "another process cannot resume this cursor" true
    (Result.is_error (validate_observer_response
      ~cursor:(Some { instance_id = "process-b"; event_id = 50 }) resumed));
  check bool "a cursor cannot be sent to a peer without replay metadata" true
    (Result.is_error (validate_observer_response ~cursor:requested []));
  let headers instance_id replay = observer_response_headers { instance_id; replay } in
  check bool "fresh is valid without a requested cursor" true
    (Result.is_ok (validate_observer_response ~cursor:None (headers "process-a" Fresh)));
  check bool "fresh cannot discard a requested cursor" true
    (Result.is_error (validate_observer_response ~cursor:requested (headers "process-a" Fresh)));
  check bool "instance reset requires a cursor" true
    (Result.is_error (validate_observer_response ~cursor:None
      (headers "process-b" (Reset Instance_changed))));
  check bool "instance reset requires a different instance" true
    (Result.is_error (validate_observer_response ~cursor:requested
      (headers "process-a" (Reset Instance_changed))));
  check bool "a changed instance can reset the cursor" true
    (Result.is_ok (validate_observer_response ~cursor:requested
      (headers "process-b" (Reset Instance_changed))));
  check bool "a future cursor can reset within the requested instance" true
    (Result.is_ok (validate_observer_response ~cursor:requested
      (headers "process-a" (Reset Cursor_ahead))));
  check bool "a future-cursor reset cannot name another instance" true
    (Result.is_error (validate_observer_response ~cursor:requested
      (headers "process-b" (Reset Cursor_ahead))));
  check bool "a future-cursor reset needs a requested cursor" true
    (Result.is_error (validate_observer_response ~cursor:None
      (headers "process-a" (Reset Cursor_ahead))));
  List.iter (fun cursor ->
    check bool "an unscoped reset contradicts this client's request" true
      (Result.is_error (validate_observer_response ~cursor
        (headers "process-a" (Reset Unscoped_cursor))))) [ None; requested ];
  let gap missed_through =
    observer_response_headers { ordinary with replay = Resumed_after_gap { missed_through } } in
  check bool "a gap must extend past the requested cursor" true
    (Result.is_error (validate_observer_response ~cursor:requested (gap 50)));
  check bool "a later gap is reported" true
    (Result.is_ok (validate_observer_response ~cursor:requested (gap 51)))

let test_observer_cursor_recovery () =
  let open Sse_wire in
  let cursor = { instance_id = "process-a"; event_id = 50 } in
  let headers replay =
    [ "x-masc-sse-instance-id", "process-a"; "x-masc-sse-replay", replay ] in
  let retry label response =
    match validate_observer_response ~cursor:(Some cursor) response with
    | Error (Retry_without_cursor (requested, _)) ->
        check bool (label ^ ": exact requested cursor") true (requested = cursor)
    | Error (Invalid_observer_response detail) -> failf "%s: rejected: %s" label detail
    | Ok _ -> failf "%s: accepted a response before retry" label
  in
  retry "missing replay headers" [];
  retry "unscoped reset" (headers "reset-unscoped-cursor");
  retry "incomplete replay metadata" [ "x-masc-sse-instance-id", "process-a" ];
  retry "duplicate replay metadata"
    [ "x-masc-sse-instance-id", "process-a"
    ; "X-Masc-Sse-Instance-Id", "process-b"
    ; "x-masc-sse-replay", "resumed" ];
  let reject label cursor response =
    match validate_observer_response ~cursor response with
    | Error (Invalid_observer_response _) -> ()
    | Error (Retry_without_cursor _) -> failf "%s: unexpectedly requested a cursor reset" label
    | Ok _ -> failf "%s: unexpectedly accepted" label
  in
  reject "malformed metadata without a cursor" None [ "x-masc-sse-instance-id", "process-a" ];
  reject "unscoped reset without a cursor" None (headers "reset-unscoped-cursor");
  reject "fresh response after a scoped request" (Some cursor) (headers "fresh");
  reject "resumed from another instance" (Some cursor)
    [ "x-masc-sse-instance-id", "process-b"; "x-masc-sse-replay", "resumed" ]

let test_chat_frame_position_sse_id () =
  let position seq index = { Chat_frame_position.seq; index } in
  let show = Option.fold ~none:"none" ~some:Chat_frame_position.to_sse_id in
  let read id expected =
    Alcotest.(check string) id (show expected) (show (Chat_frame_position.of_sse_id id))
  in
  read "0:0" (Some (position 0 0));
  read "17:2" (Some (position 17 2));
  read (Printf.sprintf "%d:0" max_int) (Some (position max_int 0));
  List.iter (fun id -> read id None)
    [ ""; "17"; ":"; "17:"; ":2"; "17:2:0"; "-1:0"; "+1:0"; "1:-0"; "01:0"; "1:00";
      " 1:0"; "1:0 "; "0x1:0"; "1_0:0"; "1.0:0"; "1e3:0";
      "99999999999999999999999:0" ];
  let frame = Sse_wire.format_chat_frame ~position:(position 17 2) "{}" in
  Alcotest.(check string) "the id field carries the position" "id: 17:2\ndata: {}\n\n" frame;
  Alcotest.(check (list (option string))) "the decoder reads it back"
    [ Some "17:2" ]
    (List.map (fun (f : Sse_wire.frame) -> f.id) (Sse_wire.feed (Sse_wire.create_decoder ()) frame));
  Alcotest.(check string) "a frame without a position has no id field" "data: {}\n\n"
    (Sse_wire.format_chat_frame "{}")

let test_chat_frame_position_order_and_observer_fields () =
  let position seq index = { Chat_frame_position.seq; index } in
  Alcotest.(check (list string)) "seq first, then index"
    [ "1:0"; "1:1"; "2:0" ]
    (List.map Chat_frame_position.to_sse_id
       (List.sort Chat_frame_position.compare [ position 2 0; position 1 1; position 1 0 ]));
  let fields = Chat_frame_position.to_observer_fields (position 4 1) in
  Alcotest.(check string) "observer fields" {|{"seq":4,"frame_index":1}|}
    (Yojson.Safe.to_string (`Assoc fields));
  let read label seq frame_index expected =
    let shown = match Chat_frame_position.of_observer_fields ~seq ~frame_index with
      | Ok None -> "none" | Ok (Some p) -> Chat_frame_position.to_sse_id p | Error _ -> "error" in
    Alcotest.(check string) label expected shown
  in
  read "both" (Some 4) (Some 1) "4:1";
  read "neither" None None "none";
  read "seq alone" (Some 4) None "error";
  read "frame_index alone" None (Some 0) "error";
  read "negative seq" (Some (-1)) (Some 0) "error";
  read "negative index" (Some 1) (Some (-1)) "error"

let () = run "SSE wire payload"
  [ "wire", [ test_case "complete payloads" `Quick test_completed_payloads;
              test_case "formatter roundtrip" `Quick test_payload_framing_roundtrip;
              test_case "literal fields" `Quick test_fields_are_literal;
              test_case "observer replay headers" `Quick test_observer_replay_headers;
              test_case "observer cursor recovery" `Quick test_observer_cursor_recovery ];
    "chat frame position",
            [ test_case "SSE id" `Quick test_chat_frame_position_sse_id;
              test_case "order and observer fields" `Quick
                test_chat_frame_position_order_and_observer_fields ] ]
