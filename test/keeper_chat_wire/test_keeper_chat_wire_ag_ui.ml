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

let () =
  Alcotest.run "keeper_chat_wire_ag_ui"
    [ "server frames decode", List.map test_case cases; "refused frames", refusals;
      "timestamp", [ timestamp_ms ] ]
