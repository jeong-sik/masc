(* Fusion run registry persistence.

   Verify that register/complete append JSONL events and that replay restores
   the registry with completed-run pruning. Tests are isolated: each case gets
   its own temp file path; the process-wide {!Fusion_run_registry.global} is
   never touched. *)

open Alcotest
module R = Fusion_run_registry

let parse s = Yojson.Safe.from_string s

let remove_if_exists path =
  try Sys.remove path with
  | Sys_error _ -> ()
;;

;;

let fresh_path suffix =
  let path = Filename.temp_file "fusion-runs-" suffix in
  remove_if_exists path;
  path
;;

let field j k =
  match j with
  | `Assoc l -> List.assoc_opt k l
  | _ -> None
;;

let str j k =
  match field j k with
  | Some (`String s) -> s
  | _ -> failwith (Printf.sprintf "missing string field %s" k)
;;

let object_ j k =
  match field j k with
  | Some (`Assoc _ as value) -> value
  | _ -> failwith (Printf.sprintf "missing object field %s" k)
;;

let float_ j k =
  match field j k with
  | Some (`Float f) -> f
  | _ -> failwith (Printf.sprintf "missing float field %s" k)
;;

(* (1) Register + complete writes two JSONL lines plus a trailing newline. *)
let test_persist_register_complete () =
  let path = fresh_path ".jsonl" in
  let t = R.create ~path () in
  R.register_running t ~run_id:"r1" ~keeper:"k" ~preset:"p" ~roster:Fusion_types.preset_roster ~topology:Fusion_types.Simple ~started_at:1.0;
  R.mark_completed t ~run_id:"r1" ~outcome:R.Succeeded;
  let before_replay = Option.get (R.get t ~run_id:"r1") in
  let after_replay = Option.get (R.get (R.replay path) ~run_id:"r1") in
  check (option (float 0.0)) "completion timestamp survives replay"
    before_replay.finished_at after_replay.finished_at;
  check bool "terminal timestamp is recorded" true (Option.is_some before_replay.finished_at);
  let content = Fs_compat.load_file path in
  let lines = String.split_on_char '\n' content in
  check int "two events + trailing newline" 3 (List.length lines);
  let event1 = parse (List.nth lines 0) in
  check string "event1 kind" "register" (str event1 "event");
  check string "event1 id" "r1" (str event1 "id");
  let registration = object_ event1 "registration" in
  check string "event1 keeper" "k" (str registration "keeper");
  check string "event1 preset" "p" (str registration "preset");
  check (float 0.001) "event1 started_at" 1.0 (float_ event1 "started_at");
  let event2 = parse (List.nth lines 1) in
  check string "event2 kind" "complete" (str event2 "event");
  check string "event2 id" "r1" (str event2 "id");
  check string "event2 outcome" "succeeded" (str (object_ (object_ event2 "completion") "result") "outcome")
;;

let test_persist_failure_detail () =
  let path = fresh_path "-failure.jsonl" in
  let t = R.create ~path () in
  R.register_running t ~run_id:"r-fail" ~keeper:"k" ~preset:"p" ~roster:Fusion_types.preset_roster ~topology:Fusion_types.Simple ~started_at:1.0;
  R.mark_completed t ~run_id:"r-fail"
    ~outcome:(R.Failed { reason = "judge failed: bad json"; code = "parse_error" });
  let content = Fs_compat.load_file path in
  let lines = String.split_on_char '\n' content in
  let event2 = parse (List.nth lines 1) in
  let completion = object_ (object_ event2 "completion") "result" in
  check string "event2 failure" "judge failed: bad json" (str completion "reason");
  check string "event2 failure_code" "parse_error" (str completion "code");
  let replayed = R.replay path in
  match R.get replayed ~run_id:"r-fail" with
  | Some { R.status = R.Completed (R.Failed { reason; code }); _ } ->
    check string "replayed failure" "judge failed: bad json" reason;
    check string "replayed failure_code" "parse_error" code
  | Some _ -> fail "expected replayed failed completion"
  | None -> fail "expected replayed run"
;;

(* A sink can publish a terminal observation before its continuation wake
   fails. Recovery re-projects that completed run; its original timestamp
   belongs to the persisted observation, not the later recovery attempt. *)
let test_reprojection_preserves_first_completion_after_restart () =
  let path = fresh_path "-reprojected-completion.jsonl" in
  Fun.protect ~finally:(fun () -> remove_if_exists path) (fun () ->
    Fs_compat.save_file path
      (String.concat "\n"
         [ {|{"event":"register","id":"recovered","started_at":10.0,"registration":{"keeper":"k","preset":"p","topology":"simple"}}|}
         ; {|{"event":"complete","id":"recovered","completion":{"result":{"outcome":"succeeded"},"finished_at":15.0}}|}
         ; ""
         ]);
    let outcome = R.Succeeded_with_summary
        { decision = R.decision_preview_of_string "publish"
        ; summary = "The recovered evidence is available."
        } in
    let check_completion registry =
      match R.get registry ~run_id:"recovered" with
      | Some { R.finished_at = Some finished_at
             ; status = R.Completed (R.Succeeded_with_summary { summary; _ }); _ } ->
        check (float 0.0) "reprojection retains the first terminal time" 15.0 finished_at;
        check string "outcome projection can still refresh"
          "The recovered evidence is available." summary
      | Some _ | None -> fail "reprojection lost the completed run"
    in
    let recovered = R.replay path in
    R.mark_completed recovered ~run_id:"recovered" ~outcome;
    check_completion recovered;
    let restarted = R.replay path in
    check_completion restarted;
    R.mark_completed restarted ~run_id:"recovered" ~outcome;
    check_completion (R.replay path))
;;

let test_persist_success_summary () =
  let path = fresh_path "-summary.jsonl" in
  let t = R.create ~path () in
  R.register_running t ~run_id:"r-summary" ~keeper:"k" ~preset:"p"
    ~roster:Fusion_types.preset_roster ~topology:Fusion_types.Simple ~started_at:1.0;
  R.mark_completed t ~run_id:"r-summary"
    ~outcome:
      (R.Succeeded_with_summary
         { decision = R.decision_preview_of_string "recommend — ship"
         ; summary = "The panel reached consensus."
         });
  let content = Fs_compat.load_file path in
  let event2 = parse (List.nth (String.split_on_char '\n' content) 1) in
  let completion = object_ (object_ event2 "completion") "result" in
  check string "persisted decision" "recommend — ship" (str completion "decision");
  check string "persisted summary" "The panel reached consensus."
    (str completion "summary");
  let replayed = R.replay path in
  match R.get replayed ~run_id:"r-summary" with
  | Some
      { R.status =
          R.Completed (R.Succeeded_with_summary { decision; summary })
      ; _
      } ->
    check string "replayed decision" "recommend — ship"
      (R.decision_preview_to_string decision);
    check string "replayed summary" "The panel reached consensus." summary
  | Some _ -> fail "expected replayed success summary"
  | None -> fail "expected replayed run"
;;

(* (2) Replay prunes completed runs to the newest [max_completed_retained]
   without resurrecting register-only rows as live work after restart. *)
let test_replay_prunes_completed () =
  let path = fresh_path "-prune.jsonl" in
  let t = R.create ~path () in
  for i = 1 to 70 do
    R.register_running
      t
      ~run_id:("r" ^ string_of_int i)
      ~keeper:"k"
      ~preset:"p" ~roster:Fusion_types.preset_roster ~topology:Fusion_types.Simple
      ~started_at:(float_of_int i);
    R.mark_completed t ~run_id:("r" ^ string_of_int i) ~outcome:R.Succeeded
  done;
  (* Leave one run in [Running] state; replay must drop it because the worker
     fiber died with the old process. *)
  R.register_running t ~run_id:"r-running" ~keeper:"k" ~preset:"p" ~roster:Fusion_types.preset_roster ~topology:Fusion_types.Simple ~started_at:71.0;
  let t2 = R.replay path in
  let runs = R.list_runs t2 in
  check int "pruned completed only" R.max_completed_retained (List.length runs);
  check bool "replayed running run dropped" true
    (Option.is_none (R.get t2 ~run_id:"r-running"));
  check bool "history retains bytes without resurrecting stale running work" true
    (String_util.contains_substring (Fs_compat.load_file path) "r-running");
  (match R.get_for_observer t2 ~run_id:"r1" with
   | Ok (Some {keeper="k"; status=R.Completed R.Succeeded;_}) -> ()
   | _ -> fail "evicted terminal owner and outcome must survive restart");
  check bool "latest unfinished lifecycle is not restored by observer lookup" true
    (R.get_for_observer t2 ~run_id:"r-running" = Ok None);
  (* The dashboard list remains bounded; only exact observer reads use history. *)
  check bool "newest completed kept" true (Option.is_some (R.get t2 ~run_id:"r70"));
  check bool "oldest completed pruned" true (Option.is_none (R.get t2 ~run_id:"r1"))
;;

(* 실행별 명단: 저장 줄에는 바꾼 칸만 적히고, 되읽으면 같은 명단이다. 바꾸지 않은 run
   의 줄에는 명단 키가 없다. dashboard 와 TUI 가 읽는 run_to_yojson 은 명단을 늘
   [roster] 로 싣는다. *)
let test_roster_survives_replay () =
  let path = fresh_path "-roster.jsonl" in
  let t = R.create ~path () in
  let swapped : Fusion_types.roster =
    { judge_route = Some "fusion-judge"
    ; panel_routes = Some [ "stub-http.stub-model"; "claude_code.claude-sonnet-5" ]
    }
  in
  let judge_only : Fusion_types.roster = { judge_route = Some "fusion-judge"; panel_routes = None } in
  R.register_running t ~run_id:"r-swapped" ~keeper:"k" ~preset:"p" ~roster:swapped
    ~topology:Fusion_types.Simple ~started_at:1.0;
  R.register_running t ~run_id:"r-judge" ~keeper:"k" ~preset:"p" ~roster:judge_only
    ~topology:Fusion_types.Simple ~started_at:2.0;
  R.register_running t ~run_id:"r-preset" ~keeper:"k" ~preset:"p"
    ~roster:Fusion_types.preset_roster ~topology:Fusion_types.Simple ~started_at:3.0;
  (* Replay drops Running entries, so each run is completed before the log is
     read back. *)
  List.iter
    (fun run_id -> R.mark_completed t ~run_id ~outcome:R.Succeeded)
    [ "r-swapped"; "r-judge"; "r-preset" ];
  let replayed = R.replay path in
  let roster_t = testable Fusion_types.pp_roster Fusion_types.equal_roster in
  let replayed_roster run_id =
    match R.get replayed ~run_id with
    | Some run -> run.R.roster
    | None -> failwith (Printf.sprintf "run %s did not survive replay" run_id)
  in
  check roster_t "swapped roster survives replay" swapped (replayed_roster "r-swapped");
  check roster_t "judge-only roster survives replay" judge_only (replayed_roster "r-judge");
  check roster_t "preset roster survives replay" Fusion_types.preset_roster
    (replayed_roster "r-preset");
  let registration run_id =
    Fs_compat.load_file path
    |> String.split_on_char '\n'
    |> List.filter (fun line -> not (String.equal (String.trim line) ""))
    |> List.map parse
    |> List.find_opt (fun event ->
      String.equal (str event "event") "register" && String.equal (str event "id") run_id)
    |> function
    | Some event -> object_ event "registration"
    | None -> failwith (Printf.sprintf "no register line for %s" run_id)
  in
  let preset_line = registration "r-preset" in
  check bool "a preset run writes no judge_route" true
    (Option.is_none (field preset_line "judge_route"));
  check bool "a preset run writes no panel_routes" true
    (Option.is_none (field preset_line "panel_routes"));
  check bool "a judge-only run writes no panel_routes" true
    (Option.is_none (field (registration "r-judge") "panel_routes"));
  match R.get replayed ~run_id:"r-swapped" with
  | Some run ->
    check bool "run_to_yojson carries the roster" true
      (field (R.run_to_yojson run) "roster" = Some (Fusion_types.roster_to_yojson swapped))
  | None -> fail "swapped run missing after replay"
;;

(* (3) A fresh registry without a backing path does not write files. *)
let test_no_path_is_in_memory_only () =
  let path = fresh_path "-no-path.jsonl" in
  let t = R.create () in
  R.register_running t ~run_id:"r1" ~keeper:"k" ~preset:"p" ~roster:Fusion_types.preset_roster ~topology:Fusion_types.Simple ~started_at:1.0;
  R.mark_completed t ~run_id:"r1" ~outcome:R.Succeeded;
  check bool "no file created" false (Sys.file_exists path)
;;

(* (4) Replay skips malformed lines without dropping valid neighboring events. *)
let test_replay_skips_malformed_lines () =
  let path = fresh_path "-malformed.jsonl" in
  Fs_compat.save_file
    path
    (String.concat
       "\n"
       [ {|{"event":"register","id":"r1","started_at":1.0,"registration":{"keeper":"k","preset":"p","topology":"simple"}}|}
       ; {|not-json|}
       ; {|{"event":"register","id":42,"started_at":2.0,"registration":{"keeper":"k","preset":"p","topology":"simple"}}|}
       ; {|{"event":"complete","id":"r1","completion":{"result":{"outcome":"failed"},"finished_at":15.0}}|}
       ; {|{"event":"complete","id":"r1","completion":{"result":{"outcome":"failed","reason":"bad result","code":"bad_result"},"finished_at":15.0}}|}
       ; ""
       ]);
  let t = R.replay path in
  (match R.get t ~run_id:"r1" with
   | Some { R.status = R.Completed (R.Failed _); _ } -> ()
   | Some _ -> fail "expected replayed run to be completed as failed"
   | None -> fail "expected valid replay events around malformed line to load");
  check bool "malformed evidence is preserved" true
    (String_util.contains_substring (Fs_compat.load_file path) "not-json")
;;

(* 명단 키의 모양은 replay 가 검사한다. 문자열이 아닌 원소가 섞인 줄은 그 실행만
   버리고, 옆의 온전한 줄은 그대로 읽는다. *)
let test_replay_rejects_a_non_string_panel_route () =
  let path = fresh_path "-bad-roster.jsonl" in
  Fs_compat.save_file
    path
    (String.concat
       "\n"
       [ {|{"event":"register","id":"bad","started_at":1.0,"registration":{"keeper":"k","preset":"p","topology":"simple","panel_routes":["a",7]}}|}
       ; {|{"event":"complete","id":"bad","completion":{"result":{"outcome":"succeeded"},"finished_at":2.0}}|}
       ; {|{"event":"register","id":"good","started_at":3.0,"registration":{"keeper":"k","preset":"p","topology":"simple","panel_routes":["a"]}}|}
       ; {|{"event":"complete","id":"good","completion":{"result":{"outcome":"succeeded"},"finished_at":4.0}}|}
       ; ""
       ]);
  let t = R.replay path in
  check bool "a non-string panel route drops that run" true
    (Option.is_none (R.get t ~run_id:"bad"));
  match R.get t ~run_id:"good" with
  | Some run ->
    check
      (testable Fusion_types.pp_roster Fusion_types.equal_roster)
      "the neighbouring run still reads its roster"
      ({ judge_route = None; panel_routes = Some [ "a" ] } : Fusion_types.roster)
      run.R.roster
  | None -> fail "a valid roster line must survive its malformed neighbour"
;;

(* (5) Replay streams raw JSONL without discarding durable observer authority. *)
let test_replay_streams_and_retains_history () =
  let path = fresh_path "-stream.jsonl" in
  let before =
    {|{"event":"register","id":"r-stream","started_at":1.0,"registration":{"keeper":"k","preset":"p","topology":"simple"}}|}
  in
  let after =
    {|{"event":"complete","id":"r-stream","completion":{"result":{"outcome":"succeeded"},"finished_at":15.0}}|}
  in
  let blank_padding = String.make 70000 '\n' in
  let content = String.concat "\n" [ before; blank_padding; after; "" ] in
  Fs_compat.save_file
    path
    content;
  let t = R.replay path in
  (match R.get t ~run_id:"r-stream" with
   | Some { R.status = R.Completed R.Succeeded; _ } -> ()
   | Some _ -> fail "expected streamed run to be completed"
   | None -> fail "expected streamed run to replay");
  match Fs_compat.file_size path with
  | Some size -> check int "durable history is not automatically compacted" (String.length content) size
  | None -> fail "expected retained history log to exist"
;;

(* (6) A replayed registry appends to the same retained history. *)
let test_append_after_replay_targets_live_path () =
  let path = fresh_path "-append-after-replay.jsonl" in
  let original = R.create ~path () in
  R.register_running original ~run_id:"before" ~keeper:"k" ~preset:"p" ~roster:Fusion_types.preset_roster ~topology:Fusion_types.Simple ~started_at:1.0;
  R.mark_completed original ~run_id:"before" ~outcome:R.Succeeded;
  let replayed = R.replay path in
  R.register_running replayed ~run_id:"after" ~keeper:"k" ~preset:"p" ~roster:Fusion_types.preset_roster ~topology:Fusion_types.Simple ~started_at:2.0;
  R.mark_completed replayed ~run_id:"after" ~outcome:R.Succeeded;
  let replayed_again = R.replay path in
  check
    bool
    "earlier run remains"
    true
    (Option.is_some (R.get replayed_again ~run_id:"before"));
  check
    bool
    "post-replay append reaches live path"
    true
    (Option.is_some (R.get replayed_again ~run_id:"after"))
;;

(* (7) Replay does not compact away an unterminated tail line. *)
let test_replay_preserves_unterminated_tail () =
  let path = fresh_path "-partial-tail.jsonl" in
  let complete =
    {|{"event":"register","id":"r-partial","started_at":1.0,"registration":{"keeper":"k","preset":"p","topology":"simple"}}|}
  in
  let partial =
    {|{"event":"complete","id":"r-partial","completion":{"result":{"outcome":"succeeded"},"finished_at":15.0}}|}
  in
  let content = String.concat "\n" [ complete; partial ] in
  Fs_compat.save_file
    path
    content;
  let t = R.replay path in
  (match R.get t ~run_id:"r-partial" with
   | None -> ()
   | Some _ -> fail "unterminated completion line must not publish stale running work");
  check string "partial tail preserved" content (Fs_compat.load_file path)
;;

let test_startup_replay_diagnostics () =
  let path = fresh_path "-diagnostics.jsonl" in
  Fun.protect ~finally:(fun () -> remove_if_exists path) @@ fun () ->
  check bool "new instance is distinct from a startup read" true
    (R.replay_status (R.create ()) = Run_registry_core.Not_replayed);
  check bool "missing log is explicit" true
    (R.replay_status (R.replay path) = Run_registry_core.Log_absent);
  let initial = R.create ~path () in
  R.register_running initial ~run_id:"complete" ~keeper:"k" ~preset:"p"
    ~roster:Fusion_types.preset_roster ~topology:Fusion_types.Simple ~started_at:1.;
  R.mark_completed initial ~run_id:"complete" ~outcome:R.Succeeded;
  (match R.replay_status (R.replay path) with
   | Run_registry_core.Replayed
       { lines_read = 2
       ; malformed_lines = 0
       ; retired_registrations = 0
       ; retired_completions = 0
       ; dropped_running = 0
       ; reached_end = true
       } -> ()
   | _ -> fail "healthy completed replay must be explicit");
  let channel = open_out_gen [Open_append; Open_binary] 0o600 path in
  output_string channel "{unterminated";
  close_out channel;
  let before = Fs_compat.load_file path in
  (match R.replay_status (R.replay path) with
   | Run_registry_core.Replayed { reached_end = false; _ } -> ()
   | _ -> fail "a partial read must not appear healthy");
  check string "partial input was not compacted" before (Fs_compat.load_file path)
;;

let test_observer_lookup_refuses_reused_and_unreadable_history () =
  let path = fresh_path "-observer-history.jsonl" in
  Fun.protect ~finally:(fun () -> remove_if_exists path) @@ fun () ->
  let registry = R.create ~path () in
  let register registry id keeper started_at =
    R.register_running registry ~run_id:id ~keeper ~preset:"p"
      ~roster:Fusion_types.preset_roster ~topology:Fusion_types.Simple ~started_at in
  register registry "target" "original-owner" 1.;
  R.mark_completed registry ~run_id:"target"
    ~outcome:(R.Failed {reason="terminal evidence";code="captured"});
  for index = 1 to R.max_completed_retained do
    let id = "newer-" ^ string_of_int index in
    register registry id "other" (float_of_int (index + 1));
    R.mark_completed registry ~run_id:id ~outcome:R.Succeeded
  done;
  check bool "bounded cache evicts the target" true (Option.is_none (R.get registry ~run_id:"target"));
  let expect_terminal registry = match R.get_for_observer registry ~run_id:"target" with
    | Ok (Some {keeper="original-owner";status=R.Completed (R.Failed {reason="terminal evidence";code="captured"});_}) -> ()
    | _ -> fail "delayed exact observer lost its terminal owner/outcome" in
  expect_terminal registry;
  let replayed = R.replay path in
  expect_terminal replayed;
  (* Successive exact lookups read the indexed identity, and a later append
     remains visible without replaying the earlier history. *)
  expect_terminal replayed;
  register replayed "after-index" "later-owner" 500.;
  R.mark_completed replayed ~run_id:"after-index" ~outcome:R.Succeeded;
  expect_terminal replayed;
  check int "replay keeps only the bounded completed cache" R.max_completed_retained
    (List.length (R.list_runs replayed));
  let history = Fs_compat.load_file path in
  Test_file_fixture.append_bytes path "{incomplete";
  check bool "partial tail refuses stale fallback" true
    (Result.is_error (R.get_for_observer replayed ~run_id:"target"));
  Fs_compat.invalidate_cached_writer path;
  Fs_compat.save_file path (history ^ "not-json\n");
  check bool "malformed event refuses fallback" true
    (Result.is_error (R.get_for_observer replayed ~run_id:"target"));
  Fs_compat.invalidate_cached_writer path;
  Fs_compat.save_file path history;
  let reused = R.replay path in
  register reused "target" "replacement-owner" 1000.;
  let restarted = R.replay path in
  check bool "new unfinished registration supersedes old terminal owner" true
    (R.get_for_observer restarted ~run_id:"target" = Ok None);
  Sys.remove path;
  check bool "missing authoritative history is not an old terminal result" true
    (Result.is_error (R.get_for_observer restarted ~run_id:"target"))
;;

let () =
  run
    "fusion_run_registry_persist"
    [ ( "rfc-0266-phase-d"
      , [ test_case "observer lookup retains terminal identity and refuses invalid history" `Quick test_observer_lookup_refuses_reused_and_unreadable_history
        ; test_case "startup replay diagnostics" `Quick test_startup_replay_diagnostics
        ; test_case "register+complete append JSONL" `Quick test_persist_register_complete
        ; test_case "roster survives replay" `Quick test_roster_survives_replay
        ; test_case "replay rejects a non-string panel route" `Quick
            test_replay_rejects_a_non_string_panel_route
        ; test_case "failure detail survives replay" `Quick test_persist_failure_detail
        ; test_case "reprojection preserves first completion after restart" `Quick
            test_reprojection_preserves_first_completion_after_restart
        ; test_case "success summary survives replay" `Quick
            test_persist_success_summary
        ; test_case
            "replay prunes completed and drops stale running runs"
            `Quick
            test_replay_prunes_completed
        ; test_case "no-path registry is in-memory only" `Quick test_no_path_is_in_memory_only
        ; test_case "replay skips malformed lines" `Quick test_replay_skips_malformed_lines
        ; test_case "replay streams and retains observer history" `Quick test_replay_streams_and_retains_history
        ; test_case
            "append after replay targets the retained history"
            `Quick
            test_append_after_replay_targets_live_path
        ; test_case
            "replay preserves unterminated tail"
            `Quick
            test_replay_preserves_unterminated_tail
        ] )
    ]
;;
