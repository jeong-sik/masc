(* The AG-UI frames the server writes today decode into the keeper_chat_wire
   types, and writing the decoded value back gives the same JSON value.

   Each case builds an event with one Ag_ui constructor and one option
   combination a call site passes, encodes it with the server's encoder
   (Ag_ui.event_to_json), and reads it with the atd-generated reader. The
   comparison is on JSON values: object key order is not part of the wire. *)

module Wire_j = Keeper_chat_wire.Keeper_chat_wire_j
module Wire_t = Keeper_chat_wire.Keeper_chat_wire_t

let cases = Agui_frame_cases.cases
let normalize = Agui_frame_cases.normalize

let json = Alcotest.testable Yojson.Safe.pretty_print Yojson.Safe.equal

let test_case (name, event) =
  Alcotest.test_case name `Quick (fun () ->
    let written = Yojson.Safe.to_string (Ag_ui.event_to_json event) in
    let frame = Wire_j.frame_of_string written in
    let rewritten = Wire_j.string_of_frame frame in
    Alcotest.check json "same JSON value"
      (normalize (Yojson.Safe.from_string written))
      (normalize (Yojson.Safe.from_string rewritten)))

(* The wire types refuse frames the server must not write. *)
let refuses name raw =
  Alcotest.test_case name `Quick (fun () ->
    match Wire_j.frame_of_string raw with
    | (_ : Wire_t.frame) -> Alcotest.failf "decoded %s" raw
    | exception Atdgen_runtime.Oj_run.Error _ -> ()
    | exception Yojson.Json_error _ -> ())

let refusals =
  [ refuses "TEXT_MESSAGE_CONTENT without delta"
      {|{"type":"TEXT_MESSAGE_CONTENT","timestamp":1,"messageId":"m","metadata":{"masc":{"threadId":"t"}}}|}
  ; refuses "TOOL_CALL_START without toolCallName"
      {|{"type":"TOOL_CALL_START","timestamp":1,"metadata":{"masc":{"threadId":"t","toolStreamScope":1,"toolCallBlockIndex":0}}}|}
  ; refuses "RUN_ERROR without message" {|{"type":"RUN_ERROR","timestamp":1}|}
  ; refuses "a timestamp with a fraction of a millisecond"
      {|{"type":"RUN_STARTED","threadId":"t","timestamp":1.5,"runId":"r"}|}
  ; refuses "a frame kind the server does not write" {|{"type":"STATE_SNAPSHOT","timestamp":1}|}
  ; refuses "threadId at the top of a TEXT_MESSAGE_END, outside metadata.masc"
      {|{"type":"TEXT_MESSAGE_END","threadId":"t","timestamp":1,"messageId":"m"}|}
  ; refuses "metadata.masc without threadId"
      {|{"type":"TEXT_MESSAGE_END","timestamp":1,"messageId":"m","metadata":{"masc":{}}}|}
  ; refuses "TOOL_CALL_END without toolCallId"
      {|{"type":"TOOL_CALL_END","timestamp":1,"metadata":{"masc":{"threadId":"t","toolStreamScope":1,"toolCallBlockIndex":0}}}|}
  ]

let tool_frame_ids event =
  match Wire_j.frame_of_string (Yojson.Safe.to_string (Ag_ui.event_to_json event)) with
  | Wire_t.Tool_call_start { tool_call_id; metadata = { masc; _ }; _ }
  | Wire_t.Tool_call_args { tool_call_id; metadata = { masc; _ }; _ }
  | Wire_t.Tool_call_end { tool_call_id; metadata = { masc; _ }; _ } ->
    tool_call_id, masc.provider_tool_call_id
  | Wire_t.Run_started _ | Wire_t.Run_finished _ | Wire_t.Run_error _
  | Wire_t.Text_message_start _ | Wire_t.Text_message_content _
  | Wire_t.Text_message_end _ | Wire_t.Reasoning_start _
  | Wire_t.Reasoning_message_start _ | Wire_t.Reasoning_message_content _
  | Wire_t.Reasoning_message_end _ | Wire_t.Reasoning_end _ | Wire_t.Messages_snapshot _
  | Wire_t.Custom _ ->
    Alcotest.fail "not a TOOL_CALL frame"

(* The server names a tool call by its run, turn and occurrence
   (RFC-agui-1-0-conformance D2), and the provider's id rides in
   metadata.masc. *)
let tool_call_ids =
  let call = Agui_frame_cases.call in
  [ Alcotest.test_case "every frame of a call carries the server id" `Quick (fun () ->
      let expected = "keeper-tool-keeper-operation-run-op-1-17-3-1" in
      Alcotest.(check string) "Ag_ui.tool_call_id" expected (Ag_ui.tool_call_id call);
      List.iter (fun event ->
        Alcotest.(check (pair string (option string))) "toolCallId, providerToolCallId"
          (expected, Some "toolu_01") (tool_frame_ids event))
        [ Ag_ui.tool_call_start ~thread_id:"t" ~tool_call_name:"shell" call
        ; Ag_ui.tool_call_args ~thread_id:"t" call ~delta:"{"
        ; Ag_ui.tool_call_end ~thread_id:"t" call ])
  ; Alcotest.test_case "a call without a provider id still has the server id" `Quick (fun () ->
      Alcotest.(check (pair string (option string))) "toolCallId, providerToolCallId"
        ("keeper-tool-keeper-operation-run-op-1-17-3-1", None)
        (tool_frame_ids
           (Ag_ui.tool_call_end ~thread_id:"t" Agui_frame_cases.bare_call)))
  ; Alcotest.test_case "no two calls share an id, even when the run id holds a -" `Quick
      (fun () ->
        let ids =
          List.concat_map (fun run_id ->
            List.concat_map (fun turn ->
              List.concat_map (fun stream_scope ->
                List.map (fun block_index ->
                  Ag_ui.tool_call_id
                    { call with run_id; turn
                    ; occurrence = { call.occurrence with stream_scope; block_index } })
                  [ 0; 1; 12 ])
                [ 0; 1; 2 ])
              [ 1; 12; 21 ])
            [ "r"; "r-1"; "r-1-2"; "r-12" ]
        in
        Alcotest.(check int) "distinct ids" (List.length ids)
          (List.length (List.sort_uniq String.compare ids)))
  ]

(* Frames carry whole milliseconds; a whole-millisecond time read back as
   seconds gives the same value. *)
let timestamp_ms =
  Alcotest.test_case "seconds to whole milliseconds" `Quick (fun () ->
    List.iter (fun (seconds, ms) ->
      Alcotest.(check int) (Printf.sprintf "%.6f" seconds) ms (Ag_ui.timestamp_ms seconds))
      [ 0., 0; 13., 13_000; 1795821563.25, 1795821563250; 1795821563.2504, 1795821563250;
        1795821563.2506, 1795821563251 ];
    List.iter (fun ms ->
      Alcotest.(check int) (string_of_int ms) ms (Ag_ui.timestamp_ms (Float.of_int ms /. 1000.)))
      [ 1; 999; 1795821563123; 1795821563999; 9007199254740 ])

(* Every committed fixture frame, the CUSTOM ones cut from the server
   projection included (Custom_name_cases), reads into the wire types and
   writes back the same value. *)
let fixture_frames =
  let fixture = Yojson.Safe.from_file "../../apps/fixtures/keeper_chat/agui_frames.json" in
  List.map
    (fun item ->
      let name = Yojson.Safe.Util.(member "case" item |> to_string) in
      let frame = Yojson.Safe.Util.member "frame" item in
      Alcotest.test_case name `Quick (fun () ->
        let rewritten = Wire_j.string_of_frame (Wire_j.frame_of_string (Yojson.Safe.to_string frame)) in
        Alcotest.check json "same JSON value" (normalize frame)
          (normalize (Yojson.Safe.from_string rewritten))))
    (Yojson.Safe.Util.to_list fixture)

let () =
  Alcotest.run "keeper_chat_wire_ag_ui"
    [ "server frames decode", List.map test_case cases; "refused frames", refusals;
      "timestamp", [ timestamp_ms ]; "tool call ids", tool_call_ids;
      "fixture frames decode", fixture_frames ]
