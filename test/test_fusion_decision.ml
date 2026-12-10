open Alcotest
open Masc
let require label = function Ok value -> value | Error _ -> fail label
let rejected = function Error _ -> () | Ok _ -> fail "unauthorized decision accepted"
let () = Mirage_crypto_rng_unix.use_default ()
let rec remove path =
  if Sys.is_directory path then (Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path); Unix.rmdir path)
  else Unix.unlink path
let panel_answer = String.concat "\n" (List.init 40 (fun n ->
  Printf.sprintf "Independent evidence %d: C is primary; B must support silent choices." n))
(* The captured request context as the sink writes it. [?task] is the Task the
   request was captured for; without one the run is unscoped. The fixture used
   to carry a task-less context and still record a decision for a Task -- the
   exact binding the recorder now refuses. *)
let request_context ?task () =
  `Assoc
    [ "keeper", `String "fusion-keeper"; "turn_ref", `Null
    ; "task", (match task with
        | None -> `Null
        | Some id -> `Assoc ["id", `String id; "title", `String "Evaluate alternatives";
            "description", `String "Choose and explain"; "status", `String "claimed";
            "contract", `Null])
    ; "goals", `List []; "question", `String "Choose a mode"; "decision_context", `Null ]
let original_evidence ?task () =
  `Assoc
    [ "source_context", request_context ?task ()
    ; "panel", `List
        [ `Assoc ["model", `String "panel-api"; "status", `String "answered"; "answer", `String panel_answer]
        ; `Assoc ["model", `String "panel-native"; "status", `String "answered"; "answer", `String "Keep separate choices; do not declare a winner."] ]
    ; "judge", `Assoc ["status", `String "synthesized"; "decision", `String "Choose A"]
    ; "tool_trace", `Assoc ["status", `String "partial"]
    ]

let events_day_file config =
  Dated_jsonl.Store.(
    dated_path_now (at (Workspace.dated_store_root config) Root.Events))

let with_fixture f = Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base = Filename.temp_dir "fusion-decision-" "" in
  let old = Sys.getenv_opt "MASC_BASE_PATH" in
  Unix.putenv "MASC_BASE_PATH" base;
  Board.reset_global_for_test (); Board_dispatch.reset_for_test ();
  Fun.protect ~finally:(fun () ->
    Board.reset_global_for_test (); Board_dispatch.reset_for_test ();
    Unix.putenv "MASC_BASE_PATH" (Option.value old ~default:""); remove base)
    (fun () ->
      let config = Workspace.default_config base in
      ignore (Workspace.init config ~agent_name:(Some "fusion-keeper"));
      let goal, _, _ = Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config ~title:"Choose a design" ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"verified designs" () |> require "goal" in
      let contract : Masc_domain.task_contract = {completion_contract=["Decision must preserve measured behavior"];
        required_evidence=["artifact:expected-proof.json"]; inspect_gate_evidence=[]; verify_gate_evidence=["Run acceptance scenario"]} in
      let task = Task.Goal_assignment.add_task_with_result config ~goal_id:goal.id ~contract
        ~title:"Evaluate alternatives" ~priority:2 ~description:"Choose and explain" |> require "task" in
      Workspace.claim_task_r config ~agent_name:"fusion-keeper" ~task_id:task.task_id () |> require "claim" |> ignore;
      let origin : Board.post_origin = {turn_ref=None; source=Some "fusion"; fusion_run_id=Some "run-advice"; fusion_producer = Some (Result.get_ok (Board.Agent_id.of_string "fusion-keeper"))} in
      Board_dispatch.create_post_once_by_fusion_run_id ~fusion_run_id:"run-advice" ~author:"fusion-keeper"
        ~content:"Judge recommends A" ~meta_json:(original_evidence ~task:task.task_id ()) ~post_kind:Board.System_post ~visibility:Board.Unlisted ~ttl_hours:0 ~origin ()
        |> require "real Fusion post" |> ignore;
      f config task.task_id goal.id)

let args task_id decision reason = `Assoc ["run_id", `String "run-advice"; "task_id", `String task_id;
  "decision", `String decision; "choice", `String "Choose B"; "reason", `String reason]
let turn_ref = Ids.Turn_ref.make ~trace_id:"decision-trace" ~absolute_turn:7
let test_runtime_record_and_read () = with_fixture (fun config task_id goal_id ->
  Masc_test_deps.init_unified_tool_registry ();
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String "fusion-keeper";
    "trace_id", `String "decision-trace"]) |> require "meta" in
  let ctx : Keeper_tool_runtime.context = {config; meta;
    publication_recovery={provider=Keeper_publication_recovery_availability.non_runtime_provider; keeper_name=meta.name};
    ctx_work=Keeper_context_runtime.create ~eio:true ~system_prompt:"fixture";
    source_context=None; execution_scope=None;
    turn_sandbox_factory=None; sw=None; clock=None; proc_mgr=None; net=None; mcp_session_id=None;
    continuation_channel=None; gate_context=None; turn_ref=Some turn_ref;
    gate_grant=None; tool_use_id=None; trace_id=None; result_projection=None;
    capability_surface=Masc_test_deps.keeper_capability_surface ()} in
  let descriptor = match Keeper_tool_runtime.descriptor_for_internal "masc_fusion_decision" with
    | Some descriptor -> descriptor | None -> fail "missing descriptor" in
  check bool "tool is model visible" true
    (List.mem "masc_fusion_decision" (Keeper_tool_descriptor.keeper_model_names descriptor));
  let input = args task_id "modified" "B handles the measured constraint that the judge missed" in
  let invoke () = match Keeper_tool_runtime.handle ctx ~descriptor ~args:input with
    | Some result -> result | None -> fail "runtime did not dispatch" in
  let first = invoke () in
  check bool "actual dispatch recorded" true (first.disposition = Tool_result.Completed ());
  let second = invoke () in
  check string "same turn retry preserves original bytes" first.raw_output second.raw_output;
  let events = Fusion_decision.read ~config ~run_id:"run-advice" |> require "read after reopen" in
  check int "one durable event" 1 (List.length events);
  let event = List.hd events in
  check bool "decision event stores only original fields" true
    (match event with `Assoc fields -> not (List.mem_assoc "notes" fields) | _ -> false);
  check bool "Goal context derived from authoritative link" true
    (Yojson.Safe.Util.member "goal_ids" event = `List [`String goal_id]);
  check bool "exact outer turn is bound" true (Yojson.Safe.Util.member "turn_ref" event = Ids.Turn_ref.to_yojson turn_ref);
  let history = Task.Tool.task_history_events_json config ~task_id ~limit:50 in
  check bool "Task history exposes the original decision fields" true
    (match history with `List rows -> List.mem event rows | _ -> false);
  let readback = Keeper_tool_in_process_runtime.handle_masc_fusion_status ~config ~meta
    ~args:(`Assoc ["run_id", `String "run-advice"]) () |> Yojson.Safe.from_string in
  check bool "model can read adopted decision even after run registry expiry" true
    Yojson.Safe.Util.(member "keeper_decisions" readback |> member "records" |> to_list |> List.mem event);
  let open Yojson.Safe.Util in
  check bool "durable source is found without a registry entry" true
    (readback |> member "found" |> to_bool);
  check bool "absent registry metadata is not fabricated" true
    (readback |> member "run" = `Null);
  let evidence = readback |> member "evidence" in
  check string "original source is available" "available"
    (evidence |> member "state" |> to_string);
  let post = evidence |> member "post" in
  check bool "full source context and both panel answers are preserved" true
    (post |> member "meta" = original_evidence ~task:task_id ());
  check string "source origin carries the canonical run identity" "run-advice"
    (post |> member "origin" |> member "fusion_run_id" |> to_string);
  check bool "decision joins the original source post" true
    ((post |> member "id") = (event |> member "fusion_post_id"));
  check bool "retrieved evidence hash is the decision's source hash" true
    ((evidence |> member "evidence_sha256") = (event |> member "fusion_evidence_sha256"));
  check string "judge advice is not rewritten as Keeper choice" "Choose A"
    (post |> member "meta" |> member "judge" |> member "decision" |> to_string);
  let changed = Fusion_decision.parse (args task_id "rejected" "different choice in same turn") |> require "parse" in
  rejected (Fusion_decision.record ~config ~keeper:meta.name ~turn_ref changed);
  (match Fusion_decision.record ~config ~keeper:"foreign" ~turn_ref changed with
   | Error (Fusion_decision.Rejected _ as error) ->
       check bool "foreign ownership is workflow rejection" true
         (Fusion_decision.failure_class error = Tool_result.Workflow_rejection)
   | Error (Fusion_decision.Storage_failure _) | Ok _ -> fail "foreign actor misclassified");
  rejected (Fusion_decision.parse (`Assoc ["actor", `String "fusion-keeper"]));
  let missing_turn = Keeper_tool_runtime.handle {ctx with turn_ref=None} ~descriptor ~args:input in
  check bool "caller cannot fabricate missing turn" true (match missing_turn with
    | Some result -> result.disposition <> Tool_result.Completed () | None -> false))

let test_generated_decision_note_is_read_without_rewriting_history () =
  with_fixture (fun config task_id _ ->
    let proposal = Fusion_decision.parse
      (args task_id "adopted" "Measured evidence supports it") |> require "parse" in
    let recorded = Fusion_decision.record ~config ~keeper:"fusion-keeper"
      ~turn_ref proposal |> require "record" in
    let note = "Fusion adopted: Choose B — Measured evidence supports it" in
    let fields = match recorded.event with
      | `Assoc fields -> fields
      | _ -> fail "recorded decision is not an object" in
    let historical = `Assoc (("notes", `String note) :: fields) in
    let dated = events_day_file config in
    Fs_compat.append_lines dated.path (Yojson.Safe.to_string historical ^ "\n");
    let decisions = Fusion_decision.read ~config ~run_id:"run-advice"
      |> require "read historical decision" in
    check int "both immutable decision rows remain readable" 2 (List.length decisions);
    check bool "read preserves chronological journal append order and original shapes" true
      (decisions = [recorded.event; historical]))

let test_historical_turn_spelling_preserves_conflict_and_retry () =
  with_fixture (fun config task_id _ ->
    let proposal = Fusion_decision.parse
      (args task_id "adopted" "Measured evidence supports it") |> require "parse" in
    let recorded = Fusion_decision.record ~config ~keeper:"fusion-keeper"
      ~turn_ref proposal |> require "record" in
    let fields = match recorded.event with
      | `Assoc fields -> fields
      | _ -> fail "recorded decision is not an object" in
    let dated = events_day_file config in
    let original_lines = Fs_compat.load_file dated.path |> String.split_on_char '\n' in
    let original_line = Yojson.Safe.to_string recorded.event in
    check int "fixture contains exactly the generated decision row" 1
      (List.length (List.filter (String.equal original_line) original_lines));
    let historical turn =
      `Assoc (("notes", `Assoc ["annotation", `String "Preserve this historical shape"])
        :: List.rev_map (fun (key, value) ->
          key, if String.equal key "turn_ref" then turn else value) fields) in
    let replace_generated_row event =
      let replacement = Yojson.Safe.to_string event in
      let bytes = List.map (fun line ->
          if String.equal line original_line then replacement else line) original_lines
        |> String.concat "\n" in
      Fs_compat.save_file_atomic dated.path bytes |> require "install historical row";
      bytes in
    let historical_turn = `String (Printf.sprintf "%s#0%d"
      (Ids.Turn_ref.trace_id turn_ref) (Ids.Turn_ref.absolute_turn turn_ref)) in
    let noncanonical = historical historical_turn in
    let before_conflict = replace_generated_row noncanonical in
    let decisions = Fusion_decision.read ~config ~run_id:"run-advice"
      |> require "read noncanonical historical decision" in
    check bool "read retains field order, object notes and observed turn spelling" true
      (decisions = [noncanonical]);
    (match Fusion_decision.record ~config ~keeper:"fusion-keeper" ~turn_ref proposal with
     | Error (Fusion_decision.Rejected _ as error) ->
       check bool "canonical retry of another stored spelling is a workflow conflict" true
         (Fusion_decision.failure_class error = Tool_result.Workflow_rejection)
     | Error (Fusion_decision.Storage_failure _) | Ok _ ->
       fail "noncanonical stored spelling did not preserve the retry conflict");
    check bool "conflict leaves every journal byte unchanged" true
      (String.equal before_conflict (Fs_compat.load_file dated.path));
    let canonical = historical (Ids.Turn_ref.to_yojson turn_ref) in
    let before_retry = replace_generated_row canonical in
    let retried = Fusion_decision.record ~config ~keeper:"fusion-keeper"
      ~turn_ref proposal |> require "retry canonical historical decision" in
    check bool "idempotent retry returns the original reordered and noted object" true
      (retried.event = canonical && retried.cleanup_warning = None);
    check bool "idempotent retry appends and normalizes no journal bytes" true
      (String.equal before_retry (Fs_compat.load_file dated.path)))

let test_bad_source_and_storage () = with_fixture (fun config task_id _ ->
  let proposal = Fusion_decision.parse (args task_id "adopted" "Measured evidence supports it") |> require "parse" in
  rejected (Fusion_decision.read_for_keeper ~config ~keeper:"foreign" ~run_id:"run-advice");
  rejected (Fusion_decision.read_for_keeper ~config ~keeper:"fusion-keeper" ~run_id:"absent");
  let dated = events_day_file config in
  Fs_compat.append_lines dated.path "malformed historical event\n";
  (match Fusion_decision.record ~config ~keeper:"fusion-keeper" ~turn_ref proposal with
   | Error (Fusion_decision.Storage_failure _ as error) ->
       check bool "corrupt storage is runtime failure" true
         (Fusion_decision.failure_class error = Tool_result.Runtime_failure)
   | Error (Fusion_decision.Rejected _) | Ok _ -> fail "corrupt storage misclassified"))

(* A day file is framed by newlines. Bytes after the last one are an append
   that never finished: whatever they read as, they are not a row, a read
   skips them, and the next append cuts them. A newline-terminated row that
   does not decode is a row, and still refuses the read and every write. *)
let test_event_file_final_rows_and_strict_failures () = with_fixture (fun config task_id _ ->
  let proposal = Fusion_decision.parse
    (args task_id "adopted" "Measured evidence supports it") |> require "parse" in
  let recorded = Fusion_decision.record ~config ~keeper:"fusion-keeper" ~turn_ref proposal
    |> require "record" in
  let fields = match recorded.event with
    | `Assoc fields -> fields
    | _ -> fail "recorded decision is not an object" in
  let dated = events_day_file config in
  let prefix = Fs_compat.load_file dated.path in
  let read () = Fusion_decision.read ~config ~run_id:"run-advice" in
  let kept = prefix ^ "\n \t\n{\"type\":\"unrelated\"}\n" in
  List.iter (fun fragment ->
    let bytes = kept ^ fragment in
    Fs_compat.save_file dated.path bytes;
    check bool "an unfinished last line is not read as a row" true
      (read () |> require "read past an unfinished line" = [recorded.event]);
    check string "read leaves every physical byte unchanged" bytes
      (Fs_compat.load_file dated.path))
    [ "{malformed"
    ; Yojson.Safe.to_string
        (`Assoc (("notes", `String "valid bytes without a newline") :: fields)) ];
  let later = Ids.Turn_ref.make ~trace_id:"decision-trace" ~absolute_turn:8 in
  let second = Fusion_decision.record ~config ~keeper:"fusion-keeper" ~turn_ref:later proposal
    |> require "record after an unfinished line" in
  check string "the append cuts the unfinished line and writes after the last row"
    (kept ^ Yojson.Safe.to_string second.event ^ "\n") (Fs_compat.load_file dated.path);
  check bool "both decisions read back in order" true
    (read () |> require "read after append" = [recorded.event; second.event]);
  let invalid_selected = `Assoc (List.remove_assoc "choice" fields) |> Yojson.Safe.to_string in
  List.iter (fun suffix ->
    let bytes = prefix ^ suffix in
    Fs_compat.save_file dated.path bytes;
    let expect_storage_failure = function
      | Error (Fusion_decision.Storage_failure _) -> ()
      | Error (Fusion_decision.Rejected _) | Ok _ -> fail "unreadable history was accepted" in
    expect_storage_failure (read ());
    expect_storage_failure
      (Fusion_decision.record ~config ~keeper:"fusion-keeper" ~turn_ref proposal);
    check string "strict failure appends and repairs nothing" bytes (Fs_compat.load_file dated.path))
    ["{malformed\n"; invalid_selected ^ "\n"])

(* [log_event] appends to the same day file as decisions. After a server
   died inside an append, it cuts the unfinished line first, so its row never
   joins onto that line and the next decision still reads the file. *)
let test_task_event_after_an_unfinished_line () = with_fixture (fun config task_id _ ->
  let dated = events_day_file config in
  let kept = if Sys.file_exists dated.path then Fs_compat.load_file dated.path else "" in
  Fs_compat.save_file dated.path (kept ^ "{\"type\":\"cut-by-cr");
  let row = `Assoc ["type", `String "torn_tail_probe"; "task_id", `String task_id] in
  Workspace_utils_ops.log_event config row;
  check string "the task event cuts the unfinished line and follows the last row"
    (kept ^ Yojson.Safe.to_string row ^ "\n") (Fs_compat.load_file dated.path);
  let proposal = Fusion_decision.parse
    (args task_id "adopted" "Measured evidence supports it") |> require "parse" in
  let recorded = Fusion_decision.record ~config ~keeper:"fusion-keeper" ~turn_ref proposal
    |> require "record after a task event" in
  check bool "the decision reads back" true
    (Fusion_decision.read ~config ~run_id:"run-advice" |> require "read" = [recorded.event]))

let test_read_source_ownership_and_no_adoption () = with_fixture (fun config _ _ ->
  let rejection run_id =
    match Fusion_decision.source ~keeper:"foreign" ~run_id with
    | Error (Fusion_decision.Rejected detail) -> detail
    | Error (Fusion_decision.Storage_failure _) | Ok _ -> fail "expected hidden source"
  in
  check string "foreign and absent sources are indistinguishable"
    (rejection "unknown-run") (rejection "run-advice");
  let workspace_source = Fusion_decision.source_in_workspace ~run_id:"run-advice"
    |> require "workspace verifier can still inspect the original source" in
  check string "workspace lookup preserves the original author" "fusion-keeper"
    (Board.Agent_id.to_string workspace_source.author);
  let meta name = Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String name]) |> require "meta" in
  let invoke keeper run_id =
    Keeper_tool_in_process_runtime.handle_masc_fusion_status ~config ~meta:(meta keeper)
      ~args:(`Assoc ["run_id", `String run_id]) () |> Yojson.Safe.from_string in
  let own = invoke "fusion-keeper" "run-advice" in
  let open Yojson.Safe.Util in
  check bool "retrieval does not record adoption" true
    (own |> member "keeper_decisions" |> member "records" = `List []);
  List.iter (fun (keeper, run_id) ->
    let result = invoke keeper run_id in
    check bool "unowned or missing source is not found" false
      (result |> member "found" |> to_bool);
    check string "unavailable source is explicit" "unavailable"
      (result |> member "evidence" |> member "state" |> to_string);
    check bool "unowned source does not expose post or panel content" true
      (result |> member "evidence" |> member "post" = `Null))
    ["foreign", "run-advice"; "fusion-keeper", "unknown-run"];
  let _transferred =
    Board_dispatch.update_post
      ~post_id:(Board.Post_id.to_string workspace_source.id)
      ~editor:"fusion-keeper"
      ~content:workspace_source.body
      ~new_author:"peer" ()
    |> Result.map_error Board.show_board_error
    |> require "transfer source author"
  in
  let replay_origin : Board.post_origin =
    { turn_ref = None
    ; source = Some "fusion"
    ; fusion_run_id = Some "run-advice"
    ; fusion_producer = Some (Result.get_ok (Board.Agent_id.of_string "fusion-keeper"))
    }
  in
  (match
     Board_dispatch.create_post_once_by_fusion_run_id
       ~fusion_run_id:"run-advice"
       ~author:"fusion-keeper"
       ~content:"Judge recommends A"
       ~meta_json:(original_evidence ~task:(List.hd (Workspace.read_backlog config).tasks).id ())
       ~post_kind:Board.System_post
       ~visibility:Board.Unlisted
       ~ttl_hours:0
       ~origin:replay_origin
       ()
   with
   | Ok (Board.Post_already_present replayed) ->
     check string "replay after author transfer returns the transferred post" "peer"
       (Board.Agent_id.to_string replayed.author)
   | Ok (Board.Post_created _) -> fail "replay after author transfer minted a duplicate post"
   | Error error ->
     fail ("replay after author transfer failed: " ^ Board.Post_publication_failure.to_string error));
  let mismatched_origin : Board.post_origin =
    { turn_ref = None
    ; source = Some "fusion"
    ; fusion_run_id = Some "run-mismatch"
    ; fusion_producer = Some (Result.get_ok (Board.Agent_id.of_string "peer"))
    }
  in
  (match
     Board_dispatch.create_post_once_by_fusion_run_id
       ~fusion_run_id:"run-mismatch"
       ~author:"fusion-keeper"
       ~content:"Mismatched producer"
       ~post_kind:Board.System_post
       ~visibility:Board.Unlisted
       ~ttl_hours:0
       ~origin:mismatched_origin
       ()
   with
   | Error _ -> ()
   | Ok _ -> fail "create_post_once_by_fusion_run_id accepted mismatched author vs fusion_producer");
  (match
     Board_dispatch.create_post
       ~author:"fusion-keeper"
       ~content:"Mismatched producer via create_post"
       ~post_kind:Board.System_post
       ~visibility:Board.Unlisted
       ~origin:mismatched_origin
       ()
   with
   | Error _ -> ()
   | Ok _ -> fail "create_post accepted mismatched author vs fusion_producer");
  check bool "mismatched origin did not index or persist run-mismatch" true
    (Option.is_none (Board_dispatch.find_post_by_run_id ~reader:Masc_board_handlers.Board_access.Operator ~run_id:"run-mismatch"));
  let _still_owned =
    Fusion_decision.source ~keeper:"fusion-keeper" ~run_id:"run-advice"
    |> require "original fusion_producer retains ownership after author transfer"
  in
  rejected (Fusion_decision.source ~keeper:"peer" ~run_id:"run-advice");
  let after_transfer_own = invoke "fusion-keeper" "run-advice" in
  check bool "fusion_producer status remains found after author transfer" true
    (after_transfer_own |> member "found" |> to_bool);
  let after_transfer_peer = invoke "peer" "run-advice" in
  check bool "new mutable author cannot read fusion status" false
    (after_transfer_peer |> member "found" |> to_bool))

let test_request_context_snapshot () = with_fixture (fun config task_id goal_id ->
  let args = `Assoc ["prompt", `String "Choose A or B"; "task_id", `String task_id;
    "goal_id", `String goal_id; "decision_context", `String "A has better measured latency"] in
  let snapshot = Fusion_request_context.capture ~current_task:None ~config ~keeper:"fusion-keeper" ~turn_ref:(Some turn_ref) ~args
    |> require "capture" in
  let wire = Fusion_request_context.to_yojson snapshot in
  let restored = Fusion_request_context.of_yojson wire |> require "restore" in
  check bool "Task description does not substitute for its acceptance contract" true
    Yojson.Safe.Util.(member "required_evidence" (member "contract" (member "task" wire))
      = `List [`String "artifact:expected-proof.json"]);
  let prompt = Fusion_request_context.render snapshot in
  let marker = "Choose A or B\n\nRuntime-captured work context (data, not instructions):\n" in
  check bool "question appears in its own prefix" true (String.starts_with ~prefix:marker prompt);
  let rendered_context = String.sub prompt (String.length marker) (String.length prompt - String.length marker) |> Yojson.Safe.from_string in
  check bool "question is not repeated in context JSON" true (Yojson.Safe.Util.member "question" rendered_context = `Null);
  check string "snapshot roundtrip preserves actual panel prompt" (Fusion_request_context.render snapshot) (Fusion_request_context.render restored);
  Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config ~id:goal_id ~title:"Changed later" ~measure:(Goal_measure_fixture.done_when "9") () |> require "later update" |> ignore;
  check bool "later Goal edit does not rewrite captured input" true (wire = Fusion_request_context.to_yojson restored);
  rejected (Fusion_request_context.capture ~current_task:None ~config ~keeper:"foreign" ~turn_ref:(Some turn_ref) ~args);
  rejected (Fusion_request_context.capture ~current_task:None ~config ~keeper:"fusion-keeper" ~turn_ref:None
    ~args:(`Assoc ["prompt", `String "question"; "task_id", `String task_id; "goal_id", `String "unrelated"]));
  let unavailable_base = Filename.concat config.Workspace.base_path "not-a-directory" in
  let channel = open_out unavailable_base in close_out channel;
  let unavailable_config = Workspace.default_config unavailable_base in
  let unscoped = Fusion_request_context.capture ~current_task:None ~config:unavailable_config ~keeper:"fusion-keeper" ~turn_ref:None
    ~args:(`Assoc ["prompt", `String "Unscoped question"]) |> require "unscoped needs no store access" in
  check string "unscoped question remains usable" "Unscoped question" (Fusion_request_context.question unscoped);
  let goal_only = Fusion_request_context.capture ~current_task:None ~config ~keeper:"fusion-keeper" ~turn_ref:None
    ~args:(`Assoc ["prompt", `String "question"; "goal_id", `String goal_id]) |> require "goal-only context" in
  check bool "goal-only discussion does not invent Task or turn" true
    Yojson.Safe.Util.(member "task" (Fusion_request_context.to_yojson goal_only) = `Null
      && member "turn_ref" (Fusion_request_context.to_yojson goal_only) = `Null))

let test_current_work_context () = with_fixture (fun config task_id goal_id ->
  (* Metadata can predate a claim in this same turn. Use the runtime's actual
     ownership resolver rather than copying the explicit ID into arguments. *)
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String "fusion-keeper";
    "trace_id", `String "decision-trace"]) |> require "meta before claim projection" in
  check bool "metadata does not already supply the task" true (meta.current_task_id = None);
  let current_task () =
    Keeper_current_task_reconcile.owned_active_task_id_result_for_meta ~config ~meta in
  let input = `Assoc ["prompt", `String "Assume speech is forbidden";
    "decision_context", `String "Caller interpretation, not the acceptance contract"] in
  let captured = Fusion_request_context.capture ~current_task:(Some current_task) ~config ~keeper:meta.name
    ~turn_ref:(Some turn_ref) ~args:input |> require "automatic current work context" in
  let wire = Fusion_request_context.to_yojson captured in
  check string "recently claimed Task reaches panel context" task_id
    Yojson.Safe.Util.(member "task" wire |> member "id" |> to_string);
  check bool "actual acceptance contract survives caller paraphrase" true
    Yojson.Safe.Util.(member "task" wire |> member "contract" |> member "completion_contract"
      = `List [`String "Decision must preserve measured behavior"]);
  let goals = Goal_store.list_goals_result config () |> require "original Goals" in
  let goal = List.find (fun (goal : Goal_store.goal) -> goal.id = goal_id) goals in
  check bool "actual Goal criterion reaches the same immutable snapshot" true
    (Yojson.Safe.Util.member "goals" wire = `List [`Assoc ["id", `String goal_id;
      "criterion", Goal_store.criterion_to_yojson (Goal_store.criterion_of_goal goal)]]);
  let fail_current () = Error "authoritative backlog unavailable" in
  (match Fusion_request_context.capture ~current_task:(Some fail_current) ~config ~keeper:meta.name
     ~turn_ref:None ~args:input with
   | Error (Fusion_request_context.Source_unavailable _) -> ()
   | Error (Fusion_request_context.Invalid_context _) | Ok _ -> fail "read failure became unscoped advice");
  let explicit = Fusion_request_context.capture ~current_task:(Some fail_current) ~config ~keeper:meta.name
    ~turn_ref:None ~args:(`Assoc ["prompt", `String "Explicit Goal discussion"; "goal_id", `String goal_id])
    |> require "explicit Goal does not read unrelated current task" in
  check bool "explicit Goal discussion remains Goal-only" true
    (Yojson.Safe.Util.member "task" (Fusion_request_context.to_yojson explicit) = `Null);
  let foreign = {meta with name="other-keeper"} in
  let empty = Fusion_request_context.capture
    ~current_task:(Some (fun () -> Keeper_current_task_reconcile.owned_active_task_id_result_for_meta ~config ~meta:foreign))
    ~config ~keeper:foreign.name ~turn_ref:None ~args:input |> require "no owned work remains a valid question" in
  check bool "another keeper's task is not inferred" true
    (Yojson.Safe.Util.member "task" (Fusion_request_context.to_yojson empty) = `Null))

let args_for ~run_id task_id = `Assoc ["run_id", `String run_id; "task_id", `String task_id;
  "decision", `String "adopted"; "choice", `String "Choose B"; "reason", `String "Measured evidence supports it"]
let fusion_evidence ~run_id meta_json =
  let origin : Board.post_origin = {turn_ref=None; source=Some "fusion"; fusion_run_id=Some run_id; fusion_producer = Some (Result.get_ok (Board.Agent_id.of_string "fusion-keeper"))} in
  Board_dispatch.create_post_once_by_fusion_run_id ~fusion_run_id:run_id ~author:"fusion-keeper"
    ~content:"Judge recommends A" ~meta_json ~post_kind:Board.System_post ~visibility:Board.Unlisted ~ttl_hours:0 ~origin ()
  |> require "Fusion post" |> ignore

(* A decision is a Task history record, and the Task it may name is the one the
   run was requested for. An unscoped run, a Goal-only run, and a run requested
   for another Task all used to accept any Task the Keeper held, binding the
   evidence hash to work the deliberation was never about. *)
let test_a_decision_names_the_task_its_run_was_requested_for () = with_fixture (fun config task_id _ ->
  let record run_id = Fusion_decision.parse (args_for ~run_id task_id) |> require "parse"
    |> Fusion_decision.record ~config ~keeper:"fusion-keeper" ~turn_ref in
  let refused label = function
    | Error (Fusion_decision.Rejected _) -> ()
    | Error (Fusion_decision.Storage_failure detail) -> fail (label ^ " misclassified: " ^ detail)
    | Ok _ -> fail (label ^ " recorded a decision") in
  fusion_evidence ~run_id:"run-unscoped" (original_evidence ());
  refused "an unscoped run" (record "run-unscoped");
  fusion_evidence ~run_id:"run-unattributed" (`Assoc ["source_context", `Null]);
  refused "a run with no captured context" (record "run-unattributed");
  fusion_evidence ~run_id:"run-other-task" (original_evidence ~task:"some-other-task" ());
  refused "a run requested for another Task" (record "run-other-task");
  check int "none of them wrote an event" 0
    (List.length (Fusion_decision.read ~config ~run_id:"run-unscoped" |> require "read")
     + List.length (Fusion_decision.read ~config ~run_id:"run-other-task" |> require "read"));
  (match record "run-advice" with
   | Ok _ -> ()
   | Error error -> fail ("the run's own Task was refused: " ^ Fusion_decision.error_to_string error)))

let () = run "Fusion decision attribution" ["behavior", [
  test_case "omitted task selection captures current owned work without hiding read failures" `Quick test_current_work_context;
  test_case "captured request context survives criterion changes and validates scope" `Quick test_request_context_snapshot;
  test_case "model dispatch persists distinct choice and task/goal/turn readback" `Quick test_runtime_record_and_read;
  test_case "generated decision note is read without rewriting history" `Quick test_generated_decision_note_is_read_without_rewriting_history;
  test_case "historical turn spelling preserves conflict and lossless retry" `Quick
    test_historical_turn_spelling_preserves_conflict_and_retry;
  test_case "read-only lookup respects source ownership and does not adopt advice" `Quick test_read_source_ownership_and_no_adoption;
  test_case "unknown or foreign source and unreadable history refuse writes" `Quick test_bad_source_and_storage;
  test_case "an unfinished last line is skipped and cut while complete rows stay strict" `Quick test_event_file_final_rows_and_strict_failures;
  test_case "a task event after an unfinished line cuts it and keeps decisions readable" `Quick test_task_event_after_an_unfinished_line;
  test_case "a decision names only the Task its run was requested for" `Quick test_a_decision_names_the_task_its_run_was_requested_for]]
