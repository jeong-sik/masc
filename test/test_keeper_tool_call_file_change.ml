(** Tests for [Keeper_tool_call_file_change].

    The fixtures are shaped after rows the live log actually holds
    (~/.masc/tool_calls/2026-08/*.jsonl, read 2026-08-24), not after the
    writer's source: the projection's job is to read what is on disk, and a
    fixture derived from the writer would pass even if the two drifted. *)

open Alcotest
open Masc

module Change = Keeper_tool_call_file_change
module Evidence = Keeper_file_change_evidence

(* One logged call. Only the fields the projection reads are spelled; a real
   row carries about thirty more, and listing them here would make the test
   about the writer's schema instead of about what the reader needs. *)
let row ?(keeper = "fixture-keeper") ?(descriptor_id = "agent.edit_file")
    ?(target_path = "repos/masc/test/test_keeper_tool_call_file_change.ml")
    ?(outcome_fields = [ ("disposition", `String "completed") ]) ?endpoint
    ?(turn = Some 2459) ?trace_id ?keeper_turn_id ?(task_id = Some "task-475")
    ?(execution_id = Some "exec-1787533327603-0173") ?line_evidence
    ?(ts = 1787533327.603755) input =
  let optional name = function None -> [] | Some value -> [ (name, value) ] in
  `Assoc
    ([ ("ts", `Float ts)
     ; ("keeper", `String keeper)
     ; ("input", input)
     ; ("route_evidence", `Assoc [ ("descriptor_id", `String descriptor_id) ])
     ; ( "action_radius"
       , `Assoc
           (("target_path", `String target_path)
            :: optional "endpoint" (Option.map (fun name -> `String name) endpoint)) )
    ]
    @ outcome_fields
    @ optional "turn" (Option.map (fun t -> `Int t) turn)
    @ optional "trace_id" (Option.map (fun id -> `String id) trace_id)
    @ optional "keeper_turn_id" (Option.map (fun n -> `Int n) keeper_turn_id)
    @ optional "task_id" (Option.map (fun t -> `String t) task_id)
    @ optional "execution_id" (Option.map (fun id -> `String id) execution_id)
    @ optional "file_change_evidence" line_evidence)
;;

let edit_input ?(replace_all = None) ~before ~after () =
  let optional = match replace_all with None -> [] | Some b -> [ ("replace_all", `Bool b) ] in
  `Assoc ([ ("file_path", `String "test/x.ml"); ("old_string", `String before)
          ; ("new_string", `String after) ] @ optional)
;;

let classify row = Change.classify row

let change_of row =
  match classify row with
  | Change.File_change change -> change
  | Change.Not_a_file_change -> fail "expected a file change, got Not_a_file_change"
  | Change.Unreadable _ -> fail "expected a file change, got Unreadable"
;;

(* An edit keeps both sides of the swap. This is the whole reason the
   projection exists: the durable transcript drops the arguments, and this is
   where the before/after text still is. *)
let test_edit_carries_both_sides () =
  let change = change_of (row (edit_input ~before:"let x = 1" ~after:"let x = 2" ())) in
  match change.Change.kind with
  | Change.Edited { before; after; replace_all } ->
      check string "before" "let x = 1" before;
      check string "after" "let x = 2" after;
      check bool "replace_all defaults to one occurrence" false replace_all
  | Change.Written _ | Change.Inserted _ | Change.Materialized _ | Change.Received_from_host -> fail "expected Edited"
;;

let test_edit_reads_replace_all () =
  let change =
    change_of (row (edit_input ~replace_all:(Some true) ~before:"a" ~after:"b" ()))
  in
  match change.Change.kind with
  | Change.Edited { replace_all; _ } -> check bool "replace_all" true replace_all
  | Change.Written _ | Change.Inserted _ | Change.Materialized _ | Change.Received_from_host -> fail "expected Edited"
;;

let test_write_carries_content () =
  let change =
    change_of
      (row ~descriptor_id:"agent.write_file"
         (`Assoc [ ("file_path", `String "x.ml"); ("content", `String "whole body") ]))
  in
  match change.Change.kind with
  | Change.Written { content } -> check string "content" "whole body" content
  | Change.Edited _ | Change.Inserted _ | Change.Materialized _ | Change.Received_from_host -> fail "expected Written"
;;

let test_edit_carries_producer_line_evidence_through_redaction () =
  let original_secret =
    List.init 9 (fun index -> Printf.sprintf "secret-%d" index)
    |> String.concat "\n"
  in
  let evidence =
    Evidence.edited
      [ Evidence.edit_occurrence
          ~old_start_line:12
          ~new_start_line:12
          ~old_string:original_secret
          ~new_string:"safe"
      ]
  in
  let change =
    change_of
      (row
         ~line_evidence:(Evidence.to_yojson evidence)
         (edit_input ~before:"[REDACTED]" ~after:"safe" ()))
  in
  let projected = Change.to_json change in
  check string "same typed evidence reaches the endpoint"
    (Evidence.to_yojson evidence |> Yojson.Safe.to_string)
    (Yojson.Safe.Util.member "line_evidence" projected
     |> Yojson.Safe.to_string)
;;

let test_legacy_row_has_no_invented_line_evidence () =
  let change =
    change_of (row (edit_input ~before:"old" ~after:"new" ()))
  in
  check bool "historical row remains range-less" true
    (Option.is_none change.Change.line_evidence)
;;

let test_oversized_edit_keeps_count_and_explicitly_omits_ranges () =
  let occurrence_count = Evidence.max_recorded_edit_occurrences + 1 in
  let evidence = Evidence.edited_ranges_omitted ~occurrence_count in
  let change =
    change_of
      (row
         ~line_evidence:(Evidence.to_yojson evidence)
         (edit_input
            ~replace_all:(Some true)
            ~before:"old"
            ~after:"new"
            ()))
  in
  match change.Change.line_evidence with
  | Some (Evidence.Edited { occurrence_count = actual; occurrences = None }) ->
    check int "exact count" occurrence_count actual
  | _ -> fail "expected bounded Edit evidence"
;;

let expect_malformed label row =
  match classify row with
  | Change.Unreadable (Change.Malformed _) -> ()
  | Change.Unreadable Change.Input_exceeded_log_budget ->
    failf "%s: expected malformed evidence, got log budget" label
  | Change.File_change _ -> failf "%s: malformed evidence was accepted" label
  | Change.Not_a_file_change -> failf "%s: file change was classified as a read" label
;;

let test_invalid_file_change_evidence_is_rejected () =
  let edit_evidence =
    Evidence.edited
      [ Evidence.edit_occurrence
          ~old_start_line:2
          ~new_start_line:2
          ~old_string:"old"
          ~new_string:"new"
      ]
    |> Evidence.to_yojson
  in
  expect_malformed
    "kind mismatch"
    (row
       ~descriptor_id:"agent.write_file"
       ~line_evidence:edit_evidence
       (`Assoc [ "file_path", `String "x.ml"; "content", `String "body" ]));
  expect_malformed
    "failed mutation"
    (row
       ~outcome_fields:[ ("disposition", `String "failed") ]
       ~line_evidence:edit_evidence
       (edit_input ~before:"old" ~after:"new" ()));
  expect_malformed
    "missing execution identity"
    (row
       ~execution_id:None
       ~line_evidence:edit_evidence
       (edit_input ~before:"old" ~after:"new" ()));
  expect_malformed
    "count mismatch"
    (row
       ~line_evidence:
         (`Assoc
           [ "kind", `String "edit"
           ; "occurrence_count", `Int 1
           ; "occurrences", `List []
           ])
       (edit_input ~before:"old" ~after:"new" ()));
  expect_malformed
    "invalid line range"
    (row
       ~line_evidence:
         (`Assoc
           [ "kind", `String "edit"
           ; "occurrence_count", `Int 1
           ; ( "occurrences"
             , `List
                 [ `Assoc
                     [ ( "old_range"
                       , `Assoc
                           [ "start_line", `Int 4; "end_line", `Int 3 ] )
                     ; ( "new_range"
                       , `Assoc
                           [ "start_line", `Int 4; "end_line", `Int 4 ] )
                     ] ] )
           ])
       (edit_input ~before:"old" ~after:"new" ()));
  expect_malformed
    "Write range does not start at one"
    (row
       ~descriptor_id:"agent.write_file"
       ~line_evidence:
         (`Assoc
           [ "kind", `String "write"
           ; ( "new_range"
             , `Assoc [ "start_line", `Int 42; "end_line", `Int 43 ] )
           ])
       (`Assoc [ "file_path", `String "x.ml"; "content", `String "body" ]))
;;

(* The address comes from the resolver's target, so a file inside a clone is
   named the way the same file is named in anyone else's checkout. *)
let test_repo_relative_address () =
  let change = change_of (row (edit_input ~before:"a" ~after:"b" ())) in
  match change.Change.location with
  | Change.In_repo { repo_id; relative_path } ->
      check string "repo" "masc" repo_id;
      check string "path" "test/test_keeper_tool_call_file_change.ml" relative_path
  | Change.In_bundle { bundle_path } -> failf "expected In_repo, got bundle %s" bundle_path
  | Change.At_absolute_path { path } -> failf "expected In_repo, got absolute %s" path
  | Change.On_endpoint { endpoint; _ } -> failf "expected In_repo, got endpoint %s" endpoint
;;

(* A call that named an endpoint changed that endpoint's copy of the keeper's
   tree. The same path in the keeper's own clone did not change, so the
   change is kept with its endpoint and is no change of that repository file;
   the same row without the endpoint is. *)
let test_a_change_on_a_named_endpoint_is_not_a_change_of_the_keepers_clone () =
  let input = edit_input ~before:"a" ~after:"b" () in
  let named = change_of (row ~endpoint:"build-box" input) in
  (match named.Change.location with
   | Change.On_endpoint { endpoint; path } ->
     check string "endpoint" "build-box" endpoint;
     check string "the path the call gave"
       "repos/masc/test/test_keeper_tool_call_file_change.ml" path
   | Change.In_repo { repo_id; _ } -> failf "expected On_endpoint, got repo %s" repo_id
   | Change.In_bundle { bundle_path } -> failf "expected On_endpoint, got bundle %s" bundle_path
   | Change.At_absolute_path { path } -> failf "expected On_endpoint, got absolute %s" path);
  let own = change_of (row input) in
  let of_this_file =
    Change.for_repo_file ~repo_id:"masc" ~codebase:None
      ~relative_path:"test/test_keeper_tool_call_file_change.ml"
  in
  check int "the keeper's own edit is a change of the repository file" 1
    (List.length (of_this_file [ own ]));
  check int "the edit on a named endpoint is not" 0 (List.length (of_this_file [ named ]));
  (match Yojson.Safe.Util.member "location" (Change.to_json named) with
   | `Assoc fields ->
     check bool "the JSON names the endpoint" true
       (List.assoc_opt "kind" fields = Some (`String "endpoint")
        && List.assoc_opt "endpoint" fields = Some (`String "build-box"))
   | _ -> fail "location is not an object");
  (* A row whose arguments passed the log budget still says which endpoint
     it was for, because the radius carries it. *)
  let tally = Change.classify_all [ row ~endpoint:"build-box" (`String "{\"file_path\": …") ] in
  check int "the over-budget row is unreadable" 1 (List.length tally.Change.unreadable_rows);
  check int "and is not an unreadable change of the repository file" 0
    (List.length
       (Change.unreadable_for_repo_file ~repo_id:"masc" ~codebase:None
          ~relative_path:"test/test_keeper_tool_call_file_change.ml" tally.Change.unreadable_rows));
  (* The writer states a name or null. Anything else is not placed anywhere. *)
  let with_radius_endpoint value =
    match row input with
    | `Assoc fields ->
      Change.classify
        (`Assoc
            (("action_radius"
             , `Assoc
                 [ ( "target_path"
                   , `String "repos/masc/test/test_keeper_tool_call_file_change.ml" )
                 ; ("endpoint", value)
                 ])
             :: List.remove_assoc "action_radius" fields))
    | _ -> fail "the fixture row is not an object"
  in
  (match with_radius_endpoint `Null with
   | Change.File_change { Change.location = Change.In_repo _; _ } -> ()
   | Change.File_change _ | Change.Not_a_file_change | Change.Unreadable _ ->
     fail "a null endpoint is a change in the keeper's own clone");
  List.iter
    (fun (label, value) ->
       match with_radius_endpoint value with
       | Change.Unreadable (Change.Malformed _) -> ()
       | Change.Unreadable Change.Input_exceeded_log_budget | Change.File_change _
       | Change.Not_a_file_change -> failf "%s was not reported as malformed" label)
    [ "a blank endpoint", `String "  "; "a non-string endpoint", `Int 3 ]
;;

(* A scratch file in the playground root is still a file the keeper wrote.
   Dropping it would undercount the turn; coercing it into a repository would
   name a file that no checkout has. *)
let test_outside_a_repo_is_kept_as_bundle () =
  let change =
    change_of
      (row ~descriptor_id:"agent.write_file" ~target_path:"verify-468.sh"
         (`Assoc [ ("content", `String "#!/bin/sh\n") ]))
  in
  match change.Change.location with
  | Change.In_bundle { bundle_path } -> check string "bundle path" "verify-468.sh" bundle_path
  | Change.In_repo { repo_id; _ } -> failf "expected In_bundle, got repo %s" repo_id
  | Change.At_absolute_path { path } -> failf "expected In_bundle, got absolute %s" path
  | Change.On_endpoint { endpoint; _ } -> failf "expected In_bundle, got endpoint %s" endpoint
;;

(* The resolver sometimes records an absolute path — 40 of 568 changes over
   2026-08-22..24, in two shapes. Neither is repository-addressable, and
   calling either a bundle path would name a file under a bundle root it does
   not sit in. *)
let absolute_location description target_path =
  let change = change_of (row ~target_path (edit_input ~before:"a" ~after:"b" ())) in
  match change.Change.location with
  | Change.At_absolute_path { path } -> check string description target_path path
  | Change.In_repo { repo_id; relative_path } ->
      failf "expected an absolute path, got repo %s / %s" repo_id relative_path
  | Change.In_bundle { bundle_path } ->
      failf "an absolute path is not relative to a bundle: %s" bundle_path
  | Change.On_endpoint { endpoint; _ } -> failf "expected an absolute path, got endpoint %s" endpoint
;;

(* A worktree checked out at the bundle's own level rather than under
   [repos/] — the shape #28968 describes. *)
let test_absolute_worktree_checkout () =
  absolute_location "worktree checkout"
    "/Users/worker/ws/.masc/playground/polisher/masc-task238/lib/keeper/keeper_gate.ml"
;;

(* A write into the operator's own tree, outside any playground. *)
let test_absolute_outside_any_playground () =
  absolute_location "operator tree"
    "/Users/worker/ws/workspace/yousleepwhen/masc/lib/dashboard/dashboard_events.ml"
;;

let test_metadata_round_trip () =
  let change = change_of (row (edit_input ~before:"a" ~after:"b" ())) in
  check string "keeper" "fixture-keeper" change.Change.keeper;
  check (option int) "turn" (Some 2459) change.Change.turn;
  check (option string) "task" (Some "task-475") change.Change.task_id;
  check bool "succeeded" true change.Change.succeeded
;;

let test_producer_line_evidence_reaches_projection () =
  let evidence =
    Keeper_file_change_evidence.edited
      [ Keeper_file_change_evidence.edit_occurrence
          ~old_start_line:9
          ~new_start_line:9
          ~old_string:"old\nline"
          ~new_string:"new\nline\nextra"
      ]
  in
  let change =
    change_of
      (row
         ~line_evidence:(Keeper_file_change_evidence.to_yojson evidence)
         (edit_input ~before:"old\nline" ~after:"new\nline\nextra" ()))
  in
  match change.Change.line_evidence with
  | Some actual ->
    check string "typed evidence survives"
      (Keeper_file_change_evidence.to_yojson evidence |> Yojson.Safe.to_string)
      (Keeper_file_change_evidence.to_yojson actual |> Yojson.Safe.to_string);
    check bool "wire projection carries evidence" true
      (Yojson.Safe.Util.member "line_evidence" (Change.to_json change)
       = Keeper_file_change_evidence.to_yojson evidence)
  | None -> fail "producer evidence was dropped"
;;

let test_malformed_line_evidence_is_unreadable () =
  match
    classify
      (row
         ~line_evidence:
           (`Assoc
             [ "kind", `String "edit"
             ; "occurrence_count", `Int 1
             ; "occurrences", `List []
             ])
         (edit_input ~before:"old" ~after:"new" ()))
  with
  | Change.Unreadable (Change.Malformed detail) ->
    check bool "evidence failure is named" true
      (String_util.contains_substring detail "file_change_evidence")
  | Change.Unreadable Change.Input_exceeded_log_budget ->
    fail "malformed evidence is not an input budget problem"
  | Change.File_change _ -> fail "malformed evidence was accepted"
  | Change.Not_a_file_change -> fail "an edit became a read"
;;

let test_line_evidence_kind_must_match_the_tool () =
  match
    classify
      (row
         ~line_evidence:
           (`Assoc
             [ "kind", `String "write"
             ; ( "new_range"
               , `Assoc [ "start_line", `Int 1; "end_line", `Int 1 ] )
             ])
         (edit_input ~before:"old" ~after:"new" ()))
  with
  | Change.Unreadable (Change.Malformed detail) ->
    check bool "kind drift is named" true
      (String_util.contains_substring detail "edit input carries write")
  | Change.Unreadable Change.Input_exceeded_log_budget ->
    fail "kind drift is not an input budget problem"
  | Change.File_change _ -> fail "mismatched producer evidence was accepted"
  | Change.Not_a_file_change -> fail "an edit became a read"
;;

(* A write that failed is a change the keeper attempted. Filtering it out here
   would make a turn that fought a file look like a turn that never touched
   it. *)
let test_failed_write_is_still_projected () =
  let change =
    change_of
      (row ~descriptor_id:"agent.write_file"
         ~outcome_fields:[ ("disposition", `String "failed") ]
         (`Assoc [ ("content", `String "x") ]))
  in
  check bool "succeeded" false change.Change.succeeded
;;

(* The outcome is read through [Tool_result.recorded_call_outcome], the rule
   every tool-call log reader shares. Each row below is one of its cases. *)
let test_outcome_follows_the_shared_rule () =
  let write outcome_fields =
    row ~descriptor_id:"agent.write_file" ~outcome_fields
      (`Assoc [ ("content", `String "x") ])
  in
  check bool "a completed write succeeded" true
    (change_of (write [ ("disposition", `String "completed") ])).Change.succeeded;
  check bool "a deferred write has not changed the file yet" false
    (change_of (write [ ("disposition", `String "deferred") ])).Change.succeeded;
  check bool "a committed write whose reply failed still succeeded" true
    (change_of
       (write [ ("disposition", `String "completed"); ("wire_outcome", `String "error") ]))
      .Change.succeeded;
  check bool "a row with only a wire outcome reads it" true
    (change_of (write [ ("wire_outcome", `String "ok") ])).Change.succeeded;
  expect_malformed "a row that does not say how the call ended" (write []);
  expect_malformed "an unknown wire outcome is not an outcome"
    (write [ ("wire_outcome", `String "unknown") ]);
  expect_malformed "a disposition of the wrong type"
    (write [ ("disposition", `Bool true) ]);
  expect_malformed "a removed success flag alone"
    (write [ ("success", `Bool true) ])
;;

let test_read_is_not_a_change () =
  match classify (row ~descriptor_id:"agent.read_file" (`Assoc [ ("file_path", `String "x.ml") ])) with
  | Change.Not_a_file_change -> ()
  | Change.File_change _ -> fail "a read is not a file change"
  | Change.Unreadable _ -> fail "a read should classify, not come back Unreadable"
;;

let test_read_does_not_parse_truncated_input () =
  match classify (row ~descriptor_id:"agent.read_file" (`String "oversized input preview")) with
  | Change.Not_a_file_change -> ()
  | Change.File_change _ -> fail "a read is not a file change"
  | Change.Unreadable _ -> fail "a read must not parse writing-tool input"
;;

(* Memory writes carry a [content] field of their own. Keying on the field
   would have swept them in; keying on the descriptor does not. *)
let test_memory_write_is_not_a_file_change () =
  match
    classify (row ~descriptor_id:"keeper.memory.write" (`Assoc [ ("content", `String "note") ]))
  with
  | Change.Not_a_file_change -> ()
  | Change.File_change _ -> fail "a memory write does not touch a file in the tree"
  | Change.Unreadable _ -> fail "expected Not_a_file_change, got Unreadable"
;;

let test_memory_retract_is_not_a_file_change () =
  match
    classify
      (row
         ~descriptor_id:"keeper.memory.retract"
         (`Assoc
             [ "memory_id", `String ("sha256:" ^ String.make 64 '0')
             ; "reason", `String "incorrect"
             ]))
  with
  | Change.Not_a_file_change -> ()
  | Change.File_change _ -> fail "a memory retraction does not touch a file in the tree"
  | Change.Unreadable _ -> fail "expected Not_a_file_change, got Unreadable"
;;

(* A file-writing call whose arguments did not survive is reported, not
   silently dropped. A caller that saw [Not_a_file_change] here would count a
   producer defect as a read. *)
let test_edit_missing_arguments_is_unreadable () =
  match classify (row (`Assoc [ ("file_path", `String "x.ml") ])) with
  | Change.Unreadable (Change.Malformed _) -> ()
  | Change.Unreadable Change.Input_exceeded_log_budget ->
      fail "a present-but-incomplete object is not a budget problem"
  | Change.File_change _ -> fail "an edit with no strings is not a readable change"
  | Change.Not_a_file_change -> fail "an edit is a file-writing call even when unreadable"
;;

let test_unknown_descriptor_is_unreadable () =
  match classify (row ~descriptor_id:"agent.invented_by_a_future_build" (edit_input ~before:"a" ~after:"b" ())) with
  | Change.Unreadable (Change.Malformed _) -> ()
  | Change.Unreadable Change.Input_exceeded_log_budget ->
      fail "an unknown descriptor is not a budget problem"
  | Change.File_change _ -> fail "an unknown descriptor cannot be read as a change"
  | Change.Not_a_file_change -> fail "an unknown descriptor is not known to be a read"
;;

let test_missing_action_radius_is_unreadable () =
  let bare =
    `Assoc
      [ ("ts", `Float 1.)
      ; ("keeper", `String "fixture-keeper")
      ; ("input", edit_input ~before:"a" ~after:"b" ())
      ; ("disposition", `String "completed")
      ; ("route_evidence", `Assoc [ ("descriptor_id", `String "agent.edit_file") ])
      ]
  in
  match classify bare with
  | Change.Unreadable (Change.Malformed _) -> ()
  | Change.Unreadable Change.Input_exceeded_log_budget ->
      fail "a missing action_radius is not a budget problem"
  | Change.File_change _ -> fail "a change with no resolved target has no address"
  | Change.Not_a_file_change -> fail "it is still a file-writing call"
;;

(* Measured on the live log: 10 of 182 file-writing calls on 2026-08-24 had
   their whole [input] flattened to a preview string, because
   [Keeper_tool_call_log.input_to_json] does that once the serialized
   arguments pass 4,000 bytes. The change is real and its text is gone. An
   operator seeing "3 changes too large to show" can read that; the same three
   counted as parse failures would send someone hunting a bug. *)
let test_input_flattened_by_the_log_budget () =
  match classify (row (`String "{\"file_path\":\"x.ml\",\"old_string\":\"aaa...(truncated)")) with
  | Change.Unreadable Change.Input_exceeded_log_budget -> ()
  | Change.Unreadable (Change.Malformed detail) ->
      failf "a flattened input is the log's budget, not a defect: %s" detail
  | Change.File_change _ -> fail "the text is not on disk to be read back"
  | Change.Not_a_file_change -> fail "it is still a file-writing call"
;;

(* Composition-surface tools carry no descriptor at all — [log_call] says so.
   Three such rows a day would otherwise inflate the unreadable count and make
   a healthy log look broken. *)
let test_row_without_route_evidence_is_not_a_change () =
  let bare =
    `Assoc
      [ ("ts", `Float 1.)
      ; ("keeper", `String "fixture-keeper")
      ; ("tool", `String "keeper_compose_work-intake")
      ; ("input", `Assoc [ ("content", `String "x") ])
      ]
  in
  match classify bare with
  | Change.Not_a_file_change -> ()
  | Change.File_change _ -> fail "a composition surface does not write to the tree"
  | Change.Unreadable _ -> fail "a tool with no descriptor is not a defect"
;;

(* The counts are the caller's, not a log line: a route that answers with
   changes should be able to say how many rows it could not read. *)
let test_classify_all_counts_each_outcome () =
  let rows =
    [ row (edit_input ~before:"a" ~after:"b" ())
    ; row ~descriptor_id:"agent.read_file" (`Assoc [ ("file_path", `String "x.ml") ])
    ; row (`Assoc [ ("file_path", `String "x.ml") ])
    ]
  in
  let tally = Change.classify_all rows in
  check int "changes" 1 (List.length tally.Change.changes);
  check int "not file changes" 1 tally.Change.not_file_changes;
  check int "malformed" 1 tally.Change.malformed;
  check int "over budget" 0 tally.Change.over_budget
;;

(* The reason [fold_row] is named: a caller reading rows in batches must end
   with the same tally as one that read them all at once, or an incremental
   reader answers something a whole read never would. *)
let test_folding_in_batches_equals_reading_at_once () =
  let rows =
    [ row (edit_input ~before:"first" ~after:"1" ())
    ; row ~descriptor_id:"agent.read_file" (`Assoc [ ("file_path", `String "x.ml") ])
    ; row (edit_input ~before:"second" ~after:"2" ())
    ; row (`Assoc [ ("file_path", `String "x.ml") ])
    ]
  in
  let at_once = Change.classify_all rows in
  let in_batches =
    let first_half = [ List.nth rows 0; List.nth rows 1 ] in
    let second_half = [ List.nth rows 2; List.nth rows 3 ] in
    let tally = List.fold_left Change.fold_row Change.empty_tally first_half in
    Change.seal_tally (List.fold_left Change.fold_row tally second_half)
  in
  let befores tally =
    List.map
      (fun (c : Change.t) ->
        match c.Change.kind with
        | Change.Edited { before; _ } -> before
        | Change.Written _ | Change.Inserted _ | Change.Materialized _ | Change.Received_from_host -> "")
      tally.Change.changes
  in
  check (list string) "same changes in the same order"
    (befores at_once) (befores in_batches);
  check int "same not-file-changes"
    at_once.Change.not_file_changes in_batches.Change.not_file_changes;
  check int "same malformed" at_once.Change.malformed in_batches.Change.malformed;
  check int "same over-budget" at_once.Change.over_budget in_batches.Change.over_budget;
  check int "an empty tally is empty" 0
    (List.length Change.empty_tally.Change.changes);
  (* The endpoint reports "n changes out of m calls". An incremental caller
     keeps the tally and drops the rows, so m has to come from the tally: the
     three outcomes partition what was read. *)
  check int "rows_counted is the number of rows folded"
    (List.length rows) (Change.rows_counted at_once);
  check int "and it survives being folded in batches"
    (List.length rows) (Change.rows_counted in_batches);
  check int "no rows, no count" 0 (Change.rows_counted Change.empty_tally)
;;

let test_classify_all_preserves_order () =
  let rows =
    [ row (edit_input ~before:"first" ~after:"1" ())
    ; row (edit_input ~before:"second" ~after:"2" ())
    ]
  in
  let changes = (Change.classify_all rows).Change.changes in
  let befores =
    List.map
      (fun (c : Change.t) ->
        match c.Change.kind with
        | Change.Edited { before; _ } -> before
        | Change.Written _ | Change.Inserted _ | Change.Materialized _ | Change.Received_from_host -> "")
      changes
  in
  check (list string) "order" [ "first"; "second" ] befores
;;

let test_repo_file_filter_is_exact_and_preserves_order () =
  let rows =
    [ row ~keeper:"alpha" ~target_path:"repos/masc/bin/a.ml"
        (edit_input ~before:"first" ~after:"1" ())
    ; row ~keeper:"beta" ~target_path:"repos/other/bin/a.ml"
        (edit_input ~before:"other repo" ~after:"2" ())
    ; row ~keeper:"gamma" ~target_path:"repos/masc/bin/b.ml"
        (edit_input ~before:"other file" ~after:"3" ())
    ; row ~keeper:"delta" ~target_path:"repos/masc/bin/a.ml"
        (edit_input ~before:"second" ~after:"4" ())
    ; row ~keeper:"epsilon" ~target_path:"scratch/bin/a.ml"
        (edit_input ~before:"bundle" ~after:"5" ())
    ]
  in
  let changes = (Change.classify_all rows).Change.changes in
  let filtered =
    Change.for_repo_file ~repo_id:"masc" ~codebase:None ~relative_path:"bin/a.ml" changes
  in
  check (list string) "keepers in source order" [ "alpha"; "delta" ]
    (List.map (fun change -> change.Change.keeper) filtered)
;;

let test_unreadable_filter_uses_independent_resolved_target () =
  let rows =
    [ row ~target_path:"repos/masc/bin/a.ml" (`String "oversized input preview")
    ; row ~target_path:"repos/masc/bin/b.ml" (`String "other oversized preview")
    ]
  in
  let tally = Change.classify_all rows in
  check int "both rows exceed the inline budget" 2 tally.Change.over_budget;
  let filtered =
    Change.unreadable_for_repo_file ~repo_id:"masc" ~codebase:None
      ~relative_path:"bin/a.ml" tally.Change.unreadable_rows
  in
  check int "only the exact resolved target" 1 (List.length filtered);
  match (List.hd filtered).Change.ur_reason with
  | Change.Input_exceeded_log_budget -> ()
  | Change.Malformed detail -> failf "expected log budget, got %s" detail
;;

(* The attribution the producer recorded when the call committed (#57318):
   a Keeper that cloned its repository into a folder of its own writes under
   that folder, so the path alone names no repository. *)
let masc_codebase = "github.com_jeong-sik_masc"

let attributed ~codebase ~path (row : Yojson.Safe.t) =
  match row with
  | `Assoc fields ->
    `Assoc
      (fields
       @ [ ( "tool_observation"
           , `Assoc
               [ ( "attribution"
                 , `Assoc
                     [ ("kind", `String "addressed"); ("codebase", `String codebase)
                     ; ("path", `String path); ("checkout", `Null) ] )
               ; ("turn_ref", `String "trace-1#2")
               ; ("declared_progress", `Null) ] ) ])
  | _ -> fail "a row is an object"

let test_a_recorded_attribution_places_the_change () =
  let rows =
    [ attributed ~codebase:masc_codebase ~path:"lib/a.ml"
        (row ~keeper:"own-clone" ~target_path:"masc/lib/a.ml" (edit_input ~before:"a" ~after:"b" ()))
    ; attributed ~codebase:"github.com_jeong-sik_wkbl" ~path:"lib/a.ml"
        (row ~keeper:"path-says-masc" ~target_path:"repos/masc/lib/a.ml"
           (edit_input ~before:"c" ~after:"d" ()))
    ; row ~keeper:"legacy" ~target_path:"repos/masc/lib/a.ml" (edit_input ~before:"e" ~after:"f" ())
    ; row ~keeper:"scratch" ~target_path:"masc/lib/a.ml" (edit_input ~before:"g" ~after:"h" ())
    ]
  in
  let changes = (Change.classify_all rows).Change.changes in
  check (list (option string)) "the recorded addresses"
    [ Some masc_codebase; Some "github.com_jeong-sik_wkbl"; None; None ]
    (List.map
       (fun change -> Option.map Agent_observation.Code_address.codebase change.Change.address)
       changes);
  let placed = Change.in_repository ~repo_id:"masc" ~codebase:(Some masc_codebase) changes in
  check (list string) "the attributed write and the legacy path, not the path the address contradicts"
    [ "own-clone"; "legacy" ] (List.map (fun change -> change.Change.keeper) placed);
  (match (List.hd placed).Change.location with
   | Change.In_repo { repo_id; relative_path } ->
     check string "the repository" "masc" repo_id;
     check string "the path the attribution measured" "lib/a.ml" relative_path
   | Change.In_bundle _ | Change.At_absolute_path _ | Change.On_endpoint _ ->
     fail "a placed change is located in the repository");
  check (list string) "a catalog URL with no canonical form places legacy paths only"
    [ "legacy" ]
    (List.map (fun change -> change.Change.keeper)
       (Change.in_repository ~repo_id:"masc" ~codebase:None changes));
  check (list string) "the file filter follows the same rule" [ "own-clone"; "legacy" ]
    (List.map (fun change -> change.Change.keeper)
       (Change.for_repo_file ~repo_id:"masc" ~codebase:(Some masc_codebase)
          ~relative_path:"lib/a.ml" changes))
;;

let test_an_incomplete_row_is_placed_by_its_attribution () =
  let tally =
    Change.classify_all
      [ attributed ~codebase:masc_codebase ~path:"lib/big.ml"
          (row ~target_path:"masc/lib/big.ml" (`String "oversized input preview"))
      ; row ~target_path:"masc/lib/big.ml" (`String "another oversized preview")
      ]
  in
  check int "both rows exceed the inline budget" 2 tally.Change.over_budget;
  check int "only the attributed one belongs to the repository" 1
    (List.length
       (Change.unreadable_in_repository ~repo_id:"masc" ~codebase:(Some masc_codebase)
          tally.Change.unreadable_rows))
;;

let test_a_malformed_observation_is_unreadable () =
  match
    classify
      (match row (edit_input ~before:"a" ~after:"b" ()) with
       | `Assoc fields -> `Assoc (fields @ [ ("tool_observation", `String "not an object") ])
       | _ -> fail "a row is an object")
  with
  | Change.Unreadable (Change.Malformed _) -> ()
  | Change.Unreadable Change.Input_exceeded_log_budget -> fail "expected Malformed"
  | Change.File_change _ | Change.Not_a_file_change ->
    fail "a row whose attribution cannot be read is not projected as attributed nowhere"
;;

(* A memo call is projected as the comment line the file received, spelled
   with the keeper as author in the file's own syntax: the same function the
   tool used, so the projection shows what is in the file. *)
let test_a_memo_projects_as_the_comment_line_the_file_received () =
  let change =
    change_of
      (row ~keeper:"alpha" ~descriptor_id:"keeper.ide.annotate"
         (`Assoc
            [ ("file_path", `String "src.ml")
            ; ("line", `Int 3)
            ; ("kind", `String "question")
            ; ("text", `String "why three")
            ]))
  in
  match change.Change.kind with
  | Change.Inserted { line; text } ->
      check int "the line it went above" 3 line;
      check string "the comment as written" "(* masc(alpha) question: why three *)" text
  | Change.Edited _ | Change.Written _ | Change.Materialized _ | Change.Received_from_host -> fail "expected Inserted"
;;

(* A transfer changes the Keeper tree only when it writes to the sandbox. *)
let materialize_input ?(sha256 = String.make 64 'a') () =
  `Assoc
    [ ("action", `String "materialize")
    ; ("path", `String "out/poster.png")
    ; ("artifact", `String sha256)
    ]
;;

let test_materialize_is_a_file_change () =
  let change =
    change_of
      (row ~descriptor_id:"keeper.artifact.transfer" ~target_path:"out/poster.png"
         (materialize_input ()))
  in
  match change.Change.kind with
  | Change.Received_from_host -> fail "expected Materialized"
  | Change.Materialized { sha256 } ->
    check string "blob sha256" (String.make 64 'a') (Agent_core_sha256.to_hex sha256)
  | Change.Edited _ | Change.Written _ | Change.Inserted _ -> fail "expected Materialized"
;;

let test_storage_transfers () =
  let invoke fields =
    row ~descriptor_id:"keeper.artifact.transfer" ~target_path:"out/poster.png" (`Assoc fields)
  in
  let storage = "storage", `String "studio" and path = "path", `String "out/poster.png" in
  let change = change_of (invoke ["action", `String "from_storage"; storage; path]) in
  check bool "shared input is a host receipt" true (change.kind = Change.Received_from_host);
  List.iter (fun fields ->
    check bool "no local write" true (classify (invoke fields) = Change.Not_a_file_change))
    [ ["action", `String "storage_list"]
    ; ["action", `String "storage_files"; storage]
    ; ["action", `String "to_storage"; storage; path]
    ]
;;

let test_export_is_not_a_file_change () =
  match
    classify
      (row ~descriptor_id:"keeper.artifact.transfer"
         (`Assoc
            [ ("action", `String "export"); ("path", `String "src.ml") ]))
  with
  | Change.Not_a_file_change -> ()
  | Change.File_change _ -> fail "export reads a file into the blob store; it writes none"
  | Change.Unreadable _ -> fail "export is a readable call that is not a change"
;;

let test_export_uses_the_handlers_request_contract () =
  expect_malformed
    "an export rejected by the handler is not a readable export"
    (row ~descriptor_id:"keeper.artifact.transfer"
       (`Assoc
          [ ("action", `String "export")
          ; ("path", `String "src.ml")
          ; ("artifact", `String (String.make 64 'a'))
          ]))
;;

let test_materialize_unknown_action_is_unreadable () =
  match
    classify
      (row ~descriptor_id:"keeper.artifact.transfer"
         (`Assoc [ ("action", `String "teleport"); ("path", `String "x") ]))
  with
  | Change.Unreadable (Change.Malformed _) -> ()
  | Change.Unreadable Change.Input_exceeded_log_budget ->
      fail "an unknown action is not a budget problem"
  | Change.File_change _ -> fail "an unknown action cannot be read as a change"
  | Change.Not_a_file_change -> fail "an unknown action is not known to be a read"
;;

let test_turn_ref_projection () =
  let input = edit_input ~before:"a" ~after:"b" () in
  let from_obs =
    change_of
      (attributed ~codebase:masc_codebase ~path:"lib/a.ml" (row input))
  in
  check (option string) "turn_ref from tool_observation" (Some "trace-1#2")
    from_obs.Change.turn_ref;
  check string "turn_ref JSON from tool_observation"
    "trace-1#2"
    (Yojson.Safe.Util.(Change.to_json from_obs |> member "turn_ref" |> to_string));
  let from_ids =
    change_of (row ~trace_id:"trace_abc-9" ~keeper_turn_id:42 input)
  in
  check (option string) "turn_ref from trace_id + keeper_turn_id"
    (Some "trace_abc-9#42") from_ids.Change.turn_ref;
  check string "turn_ref JSON from top-level ids"
    "trace_abc-9#42"
    (Yojson.Safe.Util.(Change.to_json from_ids |> member "turn_ref" |> to_string));
  let absent = change_of (row input) in
  check (option string) "turn_ref absent when neither source present" None
    absent.Change.turn_ref;
  check bool "turn_ref JSON null when absent" true
    (Yojson.Safe.Util.member "turn_ref" (Change.to_json absent) = `Null);
  let invalid_trace =
    change_of (row ~trace_id:"bad/trace" ~keeper_turn_id:7 input)
  in
  check (option string) "invalid trace_id yields no turn_ref" None
    invalid_trace.Change.turn_ref
;;

let test_index_facts_of_row_matches_classify () =
  let input = edit_input ~before:"a" ~after:"b" () in
  let expect_repo_location label expected actual =
    match expected, actual with
    | None, None -> ()
    | Some (exp_repo, exp_path), Some { Change.repo_id; relative_path } ->
      check string (label ^ " repo_id") exp_repo repo_id;
      check string (label ^ " relative_path") exp_path relative_path
    | Some _, None -> failf "%s: expected repo_location, got None" label
    | None, Some _ -> failf "%s: expected None repo_location, got Some" label
  in
  let expect_unreadable_reason label expected actual =
    match expected, actual with
    | Change.Indexed_over_budget, Change.Indexed_over_budget
    | Change.Indexed_malformed, Change.Indexed_malformed -> ()
    | Change.Indexed_over_budget, Change.Indexed_malformed ->
      failf "%s: expected Indexed_over_budget, got Indexed_malformed" label
    | Change.Indexed_malformed, Change.Indexed_over_budget ->
      failf "%s: expected Indexed_malformed, got Indexed_over_budget" label
  in
  (match Change.index_facts_of_row (row ~descriptor_id:"agent.read_file" input) with
   | Change.Indexed_not_file_change -> ()
   | Change.Indexed_file_change _ | Change.Indexed_unreadable _ ->
     fail "read_file must produce Indexed_not_file_change");
  (match Change.index_facts_of_row (row ~target_path:"repos/masc/lib/a.ml" input) with
   | Change.Indexed_file_change { repo_location } ->
     expect_repo_location "repo edit" (Some ("masc", "lib/a.ml")) repo_location
   | Change.Indexed_not_file_change | Change.Indexed_unreadable _ ->
     fail "repo edit must produce Indexed_file_change");
  List.iter
    (fun (label, target_path, endpoint) ->
      match Change.index_facts_of_row (row ~target_path ?endpoint input) with
      | Change.Indexed_file_change { repo_location } ->
        expect_repo_location label None repo_location
      | Change.Indexed_not_file_change | Change.Indexed_unreadable _ ->
        failf "%s must produce Indexed_file_change" label)
    [ "bundle", "scratch/note.ml", None
    ; "absolute", "/tmp/outside.ml", None
    ; "endpoint", "repos/masc/lib/a.ml", Some "build-box"
    ];
  (match
     Change.index_facts_of_row
       (row ~target_path:"scratch/big.ml" (`String "truncated preview"))
   with
   | Change.Indexed_unreadable { reason; has_location; repo_location } ->
     expect_unreadable_reason "bundle over-budget" Change.Indexed_over_budget reason;
     check bool "bundle over-budget has_location" true has_location;
     expect_repo_location "bundle over-budget" None repo_location
   | Change.Indexed_not_file_change | Change.Indexed_file_change _ ->
     fail "bundle over-budget must produce Indexed_unreadable");
  let no_radius_over_budget =
    `Assoc
      [ "ts", `Float 1.0
      ; "keeper", `String "alpha"
      ; "input", `String "truncated preview"
      ; "disposition", `String "completed"
      ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
      ]
  in
  (match Change.index_facts_of_row no_radius_over_budget with
   | Change.Indexed_unreadable { reason; has_location; repo_location } ->
     expect_unreadable_reason "no-radius over-budget" Change.Indexed_over_budget reason;
     check bool "no-radius over-budget has_location" false has_location;
     expect_repo_location "no-radius over-budget" None repo_location
   | Change.Indexed_not_file_change | Change.Indexed_file_change _ ->
     fail "missing-radius over-budget must produce Indexed_unreadable");
  match
    Change.index_facts_of_row
      (row ~descriptor_id:"agent.future_tool" ~target_path:"repos/masc/lib/a.ml" input)
  with
  | Change.Indexed_unreadable { reason; has_location; repo_location } ->
    expect_unreadable_reason "unknown descriptor" Change.Indexed_malformed reason;
    check bool "unknown descriptor has_location" true has_location;
    expect_repo_location "unknown descriptor" (Some ("masc", "lib/a.ml")) repo_location;
    check int "classifier_version is a 64-char SHA-256 hex digest" 64
      (String.length Change.classifier_version);
    check bool "classifier_version parses as valid SHA-256 hex" true
      (Result.is_ok (Agent_core_sha256.of_hex Change.classifier_version))
  | Change.Indexed_not_file_change | Change.Indexed_file_change _ ->
    fail "unknown descriptor with repo target must produce Indexed_unreadable"
;;

let () =
  run "keeper_tool_call_file_change"
    [ ( "kind"
      , [ test_case "edit carries both sides" `Quick test_edit_carries_both_sides
        ; test_case "edit reads replace_all" `Quick test_edit_reads_replace_all
        ; test_case "write carries content" `Quick test_write_carries_content
        ; test_case "edit evidence survives redacted text" `Quick
            test_edit_carries_producer_line_evidence_through_redaction
        ; test_case "legacy rows do not invent evidence" `Quick
            test_legacy_row_has_no_invented_line_evidence
        ; test_case "oversized edit evidence keeps its count" `Quick
            test_oversized_edit_keeps_count_and_explicitly_omits_ranges
        ] )
    ; ( "address"
      , [ test_case "repo-relative" `Quick test_repo_relative_address
        ; test_case "a change on a named endpoint is not a change of the keeper's clone" `Quick
            test_a_change_on_a_named_endpoint_is_not_a_change_of_the_keepers_clone
        ; test_case "outside a repo stays a bundle path" `Quick test_outside_a_repo_is_kept_as_bundle
        ; test_case "absolute worktree checkout" `Quick test_absolute_worktree_checkout
        ; test_case "absolute outside any playground" `Quick test_absolute_outside_any_playground
        ] )
    ; ( "metadata"
      , [ test_case "round trip" `Quick test_metadata_round_trip
        ; test_case "producer line evidence reaches projection" `Quick
            test_producer_line_evidence_reaches_projection
        ; test_case "malformed line evidence is unreadable" `Quick
            test_malformed_line_evidence_is_unreadable
        ; test_case "line evidence kind matches the tool" `Quick
            test_line_evidence_kind_must_match_the_tool
        ; test_case "failed write is projected" `Quick test_failed_write_is_still_projected
        ; test_case "outcome follows the shared rule" `Quick
            test_outcome_follows_the_shared_rule
        ; test_case "turn_ref projects from observation or top-level ids" `Quick
            test_turn_ref_projection
        ; test_case "index_facts_of_row matches classify and location" `Quick
            test_index_facts_of_row_matches_classify
        ] )
    ; ( "not a change"
      , [ test_case "read" `Quick test_read_is_not_a_change
        ; test_case "read does not parse truncated input" `Quick
            test_read_does_not_parse_truncated_input
        ; test_case "memory retract" `Quick test_memory_retract_is_not_a_file_change
        ; test_case "memory write" `Quick test_memory_write_is_not_a_file_change
        ; test_case "no route evidence" `Quick test_row_without_route_evidence_is_not_a_change
        ] )

    ; ( "unreadable"
      , [ test_case "input flattened by the log budget" `Quick test_input_flattened_by_the_log_budget
        ; test_case "edit with no strings" `Quick test_edit_missing_arguments_is_unreadable
        ; test_case "unknown descriptor" `Quick test_unknown_descriptor_is_unreadable
        ; test_case "no resolved target" `Quick test_missing_action_radius_is_unreadable
        ; test_case "invalid line evidence" `Quick
            test_invalid_file_change_evidence_is_rejected
        ] )
    ; ( "classify_all"
      , [ test_case "counts each outcome" `Quick test_classify_all_counts_each_outcome
        ; test_case "preserves order" `Quick test_classify_all_preserves_order
        ; test_case "folding in batches equals reading at once" `Quick
            test_folding_in_batches_equals_reading_at_once
        ; test_case "repo file filter is exact" `Quick
            test_repo_file_filter_is_exact_and_preserves_order
        ; test_case "unreadable filter uses resolved target" `Quick
            test_unreadable_filter_uses_independent_resolved_target
        ; test_case "a recorded attribution places the change" `Quick
            test_a_recorded_attribution_places_the_change
        ; test_case "an incomplete row is placed by its attribution" `Quick
            test_an_incomplete_row_is_placed_by_its_attribution
        ; test_case "a malformed observation is unreadable" `Quick
            test_a_malformed_observation_is_unreadable
        ] )
    ; ( "memo"
      , [ test_case "a memo projects as the comment line the file received" `Quick
            test_a_memo_projects_as_the_comment_line_the_file_received
        ] )
    ; ( "peer artifact"
      , [ test_case "materialize is a file change" `Quick
            test_materialize_is_a_file_change
        ; test_case "export is not a file change" `Quick
            test_export_is_not_a_file_change
        ; test_case "shared folder receipts" `Quick test_storage_transfers
        ; test_case "export uses the handler request contract" `Quick
            test_export_uses_the_handlers_request_contract
        ; test_case "unknown action is unreadable" `Quick
            test_materialize_unknown_action_is_unreadable
        ] )
    ]
;;
