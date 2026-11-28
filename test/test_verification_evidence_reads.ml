open Alcotest
open Masc
module T = Agent_core.Types
module Contract = Agent_core.Tool_contract
module Projection = Agent_core.Agent.Execution_projection
module E = Verification_evidence_reads

let settled ?(attempt_admitted=true) ?(outcome=T.Tool_succeeded) ~tool_name ~input ~sequence () =
  let id = "call-" ^ string_of_int sequence in
  let invocation = Contract.Invocation.create ~tool_use_id:id ~turn:sequence
    ~schedule:{Contract.planned_index=0; batch_index=0; batch_size=1;
               execution_mode=Contract.Serial}
    ~completion:Contract.Continue_after_success in
  {Projection.invocation; tool_name; input;
   result=Llm_provider.Types.ToolResult {tool_use_id=id; content="done"; outcome; json=None; content_blocks=None};
   attempt_admitted; settlement_seq=sequence}

let report = settled ~tool_name:Task.Anti_rationalization.report_tool_name ~input:(`Assoc []) ~sequence:9 ()

let kind_name (read : E.read) = match read.kind with Record -> "record" | Live -> "live" | Other -> "other"

let test_each_tool_of_the_surface_has_a_kind () =
  check bool "the readers of the captured record are record reads" true
    (E.kind_of_tool "masc_board_post_get" = E.Record && E.kind_of_tool "masc_fusion_status" = E.Record
     && E.kind_of_tool "keeper_tasks_list" = E.Record && E.kind_of_tool "keeper_artifact_read" = E.Record);
  check bool "the lookups at review time are live reads" true
    (E.kind_of_tool "tool_read_file" = E.Live && E.kind_of_tool "tool_search_files" = E.Live
     && E.kind_of_tool "masc_web_fetch" = E.Live);
  check bool "the report is not a read" true
    (E.kind_of_tool Task.Anti_rationalization.report_tool_name = E.Other);
  check bool "a tool the surface does not list is other" true (E.kind_of_tool "fixture_read" = E.Other)

let test_reads_keep_the_order_and_leave_the_report_out () =
  let calls =
    [ [ settled ~tool_name:"masc_web_fetch"
          ~input:(`Assoc ["url", `String "https://example.invalid/pr/1"]) ~sequence:1 ()
      ; settled ~tool_name:"keeper_artifact_read"
          ~input:(`Assoc ["sha256", `String (String.make 64 'a'); "offset", `Int 0]) ~sequence:2 ()
      ; report ]
    ; [ settled ~tool_name:"masc_board_post_get" ~input:(`Assoc ["post_id", `String "p-1"]) ~sequence:3 ()
      ; settled ~attempt_admitted:false ~tool_name:"tool_read_file"
          ~input:(`Assoc ["file_path", `String "notes.md"]) ~sequence:4 () ] ] in
  match E.reads_of_calls ~journaled:calls ~unjournaled:0 with
  | Unavailable detail -> fail detail
  | Reads { reads; _ } ->
    check (list string) "every call except the report, in settlement order"
      [ "masc_web_fetch"; "keeper_artifact_read"; "masc_board_post_get"; "tool_read_file" ]
      (List.map (fun (read : E.read) -> read.tool) reads);
    check (list string) "each read says what it read" [ "live"; "record"; "record"; "live" ]
      (List.map kind_name reads);
    check (list bool) "a call the gate refused did not succeed" [ true; true; true; false ]
      (List.map (fun (read : E.read) -> read.succeeded) reads)

let test_a_failed_tool_did_not_succeed () =
  let failed =
    settled ~outcome:(T.Tool_failed {failure_kind=T.Reported_tool_error; error_class=None})
      ~tool_name:"masc_web_fetch" ~input:(`Assoc []) ~sequence:1 () in
  match E.reads_of_calls ~journaled:[ [ failed ] ] ~unjournaled:0 with
  | Unavailable detail -> fail detail
  | Reads { reads = [ read ]; _ } ->
    check bool "a tool that answered with a failure is kept and marked" true (not read.succeeded)
  | Reads _ -> fail "one call was given"

let test_the_verdict_object_counts_what_was_read () =
  let calls =
    [ [ settled ~tool_name:"masc_web_fetch"
          ~input:(`Assoc ["url", `String "https://example.invalid/a"]) ~sequence:1 ()
      ; settled ~tool_name:"keeper_artifact_read"
          ~input:(`Assoc ["sha256", `String (String.make 64 'b')]) ~sequence:2 () ] ] in
  let open Yojson.Safe.Util in
  let json = E.reads_of_calls ~journaled:calls ~unjournaled:0 |> E.to_yojson in
  check int "one record read" 1 (member "record" json |> to_int);
  check int "one live read" 1 (member "live" json |> to_int);
  check int "no other read" 0 (member "other" json |> to_int);
  check bool "a read carries its kind, tool, input and outcome" true
    (Yojson.Safe.equal
       (member "reads" json |> to_list |> List.hd)
       (`Assoc [ "kind", `String "live"; "tool", `String "masc_web_fetch"
               ; "input", `Assoc ["url", `String "https://example.invalid/a"]; "succeeded", `Bool true ]))

let test_a_review_that_read_nothing_says_so () =
  check bool "a report alone lists no reads" true
    (Yojson.Safe.equal (E.to_yojson (E.reads_of_calls ~journaled:[ [ report ] ] ~unjournaled:0))
       (`Assoc [ "reads", `List []; "record", `Int 0; "live", `Int 0; "other", `Int 0
               ; "unjournaled", `Int 0 ]))

(* An official client's session keeps no call journal. It is counted, its
   reads are not invented, and the journaled executions beside it are still
   listed. *)
let test_an_execution_without_a_journal_is_counted_not_listed () =
  let open Yojson.Safe.Util in
  let journaled =
    [ [ settled ~tool_name:"tool_read_file" ~input:(`Assoc ["file_path", `String "notes.md"])
          ~sequence:1 () ] ] in
  let beside = E.reads_of_calls ~journaled ~unjournaled:2 |> E.to_yojson in
  check int "the journaled execution's read is listed" 1 (member "live" beside |> to_int);
  check int "two executions kept no journal" 2 (member "unjournaled" beside |> to_int);
  check bool "a review run only by sessions without a journal lists nothing and says why" true
    (Yojson.Safe.equal (E.to_yojson (E.reads_of_calls ~journaled:[] ~unjournaled:1))
       (`Assoc [ "reads", `List []; "record", `Int 0; "live", `Int 0; "other", `Int 0
               ; "unjournaled", `Int 1 ]))

let test_a_long_input_is_carried_as_a_preview () =
  let long = String.make 600 'x' in
  match
    E.reads_of_calls ~journaled:
      [ [ settled ~tool_name:"tool_read_file" ~input:(`Assoc ["file_path", `String long]) ~sequence:1 () ] ]
      ~unjournaled:0
  with
  | Unavailable detail -> fail detail
  | Reads { reads = [ { input = `Assoc [ "file_path", `String carried ]; _ } ]; _ } ->
    check bool "the input is shortened the way a run observation is" true
      (String.length carried < String.length long && String.length carried > 0)
  | Reads _ -> fail "one call was given"

let test_an_unavailable_reading_names_its_reason () =
  check bool "nothing is listed when the journals could not be read" true
    (Yojson.Safe.equal (E.to_yojson (Unavailable "original execution has an unsettled effect"))
       (`Assoc [ "unavailable", `String "original execution has an unsettled effect" ]))

let () =
  Alcotest.run "verdict evidence reads"
    [ "projection",
      [ test_case "each tool of the review surface has a kind" `Quick test_each_tool_of_the_surface_has_a_kind
      ; test_case "reads keep the order and leave the report out" `Quick test_reads_keep_the_order_and_leave_the_report_out
      ; test_case "a tool that failed did not succeed" `Quick test_a_failed_tool_did_not_succeed
      ; test_case "the verdict object counts what was read" `Quick test_the_verdict_object_counts_what_was_read
      ; test_case "a review that read nothing says so" `Quick test_a_review_that_read_nothing_says_so
      ; test_case "an execution without a journal is counted, not listed"
          `Quick test_an_execution_without_a_journal_is_counted_not_listed
      ; test_case "a long input is carried as a preview" `Quick test_a_long_input_is_carried_as_a_preview
      ; test_case "an unavailable reading names its reason" `Quick test_an_unavailable_reading_names_its_reason ] ]
