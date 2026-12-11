(** Prompt_block_id round-trip, TurnRecord codec round-trip, and block-diff
    exactness (the "what entered/left context" question as a test). *)

open Alcotest

let block_id = testable (Fmt.of_to_string Prompt_block_id.to_string) Prompt_block_id.equal
let turn_ref_t =
  testable (Fmt.of_to_string Ids.Turn_ref.to_string) Ids.Turn_ref.equal

(* ── Prompt_block_id ──────────────────────────────────── *)

let test_block_id_roundtrip () =
  List.iter
    (fun block ->
      match Prompt_block_id.of_string (Prompt_block_id.to_string block) with
      | Ok decoded ->
        check block_id
          (Printf.sprintf "roundtrip %s" (Prompt_block_id.to_string block))
          block
          decoded
      | Error error -> failf "current block failed to decode: %s" error)
    Prompt_block_id.all_known

let test_block_id_unknown_rejected () =
  match Prompt_block_id.of_string "future_block" with
  | Ok _ -> fail "decoded an unknown block id"
  | Error message ->
    check bool "unknown block id is explicit" true
      (Astring.String.is_infix ~affix:"unknown prompt block id" message)

(* Recurring world-state blocks stay on the first provider round of a turn;
   the separately issued Goal snapshot and a genuine mid-turn operator note
   ride a post-tool round. Pinned per constructor so a new block declares its class rather
   than inheriting one (task-514). [Temporal_summary] is pinned [false] on
   purpose: a round after tool results carries no clock, and letting it ride
   would end every tool round's request with a User message again. *)
let test_block_id_post_tool_round_classes () =
  let pinned =
    [ (Prompt_block_id.Keeper_instructions, true)
    ; (Prompt_block_id.Dynamic_context, false)
    ; (Prompt_block_id.Active_goals, true)
    ; (Prompt_block_id.Direct_input_source, true)
    ; (Prompt_block_id.Completion_authority, true)
    ; (Prompt_block_id.Goals_awaiting_proof, true)
    ; (Prompt_block_id.Constitution_amendments, true)
    ; (Prompt_block_id.Temporal_summary, false)
    ; (Prompt_block_id.Memory_os_recall, false)
    ; (Prompt_block_id.Librarian_working_context, false)
    ; (Prompt_block_id.Recalled_memory, false)
    ; (Prompt_block_id.Recalled_memory_status, false)
    ; (Prompt_block_id.Operator_note, true)
    ; (Prompt_block_id.Skill_compositions, false)
    ; (Prompt_block_id.Arrived_stimuli, true)
    ; (Prompt_block_id.Meter, true)
    ]
  in
  List.iter
    (fun (block, expected) ->
      check bool
        (Printf.sprintf "post-tool class of %s" (Prompt_block_id.to_string block))
        expected
        (Prompt_block_id.injected_on_post_tool_round block))
    pinned;
  (* The table is written by hand, so a constructor added to [all_known]
     without a row here would pass unpinned. *)
  List.iter
    (fun block ->
      check bool
        (Printf.sprintf "post-tool class of %s is pinned" (Prompt_block_id.to_string block))
        true
        (List.exists (fun (row, _) -> Prompt_block_id.equal row block) pinned))
    Prompt_block_id.all_known

(* A resumed official-client session keeps the recall body it holds, so an
   unchanged body is not sent again. The status line names its turn, so each
   turn's line is new even when the words repeat. *)
let test_block_id_resend_classes_of_the_recall_blocks () =
  check bool "the recall body is not sent again when the session holds it" false
    (Prompt_block_id.resent_when_held Prompt_block_id.Recalled_memory);
  check bool "the recall status line is sent every resume" true
    (Prompt_block_id.resent_when_held Prompt_block_id.Recalled_memory_status)

(* The keeper writes this payload into the blob and the context inspector
   reads it back in a different binary. They agree only because both go
   through the codec declared here; this pins that the codec is in fact a
   round trip, and that a listing with one bad entry fails whole rather than
   arriving short. A short listing would understate the surface, which is the
   one number the reader exists to report. *)
let test_the_tool_surface_payload_round_trips () =
  let entries =
    [ { Turn_record.name = "masc_schedule_create"; schema_bytes = 4093 }
    ; { Turn_record.name = "masc_gc"; schema_bytes = 0 }
    ]
  in
  (match
     Turn_record.tool_surface_of_json (Turn_record.tool_surface_to_json entries)
   with
   | Error detail -> failf "decode failed: %s" detail
   | Ok decoded ->
       check int "every entry survives" 2 (List.length decoded);
       check string "the first name survives" "masc_schedule_create"
         (List.hd decoded).Turn_record.name;
       check int "a zero-byte schema is a size, not an absence" 0
         (List.nth decoded 1).Turn_record.schema_bytes);
  check bool "an empty surface decodes as an empty surface" true
    (Turn_record.tool_surface_of_json (Turn_record.tool_surface_to_json [])
     = Ok []);
  List.iter
    (fun (label, json) ->
       check bool label true
         (Result.is_error (Turn_record.tool_surface_of_json json)))
    [ ( "a nameless entry fails the listing"
      , `List [ `Assoc [ "schema_bytes", `Int 4 ] ] )
    ; ( "an empty name fails the listing"
      , `List [ `Assoc [ "name", `String ""; "schema_bytes", `Int 4 ] ] )
    ; ( "a negative size fails the listing"
      , `List [ `Assoc [ "name", `String "t"; "schema_bytes", `Int (-1) ] ] )
    ; ("a non-array payload fails", `Assoc [ "name", `String "t" ])
    ]
;;

(* The Dashboard refuses a whole turn record that names a prompt block id it
   does not know (#38923), and then every row of that Keeper disappears. So the
   list it decodes against has to name exactly the ids the server writes. The
   list is read out of its TypeScript source, one quoted name per entry. *)
let test_dashboard_decoder_lists_every_block_id () =
  let source =
    In_channel.with_open_text "../dashboard/src/api/dashboard-turn-records.ts" In_channel.input_all
  in
  let opening = "export const TURN_PROMPT_BLOCK_IDS = [" in
  let start =
    match Astring.String.find_sub ~sub:opening source with
    | Some index -> index + String.length opening
    | None -> fail "the Dashboard source no longer declares TURN_PROMPT_BLOCK_IDS"
  in
  let listed =
    match Astring.String.find_sub ~start ~sub:"] as const" source with
    | None -> fail "the Dashboard block id list has no end"
    | Some finish ->
      String.sub source start (finish - start)
      |> String.split_on_char '\''
      |> List.mapi (fun index piece -> index, piece)
      |> List.filter_map (fun (index, piece) -> if index mod 2 = 1 then Some piece else None)
  in
  check (list string) "the Dashboard decodes exactly the ids the server writes"
    (List.sort String.compare (List.map Prompt_block_id.to_string Prompt_block_id.all_known))
    (List.sort String.compare listed)

(* The Dashboard decoder reads the same unmodified writer output. Keep it
   checked against the current strict codec instead of a frontend-only snapshot. *)
let test_dashboard_writer_fixture_roundtrip () =
  let lines =
    In_channel.with_open_text
      "../dashboard/src/api/fixtures/turn-record-writer.jsonl"
      In_channel.input_lines
  in
  let scopes =
    List.mapi
      (fun index line ->
        let json = Yojson.Safe.from_string line in
        match Turn_record.of_json json with
        | Error error -> failf "writer fixture row %d: %s" index error
        | Ok record ->
          check bool "writer fixture keeps its exact JSON shape" true
            (Yojson.Safe.equal json (Turn_record.to_json record));
          Runtime_usage_scope.to_string record.usage.scope)
      lines
  in
  check (list string) "fixture holds one row per usage scope, in variant order"
    (List.map Runtime_usage_scope.to_string
       Runtime_usage_scope.all)
    scopes
(* ── Turn_ref ─────────────────────────────────────────── *)

let test_turn_ref_roundtrip () =
  let r =
    Ids.Turn_ref.make ~trace_id:"trace-1780648779957-00000" ~absolute_turn:4071
  in
  check string "to_string" "trace-1780648779957-00000#4071"
    (Ids.Turn_ref.to_string r);
  (match Ids.Turn_ref.of_string (Ids.Turn_ref.to_string r) with
   | Some back -> check turn_ref_t "of_string roundtrip" r back
   | None -> fail "of_string returned None on its own output");
  check string "trace_id accessor" "trace-1780648779957-00000"
    (Ids.Turn_ref.trace_id r);
  check int "absolute_turn accessor" 4071 (Ids.Turn_ref.absolute_turn r)

let test_turn_ref_trace_with_hash () =
  (* trace_id containing '#' still parses: split on the LAST '#'. *)
  match Ids.Turn_ref.of_string "weird#trace#12" with
  | Some r ->
    check string "trace keeps inner '#'" "weird#trace" (Ids.Turn_ref.trace_id r);
    check int "turn is the last segment" 12 (Ids.Turn_ref.absolute_turn r)
  | None -> fail "expected Some for a trace_id containing '#'"

let test_turn_ref_rejects_malformed () =
  check bool "no separator -> None" true (Ids.Turn_ref.of_string "noseparator" = None);
  check bool "non-int suffix -> None" true (Ids.Turn_ref.of_string "trace#abc" = None);
  check bool "empty trace -> None" true (Ids.Turn_ref.of_string "#4" = None)

(* The 61 rows in #30190 that named a deepseek profile next to GLM's 200,000
   were all error-path rows, and the number they carried was the turn budget,
   not that profile's window. Both halves of the contract are pinned here: the
   number recorded is the budget the prompt was shaped to, and the error path
   records no number at all. *)
let test_context_window_records_the_turn_budget () =
  Alcotest.(check (option int))
    "a completed turn records the budget it was shaped to"
    (Some 200_000)
    (Masc.Keeper_turn_record_writer.context_window_of_turn
       ~turn_budget:200_000
       `Produced_result)

let test_context_window_absent_on_the_error_path () =
  Alcotest.(check (option int))
    "an errored turn records no ceiling"
    None
    (Masc.Keeper_turn_record_writer.context_window_of_turn
       ~turn_budget:200_000
       `Errored)

let () =
  run "turn_record"
    [ ( "prompt_block_id"
      , [ test_case "all known constructors roundtrip" `Quick test_block_id_roundtrip
        ; test_case "unknown block rejected" `Quick test_block_id_unknown_rejected
        ; test_case "post-tool round classes" `Quick
            test_block_id_post_tool_round_classes
        ; test_case "resend classes of the recall blocks" `Quick
            test_block_id_resend_classes_of_the_recall_blocks
        ] )
    ; ( "codec"
      , [ test_case "Dashboard writer fixture uses the current strict codec" `Quick
            test_dashboard_writer_fixture_roundtrip
        ; test_case "dashboard decoder lists every block id" `Quick
            test_dashboard_decoder_lists_every_block_id
        ] )
    
    ; ( "context_window"
      , [ test_case "records the turn budget" `Quick
            test_context_window_records_the_turn_budget
        ; test_case "absent on the error path" `Quick
            test_context_window_absent_on_the_error_path
        ; test_case "the tool surface payload round trips" `Quick
            test_the_tool_surface_payload_round_trips
        ] )
    
    ; ( "turn_ref"
      , [ test_case "make/to_string/of_string roundtrip" `Quick
            test_turn_ref_roundtrip
        ; test_case "trace_id with '#' splits on last separator" `Quick
            test_turn_ref_trace_with_hash
        ; test_case "of_string rejects malformed" `Quick
            test_turn_ref_rejects_malformed
        ] )
    ]
