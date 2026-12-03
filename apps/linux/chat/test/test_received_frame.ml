(* Frame positions and frame decoding, over every frame the server's
   fixtures hold. *)

open Masc_desktop_chat

let position =
  Alcotest.testable
    (fun ppf (p : Received_frame.position) -> Format.fprintf ppf "%d:%d" p.seq p.ordinal)
    ( = )

let positions () =
  let check id expected =
    Alcotest.check (Alcotest.option position) id expected
      (Received_frame.position_of_sse_id id)
  in
  check "0:0" (Some { seq = 0; ordinal = 0 });
  check "12:3" (Some { seq = 12; ordinal = 3 });
  List.iter
    (fun id -> check id None)
    [ ""; "1"; "1:2:3"; "01:1"; "1:01"; "-1:0"; "+1:0"; "a:b"; "1:"; ":1";
      "0x1:0"; "1_0:0"; "99999999999999999999999:0" ]

let compare_positions () =
  let p seq ordinal : Received_frame.position = { seq; ordinal } in
  Alcotest.(check bool) "seq first" true
    (Received_frame.compare_position (p 1 9) (p 2 0) < 0);
  Alcotest.(check bool) "then ordinal" true
    (Received_frame.compare_position (p 2 0) (p 2 1) < 0);
  Alcotest.(check int) "equal" 0 (Received_frame.compare_position (p 3 4) (p 3 4))

let every_fixture_decodes () =
  List.iter
    (fun (name, bytes) ->
      let frames = Fixtures.frames ~name bytes in
      Alcotest.(check bool) (name ^ " has frames") true (frames <> []))
    (Fixtures.all ())

(* A response opens with RUN_STARTED without a position; every journal
   frame after it has one. *)
let opens_the_run (received : Received_frame.t) =
  match received.frame with
  | Keeper_chat_wire_t.Run_started _ -> Option.is_none received.position
  | Run_finished _ | Run_error _ | Text_message_start _ | Text_message_content _
  | Text_message_end _ | Reasoning_start _ | Reasoning_message_start _
  | Reasoning_message_content _ | Reasoning_message_end _ | Reasoning_end _
  | Tool_call_start _ | Tool_call_args _ | Tool_call_end _ | Messages_snapshot _
  | Custom _ ->
    false

let responses_open_with_run_started () =
  List.iter
    (fun (name, bytes) ->
      match Fixtures.frames ~name bytes with
      | first :: rest ->
        Alcotest.(check bool) (name ^ " opens with RUN_STARTED") true (opens_the_run first);
        Alcotest.(check bool) (name ^ " has no second opening") false
          (List.exists opens_the_run rest)
      | [] -> Alcotest.failf "%s has no frames" name)
    (Fixtures.responses ())

let run_error = {|{"type":"RUN_ERROR","timestamp":1,"message":"m"}|}

let custom ?(name = "masc.KEEPER_TURN_STARTED") ?(metadata = {|,"metadata":{"masc":{"threadId":"keeper:imp"}}|}) () =
  Printf.sprintf {|{"type":"CUSTOM","timestamp":1,"name":%S,"value":{}%s}|} name metadata

let event ?id data : Sse.event = { name = None; id; data }

let refusals () =
  let refused name event =
    match Received_frame.of_event event with
    | Ok (Frame _) -> Alcotest.failf "%s decoded" name
    | Ok (Unrecognized _) -> Alcotest.failf "%s taken as unrecognized" name
    | Error _ -> ()
  in
  refused "an id that is no position" (event ~id:"x" run_error);
  refused "not JSON" (event "{");
  refused "a known type missing a field" (event {|{"type":"RUN_ERROR","timestamp":1}|});
  refused "junk after the frame" (event (run_error ^ " x"));
  refused "two frames in one data" (event (run_error ^ "\n" ^ run_error));
  refused "bytes that are not UTF-8"
    (event ({|{"type":"RUN_ERROR","timestamp":1,"message":"ok |} ^ "\xff\xfe" ^ {| bad"}|}));
  refused "a CUSTOM with an unknown name and no metadata" (event (custom ~name:"masc.KEEPER_NEW_THING" ~metadata:"" ()));
  refused "a known kind with a stray unknown name" (event {|{"type":"RUN_ERROR","timestamp":1,"name":"x"}|})

let unrecognized_name =
  Alcotest.testable
    (fun ppf -> function
      | Received_frame.Kind name -> Format.fprintf ppf "Kind %s" name
      | Custom_name name -> Format.fprintf ppf "Custom_name %s" name)
    ( = )

let newer_names () =
  let unrecognized name expected event =
    match Received_frame.of_event event with
    | Ok (Unrecognized { name = got; position }) ->
      Alcotest.check unrecognized_name name expected got;
      position
    | Ok (Frame _) -> Alcotest.failf "%s decoded as a known frame" name
    | Error error -> Alcotest.failf "%s refused: %s" name (Fixtures.stream_error_message error)
  in
  let position = unrecognized "a kind added later" (Kind "STEP_STARTED") (event ~id:"3:0" {|{"type":"STEP_STARTED","timestamp":1}|}) in
  Alcotest.(check bool) "keeps its position" true (position = Some { Received_frame.seq = 3; ordinal = 0 });
  ignore
    (unrecognized "a CUSTOM name added later" (Custom_name "masc.KEEPER_NEW_THING")
       (event (custom ~name:"masc.KEEPER_NEW_THING" ())));
  match Received_frame.of_event (event (custom ())) with
  | Ok (Frame { frame = Custom _; _ }) -> ()
  | Ok
      (Frame
        {
          frame =
            ( Run_started _ | Run_finished _ | Run_error _ | Text_message_start _ | Text_message_content _
            | Text_message_end _ | Reasoning_start _ | Reasoning_message_start _ | Reasoning_message_content _
            | Reasoning_message_end _ | Reasoning_end _ | Tool_call_start _ | Tool_call_args _ | Tool_call_end _
            | Messages_snapshot _ );
          _;
        })
  | Ok (Unrecognized _)
  | Error _ ->
    Alcotest.fail "a known CUSTOM did not decode as Custom"

let () =
  Alcotest.run "received_frame"
    [
      ( "position",
        [
          Alcotest.test_case "sse ids" `Quick positions;
          Alcotest.test_case "order" `Quick compare_positions;
        ] );
      ( "fixtures",
        [
          Alcotest.test_case "every frame decodes" `Quick every_fixture_decodes;
          Alcotest.test_case "RUN_STARTED first" `Quick responses_open_with_run_started;
        ] );
      ("refusals", [ Alcotest.test_case "not frames" `Quick refusals ]);
      ("newer names", [ Alcotest.test_case "unrecognized, not refused" `Quick newer_names ]);
    ]
