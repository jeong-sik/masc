open Alcotest

module EO = Agent_core.Exact_output
module F = Exact_output_fixture
module Gate = Masc.Keeper_gate
module Q = Masc.Keeper_approval_queue
module QT = Keeper_approval_queue_rules_types
module Schema = Masc.Keeper_structured_output_schema
module Worker = Masc.Hitl_summary_worker
module Request = Masc.Hitl_summary_request
module Original = Masc.Hitl_judge_original
module Slot_scheduler = Llm_provider.Slot_scheduler

let yojson = testable Yojson.Safe.pretty_print Yojson.Safe.equal

let original_message_texts original =
  Original.messages original
  |> List.map (fun (message : Llm_provider.Types.message) ->
    match message.content with
    | [ Llm_provider.Types.Text text ] -> text
    | _ -> fail "judge original did not produce its three text messages")
;;

let judge_schema_instruction () =
  EO.make_output_requirement
    ~schema:Schema.hitl_context_summary_schema
    ~minimum_guarantee:EO.Json_syntax
  |> EO.schema_instruction_text
;;

let judgment_json judgment =
  `Assoc
    [ "context_summary", `String "The exact action matches visible context."
    ; "key_questions", `List [ `String "Is the target current?" ]
    ; "judgment", `String judgment
    ; "rationale", `String "The visible evidence supports this judgment."
    ]
;;

let rec rm_rf path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path)
    else Unix.unlink path
;;

let with_temp_dir prefix f =
  let path = Filename.temp_file prefix "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () -> rm_rf path) (fun () -> f path)
;;

let install_queue base_path =
  Q.For_testing.reset_runtime_state ();
  Masc.Keeper_registry.For_testing.clear ();
  match Q.install_persistence ~base_path with
  | Ok _ -> ()
  | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error)
;;

let ensure_registered_keeper ~base_path keeper_name =
  match Masc.Keeper_registry.get ~base_path keeper_name with
  | Some _ -> ()
  | None ->
    let meta =
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
          [ "name", `String keeper_name
          ; "trace_id", `String ("trace-" ^ keeper_name)
          ])
      |> Result.get_ok
    in
    ignore
      (Masc.Keeper_registry.register_offline
         ~base_path
         keeper_name
         meta)
;;

let pending_entry
      ?(input_tag = "default")
      ?(keeper_name = "keeper")
      ?(include_request_context = true)
      ~base_path
      ()
  =
  let request_context =
    `Assoc
      [ ( "initial"
        , `Assoc
            [ "history_messages", `List [ `String "older turn" ]
            ; "user_message", `String "inspect the exact requested operation"
            ; "dynamic_context", `String "current context"
            ] )
      ; "completed_tool_calls", `List []
      ]
  in
  let id =
    match
      Q.submit_pending ~origin:Keeper_approval_origin.unavailable
        ~keeper_name
        ~tool_name:"external-effect"
        ~call_summary:None
        ~input:
          (`Assoc
             [ "target", `String "document"
             ; "body", `String "hello"
             ; "input_tag", `String input_tag
             ])
        ~base_path
        ?request_context:
          (if include_request_context then Some request_context else None)
        ()
    with
    | Ok submission -> submission.approval_id
    | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  (match Q.mark_summary_pending ~id with
   | Ok true -> ()
   | Ok false -> fail "summary did not enter pending state"
   | Error error -> fail (Masc.Keeper_approval_queue_result.summary_transition_error_to_string error));
  match Q.For_testing.get_pending_entry_unchecked ~id with
  | Some entry ->
    ensure_registered_keeper ~base_path entry.keeper_name;
    entry
  | None -> fail "pending approval disappeared"
;;

let publish_lane ?(official_clients = []) ?(max_output_tokens = Some 4_096) ?runtime_observations
      slot_ids snapshot =
  match
    Runtime.publish_exact_output_registry
      ?runtime_observations
      ~cli_runtime_ids:official_clients
      ~lanes:
        [ { Runtime_schema.owner = Option.get (Runtime_schema.exact_lane_owner_of_key (Worker.For_testing.lane_id))
          ; enabled = true
          ; steps = Own []
          ; slot_ids = slot_ids @ official_clients
          ; max_output_tokens; thinking = None
          }
        ]
      snapshot
  with
  | Ok _ -> ()
  | Error detail -> fail detail
;;

let run_eio f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env
    ~net
    ~clock
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
  @@ fun () -> f ~sw ~net ~clock
;;

let run_eio_without_context f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  f
    ~sw
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
;;

let prepare_exn entry =
  match Worker.For_testing.prepare_flow ~entry with
  | Ok prepared -> prepared
  | Error detail -> fail detail
;;

let require_executed = function
  | Worker.Executed -> ()
  | Worker.Identity_unbound_blocked ->
    fail "registered HITL exact-flow owner stopped before binding an identity"
  | Worker.Exact_rejection_blocked _ ->
    fail "registered HITL exact-flow owner hit a deterministic exact rejection"
;;

let visible_after_rename_writer path body =
  match Fs_compat.save_file_atomic path body with
  | Error reason -> failf "visible writer could not replace %s: %s" path reason
  | Ok () ->
    Error
      { Fs_compat.path
      ; stage = Fs_compat.After_rename
      ; exception_ = Failure "injected parent-directory sync failure"
      ; backtrace = Printexc.get_raw_backtrace ()
      }
;;

(* A full disk: the new bytes never reach the path. *)
let full_disk_writer path _body =
  Error
    { Fs_compat.path
    ; stage = Fs_compat.Before_rename
    ; exception_ = Unix.Unix_error (Unix.ENOSPC, "write", path)
    ; backtrace = Printexc.get_raw_backtrace ()
    }
;;

exception Judge_broke
exception Unknown_writer_failure
exception Cancel_after_request_arrived

let unknown_writer _path _body = raise Unknown_writer_failure

let exact_queue_ops
      ?bind_writer
      ?release_writer
      ?complete_writer
      ?quarantine_writer
      ?after_bind
      ()
  =
  let bind =
    Option.map
      (fun save_file_atomic_strict_staged ->
         Q.For_testing.bind_summary_exact_attempt_with_writer
           ~save_file_atomic_strict_staged)
      bind_writer
  in
  let release_before_dispatch =
    Option.map
      (fun save_file_atomic_strict_staged ->
         Q.For_testing.release_summary_exact_attempt_before_dispatch_with_writer
           ~save_file_atomic_strict_staged)
      release_writer
  in
  let complete =
    Option.map
      (fun save_file_atomic_strict_staged ->
         Q.For_testing.complete_summary_exact_attempt_with_writer
           ~save_file_atomic_strict_staged)
      complete_writer
  in
  let quarantine =
    Option.map
      (fun save_file_atomic_strict_staged ->
         Q.For_testing.quarantine_summary_exact_attempt_with_writer
           ~save_file_atomic_strict_staged)
      quarantine_writer
  in
  Worker.For_testing.make_exact_queue_ops
    ?bind
    ?release_before_dispatch
    ?complete
    ?quarantine
    ?after_bind
    ()
;;

let[@inline never] raise_injected_cancellation expected_backtrace payload =
  try raise (Eio.Cancel.Cancelled payload) with
  | Eio.Cancel.Cancelled _ as cancellation ->
    let backtrace = Printexc.get_raw_backtrace () in
    expected_backtrace := Some backtrace;
    Printexc.raise_with_backtrace cancellation backtrace
;;

let check_backtrace_starts_at_origin label expected observed =
  let expected = Printexc.raw_backtrace_to_string expected in
  let observed = Printexc.raw_backtrace_to_string observed in
  check bool label true (Astring.String.is_prefix ~affix:expected observed)
;;

(* [await_condition] polls every [await_condition_poll_interval_s] for at
   most [await_condition_poll_rounds] rounds: about one second per wait. *)
let await_condition_poll_interval_s = 0.01
let await_condition_poll_rounds = 100

let rec poll_condition ~clock ~remaining ~failure predicate =
  if predicate ()
  then ()
  else if remaining = 0
  then fail failure
  else (
    Eio.Time.sleep clock await_condition_poll_interval_s;
    poll_condition ~clock ~remaining:(remaining - 1) ~failure predicate)
;;

let await_condition ~clock ~failure predicate =
  poll_condition ~clock ~remaining:await_condition_poll_rounds ~failure predicate
;;

let select_auto_judge_mode base_path =
  match
    Masc.Keeper_gate_mode.set
      (Masc.Workspace.default_config base_path)
      ~actor:"test"
      Masc.Keeper_gate_mode.Auto_judge
  with
  | Ok _ -> ()
  | Error detail -> fail ("failed to select Auto Judge mode: " ^ detail)
;;

let test_parse_typed_judgments () =
  List.iter
    (fun (wire, expected) ->
       let summary =
         match
           Request.parse_summary
             ~generated_at:1780587600.0
             ~model_run_id:"run"
             (judgment_json wire)
         with
         | Ok summary -> summary
         | Error reason -> fail reason
       in
       check bool wire true (summary.judgment = expected))
    [ "approve", QT.Approve; "deny", QT.Deny; "require_human", QT.Require_human ]
;;

let test_invalid_judgment_fails_loud () =
  match
    Request.parse_summary
      ~generated_at:1780587600.0
      ~model_run_id:"run"
      (judgment_json "maybe")
  with
  | Ok _ -> fail "unknown judgment unexpectedly parsed"
  | Error reason ->
    check bool "unknown judgment is explicit" true
      (Astring.String.is_infix ~affix:"maybe" reason)
;;

(* The live shape, 2026-08-27: request_context.initial.history_messages[] with
   content_blocks[] carrying a Keeper's own reasoning beside what it did. *)
let context_with_thinking =
  `Assoc
    [ ( "initial"
      , `Assoc
          [ ( "history_messages"
            , `List
                [ `Assoc
                    [ "role", `String "assistant"
                    ; ( "content_blocks"
                      , `List
                          [ `Assoc
                              [ "type", `String "thinking"
                              ; "thinking", `String "I MUST STOP this immediately"
                              ]
                          ; `Assoc
                              [ "type", `String "text"; "text", `String "posting" ]
                          ] )
                    ]
                ; `Assoc
                    [ "role", `String "tool"
                    ; ( "content_blocks"
                      , `List
                          [ `Assoc
                              [ "type", `String "tool_result"
                              ; "content", `String "ok"
                              ]
                          ] )
                    ]
                ] )
          ; "user_message", `String "go"
          ] )
    ; "completed_tool_calls", `List []
    ]

let block_types bundle =
  let open Yojson.Safe.Util in
  bundle
  |> member "request_context"
  |> member "initial"
  |> member "history_messages"
  |> to_list
  |> List.concat_map (fun message ->
       match message |> member "content_blocks" with
       | `List blocks ->
         List.map (fun block -> block |> member "type" |> to_string) blocks
       | _ -> [])

let test_the_judge_is_not_shown_the_keepers_reasoning () =
  with_temp_dir "hitl-thinking" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let bundle =
    Request.capture_context_bundle
      ~entry:{ entry with request_context = Some context_with_thinking }
  in
  let open Yojson.Safe.Util in
  check (list string) "what the Keeper did survives; what it told itself does not"
    [ "text"; "tool_result" ] (block_types bundle);
  (* Reported, so a judge reading a thin bundle can tell trimming from a turn
     that never reasoned. *)
  check yojson "and the judge is told how much was cut" (`Int 1)
    (bundle |> member "thinking_blocks_omitted")

let test_a_turn_without_reasoning_reports_nothing_cut () =
  with_temp_dir "hitl-no-thinking" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let bundle = Request.capture_context_bundle ~entry in
  let open Yojson.Safe.Util in
  check yojson "nothing was cut" (`Int 0)
    (bundle |> member "thinking_blocks_omitted")

(* What the box refused reaches the judge whole, and only when
   a box ran -- so a judge can tell "nothing was tried" from "it was tried". *)
let test_the_judge_sees_what_the_box_refused () =
  with_temp_dir "hitl-observation" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let refusal : QT.observed_refusal =
    { observed_refusal_kind = QT.Setup_failed
    ; observed_status = QT.Observed_exit 127
    ; observed_stderr = "masc-exec-shim: Unix.Unix_error(Unix.ENOENT, \"chdir\", \"/w\")"
    ; observed_stderr_omitted_bytes = 0
    }
  in
  let open Yojson.Safe.Util in
  let boxed =
    Request.capture_context_bundle ~entry:{ entry with observation = Some refusal }
  in
  check yojson "the refusal travels whole"
    (QT.observed_refusal_to_yojson refusal)
    (boxed |> member "observation");
  let unboxed = Request.capture_context_bundle ~entry in
  check yojson "no box run, no field" `Null (unboxed |> member "observation")
;;

let test_a_context_of_another_shape_is_carried_through () =
  (* Guessing at the shape is how a field nobody meant to touch gets
     rewritten. A context without the one path this knows is left alone. *)
  with_temp_dir "hitl-other-shape" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let foreign = `Assoc [ "something_else", `List [ `String "kept" ] ] in
  let bundle =
    Request.capture_context_bundle
      ~entry:{ entry with request_context = Some foreign }
  in
  let open Yojson.Safe.Util in
  check yojson "carried through unchanged" foreign
    (bundle |> member "request_context")

(* Through the real knob, so the wiring is covered and not just the trimming.
   Restored afterwards: a leaked runtime param would decide the next test. *)
let thinking_blocks_key = "keeper.hitl.thinking_blocks"
let hitl_concurrency_key = "keeper.hitl.max_concurrent_per_keeper"

let with_thinking_blocks_kept n f =
  let restore () =
    ignore (Runtime_params.clear_by_key thinking_blocks_key)
  in
  (match Runtime_params.set_by_key thinking_blocks_key (`Int n) with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "could not set the knob: %s" detail);
  Fun.protect ~finally:restore f

let with_hitl_concurrency n f =
  let restore () =
    ignore (Runtime_params.clear_by_key hitl_concurrency_key)
  in
  (match Runtime_params.set_by_key hitl_concurrency_key (`Int n) with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "could not set HITL concurrency: %s" detail);
  Fun.protect ~finally:restore f

let test_the_newest_reasoning_can_be_kept () =
  (* The knob exists because the two sides pull opposite ways: the bundle is
     smaller without reasoning, and the judge's deny rationales cite the
     constraints a Keeper wrote for itself. Newest, because that is where a
     self-imposed constraint is. *)
  with_temp_dir "hitl-thinking-keep" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  with_thinking_blocks_kept 1 @@ fun () ->
  let bundle =
    Request.capture_context_bundle
      ~entry:{ entry with request_context = Some context_with_thinking }
  in
  let open Yojson.Safe.Util in
  check (list string) "the reasoning survives beside what was done"
    [ "thinking"; "text"; "tool_result" ] (block_types bundle);
  check yojson "and nothing is reported as cut" (`Int 0)
    (bundle |> member "thinking_blocks_omitted")

let test_the_budget_keeps_the_newest_not_the_first () =
  with_temp_dir "hitl-thinking-newest" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let thinking text =
    `Assoc [ "type", `String "thinking"; "thinking", `String text ]
  in
  let context =
    `Assoc
      [ ( "initial"
        , `Assoc
            [ ( "history_messages"
              , `List
                  [ `Assoc
                      [ "role", `String "assistant"
                      ; "content_blocks", `List [ thinking "old" ]
                      ]
                  ; `Assoc
                      [ "role", `String "assistant"
                      ; "content_blocks", `List [ thinking "newest" ]
                      ]
                  ] )
            ] )
      ]
  in
  with_thinking_blocks_kept 1 @@ fun () ->
  let bundle =
    Request.capture_context_bundle
      ~entry:{ entry with request_context = Some context }
  in
  let open Yojson.Safe.Util in
  let kept =
    bundle
    |> member "request_context"
    |> member "initial"
    |> member "history_messages"
    |> to_list
    |> List.concat_map (fun m ->
         match m |> member "content_blocks" with
         | `List blocks -> List.map (fun b -> b |> member "thinking" |> to_string) blocks
         | _ -> [])
  in
  check (list string) "the one it just wrote down" [ "newest" ] kept;
  check yojson "and the older one is reported as cut" (`Int 1)
    (bundle |> member "thinking_blocks_omitted")

let test_context_bundle_is_exact () =
  with_temp_dir "hitl-context" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let bundle = Request.capture_context_bundle ~entry in
  let open Yojson.Safe.Util in
  check yojson "exact input" entry.input (bundle |> member "input");
  check yojson
    "exact outer-turn context"
    (Option.get entry.request_context)
    (bundle |> member "request_context");
  check yojson "context is whole" (`Bool false) (bundle |> member "partial_context");
  check yojson "no derived classification" `Null (bundle |> member "classification")
;;

let write_registered_masc_catalog base_path =
  let config_dir = Filename.concat base_path ".masc/config" in
  Fs_compat.mkdir_p config_dir;
  Fs_compat.save_file
    (Filename.concat config_dir "repositories.toml")
    "[repository.masc]\nname = \"MASC\"\nurl = \"https://github.com/jeong-sik/masc.git\"\nlocal_path = \"workspace/yousleepwhen/masc\"\naliases = []\ndefault_branch = \"main\"\nkeepers = []\nstatus = \"Active\"\nauto_sync = false\nsync_interval = 300\ncreated_at = 1700000000\nupdated_at = 1700000000\n"
;;

let execute_gate_input ~cwd argv =
  Masc.Keeper_tool_execute_runtime.execute_gate_input
    ~stdin:None
    ~input:(`Assoc [ "argv", `List (List.map (fun value -> `String value) argv) ])
    ~cwd
    ~sandbox_profile:"docker"
    ~sandbox_target:"docker:masc-keeper-sandbox:local"
    ~ssh_endpoint:None
    ~network_mode:Keeper_types_profile_sandbox.Network_none
;;

let test_host_context_identifies_registered_clone_and_destination_state () =
  with_temp_dir "hitl-host-context" @@ fun base_path ->
  install_queue base_path;
  write_registered_masc_catalog base_path;
  let entry = pending_entry ~base_path () in
  let cwd = Filename.concat base_path ".masc/playground/docker/fixture" in
  Fs_compat.mkdir_p cwd;
  let input =
    execute_gate_input
      ~cwd
      [ "git"
      ; "clone"
      ; "--depth"
      ; "1"
      ; "https://github.com/jeong-sik/masc.git"
      ; "repos/masc"
      ]
  in
  let entry =
    { entry with
      tool_name = "tool_execute"
    ; input
    ; task_id = Some "task-636"
    ; goal_id = Some "goal-keeper-can-work"
    }
  in
  let open Yojson.Safe.Util in
  let host_context bundle = bundle |> member "host_context" in
  let catalog_match bundle =
    host_context bundle
    |> member "execution"
    |> member "repository_references"
    |> member "items"
    |> to_list
    |> List.hd
    |> member "catalog_match"
  in
  let first = Request.capture_context_bundle ~entry in
  check string "host provenance" "host_observed"
    (host_context first |> member "provenance" |> to_string);
  check string "durable task link" "task-636"
    (host_context first
     |> member "task_link"
     |> member "request"
     |> member "task_id"
     |> to_string);
  check string "durable goal link" "goal-keeper-can-work"
    (host_context first
     |> member "task_link"
     |> member "request"
     |> member "goal_id"
     |> to_string);
  check string "canonical repository id" "github.com_jeong-sik_masc"
    (host_context first
     |> member "execution"
     |> member "repository_references"
     |> member "items"
     |> to_list
     |> List.hd
     |> member "canonical_id"
     |> to_string);
  check string "catalog identity" "registered"
    (catalog_match first |> member "state" |> to_string);
  check string "catalog repository id" "masc"
    (catalog_match first |> member "repository_id" |> to_string);
  check string "resolved destination is initially absent" "absent"
    (host_context first
     |> member "execution"
     |> member "git_clone_destination"
     |> member "state"
     |> to_string);
  Fs_compat.mkdir_p (Filename.concat cwd "repos/masc");
  let after_create = Request.capture_context_bundle ~entry in
  check string "the same resolved destination is now present" "present"
    (host_context after_create
     |> member "execution"
     |> member "git_clone_destination"
     |> member "state"
     |> to_string)
;;

(* #34401: the judge was told [jeong-sik/masc] was unregistered while the
   catalog held [https://github.com/jeong-sik/masc.git], because every argv
   token was canonicalised as a remote. Only tokens written as a remote and
   gh's repo flag name a repository; paths, API endpoints and refspecs do
   not. *)
let test_host_context_reads_repositories_from_remote_syntax_and_gh_repo_flag () =
  with_temp_dir "hitl-host-context-references" @@ fun base_path ->
  install_queue base_path;
  write_registered_masc_catalog base_path;
  let cwd = Filename.concat base_path ".masc/playground/docker/fixture" in
  Fs_compat.mkdir_p cwd;
  let open Yojson.Safe.Util in
  (* One queue entry per argv: the queue deduplicates an identical
     submission and the fixture then fails to enter summary-pending twice. *)
  let references argv =
    let entry =
      { (pending_entry ~base_path ~input_tag:(String.concat " " argv) ()) with
        tool_name = "tool_execute"
      ; input = execute_gate_input ~cwd argv
      }
    in
    Request.capture_context_bundle ~entry
    |> member "host_context"
    |> member "execution"
    |> member "repository_references"
  in
  let state argv = references argv |> member "state" |> to_string in
  let single argv =
    match references argv |> member "items" |> to_list with
    | [ item ] -> item
    | items -> Alcotest.failf "expected one reference, got %d" (List.length items)
  in
  let gh_edit =
    single
      [ "gh"; "pr"; "edit"; "34378"; "-R"; "jeong-sik/masc"; "--add-assignee"; "jeong-sik" ]
  in
  check string "gh -R shorthand canonicalises on github.com" "github.com_jeong-sik_masc"
    (gh_edit |> member "canonical_id" |> to_string);
  check string "gh -R shorthand matches the catalog" "registered"
    (gh_edit |> member "catalog_match" |> member "state" |> to_string);
  check string "the reference is the flag value as written" "jeong-sik/masc"
    (gh_edit |> member "raw" |> to_string);
  check int "the reference indexes the flag value" 5
    (gh_edit |> member "argument_index" |> to_int);
  check string "gh --repo=HOST/OWNER/REPO keeps its host" "ghe.example.com_team_repo"
    (single [ "gh"; "pr"; "view"; "1"; "--repo=ghe.example.com/team/repo" ]
     |> member "canonical_id"
     |> to_string);
  check string "attached -Rowner/repo is the same flag" "github.com_jeong-sik_masc"
    (single [ "gh"; "issue"; "list"; "-Rjeong-sik/masc" ] |> member "canonical_id" |> to_string);
  check string "an attached scp remote reports the value without its -R prefix"
    "git@github.com:jeong-sik/masc.git"
    (single [ "gh"; "pr"; "list"; "-Rgit@github.com:jeong-sik/masc.git" ]
     |> member "raw"
     |> to_string);
  let repo_clone = single [ "gh"; "repo"; "clone"; "jeong-sik/masc"; "repos/masc" ] in
  check string "gh repo clone names its repository positionally" "registered"
    (repo_clone |> member "catalog_match" |> member "state" |> to_string);
  check int "the positional is the token after the verb" 3
    (repo_clone |> member "argument_index" |> to_int);
  check string "a full URL handed to --repo is one reference" "registered"
    (single [ "gh"; "pr"; "view"; "1"; "--repo"; "https://github.com/jeong-sik/masc" ]
     |> member "catalog_match"
     |> member "state"
     |> to_string);
  check string "an scp remote is a reference" "registered"
    (single [ "git"; "remote"; "add"; "origin"; "git@github.com:jeong-sik/masc.git" ]
     |> member "catalog_match"
     |> member "state"
     |> to_string);
  check string "an API endpoint path is not a repository" "no_references"
    (state [ "gh"; "api"; "-X"; "PUT"; "repos/jeong-sik/masc/pulls/34356/update-branch" ]);
  check string "a -C path and a refspec are not repositories" "no_references"
    (state
       [ "git"; "-C"; "tmp/pr34356"; "-c"; "credential.helper=!gh auth git-credential"
       ; "push"; "origin"; "work34378:fix/the-compose-footer" ]);
  check string "owner/repo outside gh's repo flag is not a repository" "no_references"
    (state [ "echo"; "jeong-sik/masc" ])
;;

let test_host_context_reports_a_missing_durable_task_link () =
  run_eio @@ fun ~sw:_ ~net:_ ~clock:_ ->
  with_temp_dir "hitl-host-task-link" @@ fun base_path ->
  install_queue base_path;
  let config = Masc.Workspace.default_config base_path in
  ignore (Masc.Workspace.init config ~agent_name:(Some "fixture-keeper"));
  Fun.protect
    ~finally:(fun () -> ignore (Masc.Workspace.reset config))
    (fun () ->
       ignore
         (Masc.Workspace.add_task
            config
            ~title:"Context task"
            ~priority:1
            ~description:"");
       ignore
         (Masc.Workspace.claim_task_r
            config
            ~agent_name:"fixture-keeper"
            ~task_id:"task-001" ());
       let entry = pending_entry ~base_path ~keeper_name:"fixture-keeper" () in
       let open Yojson.Safe.Util in
       let task_link =
         Request.capture_context_bundle ~entry
         |> member "host_context"
         |> member "task_link"
       in
       check string "request/backlog disagreement is explicit" "request_link_missing"
         (task_link |> member "state" |> to_string);
       check (list string) "the authoritative active task is still visible"
         [ "task-001" ]
         (task_link |> member "active_task_ids" |> to_list |> List.map to_string))
;;

let test_missing_context_is_reported_as_partial () =
  with_temp_dir "hitl-missing-context" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let bundle =
    Request.capture_context_bundle
      ~entry:{ entry with request_context = None }
  in
  let open Yojson.Safe.Util in
  check yojson "context is partial" (`Bool true) (bundle |> member "partial_context");
  check yojson "no fabricated context" `Null (bundle |> member "request_context");
  check yojson "request identity survives" entry.input (bundle |> member "input");
  check yojson
    "keeper identity survives"
    (`String entry.keeper_name)
    (bundle |> member "keeper_name");
  check yojson
    "tool identity survives"
    (`String entry.tool_name)
    (bundle |> member "tool_name")
;;

let test_missing_context_does_not_change_flow_admission () =
  with_temp_dir "hitl-context-admission" @@ fun base_path ->
  install_queue base_path;
  let entry = pending_entry ~base_path () in
  let outcome candidate =
    match Worker.For_testing.prepare_flow ~entry:candidate with
    | Ok _ -> Ok ()
    | Error detail -> Error detail
  in
  check
    (result unit string)
    "outer-turn context presence does not decide admission"
    (outcome entry)
    (outcome { entry with request_context = None })
;;

let test_schema_is_closed_nonhierarchical_contract () =
  let open Yojson.Safe.Util in
  let schema = Schema.hitl_context_summary_schema in
  let required = schema |> member "required" |> to_list |> List.map to_string in
  check
    (list string)
    "required fields"
    [ "context_summary"; "key_questions"; "judgment"; "rationale" ]
    required;
  check bool "additional properties disabled" false
    (schema |> member "additionalProperties" |> to_bool)
;;

(* The HITL judge's flow waits for a permit as a [Standard] request: an
   interactive turn that queues after it takes the freed permit first, and
   background work that queued before it still waits for it. The queue order
   is background, judge, interactive; the grant order must be interactive,
   judge, background. Each of the two other requests, once it holds the
   permit, reads how many requests the server has received: the interactive
   one sees none, the background one sees the judge's. A judge queued as
   [Priority] would let the interactive turn see one; a judge queued as
   [Background] would let the background work see none. *)
let test_hitl_flow_takes_a_freed_permit_between_an_interactive_turn_and_background_work () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-priority-admission" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       let api_key = "hitl-priority-admission" in
       let binding =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~provider_id:"deepseek"
           ~model_id:"deepseek-v4-pro"
           ~base_url:server.base_url
           ~api_key
           ~request_path:"/chat/completions"
           ~max_concurrent_requests:1
           ~admission_priority_run_limit:3
           ()
       in
       let snapshot =
         match
           EO.load_resolver_snapshot
             ~catalog:
               (EO.Embedded_with_targets
                  [ { EO.target_ref = "hitl-priority"
                    ; binding
                    ; credential = EO.Credential_resolved (Llm_provider.Secret.of_string api_key)
                    ; body_timeout_s = Some F.fixture_post_body_timeout_seconds
                    ; model_declaration = EO.No_model_declaration
                    }
                  ])
             ()
         with
         | Ok snapshot -> snapshot
         | Error _ -> fail "the bound HITL target should load"
       in
       publish_lane [ "hitl-priority" ] snapshot;
       let prepared = prepare_exn (pending_entry ~base_path ()) in
       let queued_as admission_class =
         { binding with Llm_provider.Provider_config.admission_class }
       in
       let occupied, occupied_resolver = Eio.Promise.create () in
       let release, release_resolver = Eio.Promise.create () in
       let seen_by_interactive = ref None in
       let seen_by_background = ref None in
       let run_and_count admission_class seen =
         Llm_provider.Provider_admission.with_admission
           ~config:(queued_as admission_class)
           (fun () -> seen := Some (List.length (F.request_bodies server)))
       in
       (* Steps on the permit queue itself, so the arrival order does not
          depend on how fast the machine runs the fibers. *)
       let await_queued count =
         let deadline = Eio.Time.now clock +. F.fixture_wait_seconds in
         let rec loop () =
           match Llm_provider.Provider_admission.snapshot_for ~config:binding with
           | Some snapshot when snapshot.queue_length >= count -> ()
           | Some _ | None ->
             if Eio.Time.now clock > deadline
             then failf "%d requests never queued for the permit" count
             else (
               Eio.Time.sleep clock 0.001;
               loop ())
         in
         loop ()
       in
       Eio.Fiber.all
         [ (fun () ->
             Llm_provider.Provider_admission.with_admission ~config:binding (fun () ->
               Eio.Promise.resolve occupied_resolver ();
               Eio.Promise.await release))
         ; (fun () ->
             Eio.Promise.await occupied;
             run_and_count Llm_provider.Admission_class.Background seen_by_background)
         ; (fun () ->
             Eio.Promise.await occupied;
             await_queued 1;
             Worker.For_testing.execute_prepared_flow
               ~net
               ~clock
               ~on_summary:(fun _ -> ())
               prepared
             |> require_executed)
         ; (fun () ->
             Eio.Promise.await occupied;
             await_queued 2;
             run_and_count Llm_provider.Admission_class.Priority seen_by_interactive)
         ; (fun () ->
             Eio.Promise.await occupied;
             await_queued 3;
             Eio.Promise.resolve release_resolver ())
         ];
       check (option int) "the interactive turn ran before the judge sent its request"
         (Some 0) !seen_by_interactive;
       check (option int) "the judge's request was sent before the background work ran"
         (Some 1) !seen_by_background;
       check int "the judge sent one request" 1 (List.length (F.request_bodies server)))
;;

let test_json_syntax_request_is_prompt_only_and_carries_canonical_domain_schema () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-json-syntax-contract" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-json-syntax-contract" ]
         (F.resolver_snapshot
            ~supports_response_format_json:false
            ~supports_structured_output:false
            ~source:"hitl-json-syntax-contract"
            [ { id = "hitl-json-syntax-contract"; base_url = server.base_url } ]);
       let entry = pending_entry ~base_path () in
       let original =
         match Original.prepare ~entry with
         | Ok original -> original
         | Error detail -> fail detail
       in
       (* The sink is what carries the branch to the run registry. Running the
          real flow inside one proves the worker's own [record_outcome] calls
          reach it -- a direct call to the codec would not. *)
       let observed_branch = ref None in
       Worker.For_testing.with_outcome_sink observed_branch (fun () ->
         Worker.For_testing.execute_prepared_flow
           ~net
           ~clock
           ~on_summary:(fun _ -> ())
           (prepare_exn entry)
         |> require_executed);
       check bool
         "the flow recorded which branch it took"
         true
         (!observed_branch <> None);
       let request_body =
         match F.request_bodies server with
         | [ body ] -> Yojson.Safe.from_string body
         | bodies ->
           failf "expected one prompt-only request, got %d" (List.length bodies)
       in
       let open Yojson.Safe.Util in
       (match request_body with
        | `Assoc fields ->
          check
            bool
            "JSON syntax request has no provider response_format"
            false
            (List.mem_assoc "response_format" fields)
        | _ -> fail "prompt-only request body is not an object");
       let message_texts =
         request_body
         |> member "messages"
         |> to_list
         |> List.map (fun message -> message |> member "content" |> to_string)
       in
       check (list string)
         "HTTP request preserves original bytes plus the Core schema contract"
         (original_message_texts original @ [ judge_schema_instruction () ])
         message_texts;
       let message_text = String.concat "\n" message_texts in
       List.iter
         (fun field ->
            check bool
              ("request contains canonical field " ^ field)
              true
              (Astring.String.is_infix ~affix:field message_text))
         [ "context_summary"; "key_questions"; "judgment"; "rationale" ];
       check bool
         "request contains closed-schema constraint"
         true
         (Astring.String.is_infix
            ~affix:{|"additionalProperties":false|}
            message_text))
;;

let test_flow_order_completion_and_replay () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-flow" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let first =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       let second =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "deny")))
       in
       let fixtures : F.target_fixture list =
         [ { id = "hitl-first"; base_url = first.base_url }
         ; { id = "hitl-second"; base_url = second.base_url }
         ]
       in
       let snapshot =
         F.resolver_snapshot ~source:"hitl-flow-order" fixtures
       in
       publish_lane [ "hitl-first"; "hitl-second" ] snapshot;
       let entry = pending_entry ~base_path () in
       let prepared = prepare_exn entry in
       check
         (list string)
         "immutable slot order"
         [ "hitl-first"; "hitl-second" ]
         (Worker.For_testing.slot_ids prepared);
       check int "preparing sends nothing" 0 (F.post_count first);
       let delivered = ref None in
       Worker.For_testing.execute_prepared_flow
         ~net
         ~clock
         ~on_summary:(fun summary -> delivered := Some summary)
         prepared
       |> require_executed;
       check int "first candidate posted once" 1 (F.post_count first);
       check int "second candidate not used" 0 (F.post_count second);
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
        | Some
            { exact_attempt =
                QT.Exact_bound
                  { slot_id = "hitl-first"; status = QT.Exact_completed; _ }
            ; summary_status = QT.Summary_available _
            ; _
            } ->
          ()
        | _ -> fail "successful flow did not durably complete its exact binding");
       check bool "validated summary delivered" true (Option.is_some !delivered);
       (* Each slot is its own flow (RFC exact-lane-walks-one-slot-list Q9),
          so a second walk of the same request starts afresh and the durable
          queue refuses its bind: the summary is no longer pending. *)
       (match
          Worker.For_testing.execute_prepared_flow
            ~net
            ~clock
            ~on_summary:(fun _ -> fail "replay delivered a second summary")
            prepared
        with
        | Worker.Exact_rejection_blocked
            (Masc.Keeper_approval_queue_result.Exact_attempt_summary_not_pending id) ->
          check string "the refusal names the judged approval" entry.id id
        | Worker.Exact_rejection_blocked _ | Worker.Executed | Worker.Identity_unbound_blocked ->
          fail "a replayed walk must be refused at its bind");
       check int "replay made no second POST" 1 (F.post_count first))
;;

let test_predispatch_failure_advances_only_to_agent_core_successor () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-flow-failover" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let successor =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "require_human")))
       in
       let fixtures : F.target_fixture list =
         [ { id = "hitl-unreachable"; base_url = "http://127.0.0.1:1" }
         ; { id = "hitl-successor"; base_url = successor.base_url }
         ]
       in
       publish_lane
         [ "hitl-unreachable"; "hitl-successor" ]
         (F.resolver_snapshot ~source:"hitl-flow-failover" fixtures);
       let entry = pending_entry ~base_path () in
       let prepared = prepare_exn entry in
       let transitions = ref [] in
       let bind ~id ~input_hash ~sequence ~slot_id ~call_id ~plan_fingerprint
             ~request_body_sha256 =
         transitions := !transitions @ [ "bind " ^ slot_id ];
         Q.bind_summary_exact_attempt ~id ~input_hash ~sequence ~slot_id ~call_id
           ~plan_fingerprint ~request_body_sha256
       in
       let release_before_dispatch ~id ~input_hash ~sequence ~slot_id ~call_id
             ~plan_fingerprint ~request_body_sha256 =
         transitions := !transitions @ [ "release " ^ slot_id ];
         Q.release_summary_exact_attempt_before_dispatch ~id ~input_hash ~sequence
           ~slot_id ~call_id ~plan_fingerprint ~request_body_sha256
       in
       let capture = Masc.Exact_lane_slot_capture.create () in
       Masc.Exact_lane_slot_capture.with_capture capture (fun () ->
         Worker.For_testing.execute_prepared_flow_with_queue_ops
           ~queue_ops:(Worker.For_testing.make_exact_queue_ops ~bind ~release_before_dispatch ())
           ~net
           ~clock
           ~on_summary:(fun _ -> ())
           prepared)
       |> require_executed;
       check int "the next slot posted once" 1 (F.post_count successor);
       check
         (list string)
         "the failed slot is released before the next slot binds"
         [ "bind hitl-unreachable"; "release hitl-unreachable"; "bind hitl-successor" ]
         !transitions;
       (match Masc.Exact_lane_slot_capture.observations capture with
        | Some
            [ ({ slot_id = "hitl-unreachable"
               ; outcome = Masc.Exact_lane_slot_observation.Execution_failed failure
               ; _
               } : Masc.Exact_lane_slot_observation.t)
            ; { slot_id = "hitl-successor"
              ; outcome = Masc.Exact_lane_slot_observation.Accepted
              ; _
              }
            ] ->
          check bool
            "the failed slot keeps its typed transport failure"
            true
            (Masc.Keeper_exact_walk_failure.of_api_observation failure)
              .non_capacity_execution_failure
        | Some (_ : Masc.Exact_lane_slot_observation.t list) | None ->
          fail
            "the walk must record the failed slot as an execution failure, then \
             the successor's answer");
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { slot_id = "hitl-successor"; status = QT.Exact_completed; _ }
           ; _
           } ->
         ()
       | _ -> fail "pre-dispatch failover did not complete the predetermined successor")
;;

let test_cancellation_between_candidates_terminalizes_released_identity () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-between-candidate-cancellation" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let successor =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       let fixtures : F.target_fixture list =
         [ { id = "hitl-cancel-between-unreachable"
           ; base_url = "http://127.0.0.1:1"
           }
         ; { id = "hitl-cancel-between-successor"
           ; base_url = successor.base_url
           }
         ]
       in
       publish_lane
         [ "hitl-cancel-between-unreachable"
         ; "hitl-cancel-between-successor"
         ]
         (F.resolver_snapshot
            ~source:"hitl-between-candidate-cancellation"
            fixtures);
       let entry = pending_entry ~base_path () in
       let bind_calls = ref 0 in
       let expected_backtrace = ref None in
       let payload =
         Failure "injected cancellation before successor bind"
       in
       let bind_writer path body =
         incr bind_calls;
         if !bind_calls = 2
         then raise_injected_cancellation expected_backtrace payload
         else Fs_compat.save_file_atomic_strict_staged path body
       in
       let observed_payload =
         match
           Worker.For_testing.execute_prepared_flow_with_queue_ops
             ~queue_ops:(exact_queue_ops ~bind_writer ())
             ~net
             ~clock
             ~on_summary:(fun _ ->
               fail "between-candidate cancellation delivered a summary")
             (prepare_exn entry)
         with
         | exception Eio.Cancel.Cancelled observed -> observed
         | Worker.Executed
         | Worker.Identity_unbound_blocked
         | Worker.Exact_rejection_blocked _ ->
           fail "between-candidate cancellation did not leave the flow"
       in
       check bool
         "between-candidate cancellation payload is preserved"
         true
         (observed_payload == payload);
       check int "successor bind was attempted exactly once" 2 !bind_calls;
       check int "cancelled successor made no POST" 0 (F.post_count successor);
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { slot_id = "hitl-cancel-between-unreachable"
                 ; status = QT.Exact_quarantined QT.Exact_cancellation
                 ; _
                 }
           ; summary_attempt_disposition = QT.Summary_attempt_settled
           ; _
           } ->
         ()
       | _ ->
         fail
           "between-candidate cancellation lost or misclassified the released identity")
;;

let prompt_only_snapshot base_url =
  let contents =
    Printf.sprintf
      "[[providers]]\n\
       capabilities_base = \"models_only\"\n\
       id = \"hitl-incapable-provider\"\n\
       kind = \"openai_compat\"\n\
       base_url = %S\n\
       request_path = \"/v1/chat/completions\"\n\
       auth = \"none\"\n\n\
       [[models]]\n\
       model_id = \"hitl-incapable-model\"\n\
       provider_name = \"hitl-incapable-provider\"\n\
       max_context_tokens = 8192\n\
       max_output_tokens = 1024\n\
       supports_response_format_json = false\n\
       supports_structured_output = false\n\n\
       [[targets]]\n\
       id = \"hitl-incapable\"\n\
       provider_ref = \"hitl-incapable-provider\"\n\
       model_id = \"hitl-incapable-model\"\n\
       connect_timeout_s = 30.0\n\
       body_timeout_s = %.6g\n"
      base_url
      F.fixture_post_body_timeout_seconds
  in

  match
    EO.load_resolver_snapshot
      ~catalog:(EO.Full_replacement { source = "hitl-incapable"; contents })
      ()
  with
  | Ok snapshot -> snapshot
  | Error _ -> fail "incapable resolver snapshot did not load"
;;

let test_json_syntax_candidate_is_admitted_without_structured_capability () =
  run_eio @@ fun ~sw:_ ~net ~clock ->
  with_temp_dir "hitl-prompt-only" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       publish_lane
         [ "hitl-incapable" ]
         (prompt_only_snapshot "http://127.0.0.1:1");
       let entry = pending_entry ~base_path () in
       let prepared = prepare_exn entry in
       check
         (list string)
         "prompt-only topology remains frozen"
         [ "hitl-incapable" ]
         (Worker.For_testing.slot_ids prepared);
       (match
          Worker.For_testing.execute_prepared_flow
            ~net
            ~clock
            ~on_summary:(fun _ -> fail "prompt-only candidate delivered a summary")
            prepared
        with
        | Worker.Executed -> ()
        | Worker.Identity_unbound_blocked ->
          fail "prompt-only candidate lost its exact-attempt identity"
        | Worker.Exact_rejection_blocked _ ->
          fail "prompt-only candidate was rejected before its attempt ran");
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { slot_id
                 ; status = QT.Exact_quarantined QT.Exact_flow_execution_failed
                 ; _
                 }
           ; summary_status = QT.Summary_failed _
           ; summary_attempt_disposition = QT.Summary_attempt_settled
           ; _
           } ->
         check string "execution bound the admitted candidate" "hitl-incapable" slot_id
       | _ -> fail "prompt-only execution did not settle its failed exact attempt")
;;

let test_visible_bind_blocks_dispatch () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-visible-bind" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-visible-bind" ]
         (F.resolver_snapshot
            ~source:"hitl-visible-bind"
            [ { id = "hitl-visible-bind"; base_url = server.base_url } ]);
       let entry = pending_entry ~base_path () in
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:
           (exact_queue_ops ~bind_writer:visible_after_rename_writer ())
         ~net
         ~clock
         ~on_summary:(fun _ -> fail "unconfirmed bind delivered a summary")
         (prepare_exn entry)
       |> require_executed;
       check int "unconfirmed bind forbids POST" 0 (F.post_count server);
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { status =
                     QT.Exact_quarantined QT.Exact_terminal_persistence_failure
                 ; _
                 }
           ; _
           } ->
         ()
       | _ -> fail "unconfirmed bind was not terminally quarantined")
;;

let test_visible_advance_blocks_successor () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-visible-advance" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let successor =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       let fixtures : F.target_fixture list =
         [ { id = "hitl-advance-unreachable"; base_url = "http://127.0.0.1:1" }
         ; { id = "hitl-advance-successor"; base_url = successor.base_url }
         ]
       in
       publish_lane
         [ "hitl-advance-unreachable"; "hitl-advance-successor" ]
         (F.resolver_snapshot ~source:"hitl-visible-advance" fixtures);
       let entry = pending_entry ~base_path () in
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:
           (exact_queue_ops ~release_writer:visible_after_rename_writer ())
         ~net
         ~clock
         ~on_summary:(fun _ -> fail "unconfirmed release advanced the flow")
         (prepare_exn entry)
       |> require_executed;
       check int "unconfirmed release forbids successor POST" 0 (F.post_count successor);
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { status =
                     QT.Exact_quarantined QT.Exact_terminal_persistence_failure
                 ; _
                 }
           ; _
           } ->
         ()
       | _ -> fail "unconfirmed release was not terminally quarantined")
;;

let test_visible_completion_blocks_gate_delivery () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-visible-completion" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-visible-completion" ]
         (F.resolver_snapshot
            ~source:"hitl-visible-completion"
            [ { id = "hitl-visible-completion"; base_url = server.base_url } ]);
       select_auto_judge_mode base_path;
       let entry = pending_entry ~base_path () in
       let successor = pending_entry ~input_tag:"successor" ~base_path () in
       let delivered = ref false in
       (match
          Worker.For_testing.execute_prepared_flow_with_queue_ops
            ~queue_ops:
              (exact_queue_ops ~complete_writer:visible_after_rename_writer ())
            ~net
            ~clock
            ~on_summary:(fun _ -> delivered := true)
            (prepare_exn entry)
          |> require_executed
        with
        | exception Worker.Exact_terminalization_persistence_failed _ -> ()
        | () -> fail "visible completion did not signal persistence uncertainty");
       check int "provider completed once" 1 (F.post_count server);
       check bool "unconfirmed completion forbids Gate delivery" false !delivered;
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound { status = QT.Exact_completed; _ }
           ; summary_status = QT.Summary_available _
           ; _
           } ->
         ()
       | _ -> fail "visible completion did not retain recoverable completed state");
       install_queue base_path;
       let recovery = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "restart finalizes only the uncertain oldest entry"
         [ entry.id ]
         recovery.finalized_ids;
       check
         (list string)
         "restart does not cross the finalization barrier"
         []
         recovery.started_ids;
       check int "restart did not dispatch successor" 1 (F.post_count server);
       (match Q.For_testing.get_pending_entry_unchecked ~id:successor.id with
        | Some
            { exact_attempt = QT.Exact_unbound
            ; summary_status = QT.Summary_pending
            ; _
            } ->
          ()
        | _ -> fail "restart skipped the oldest finalization barrier"))
;;

let test_completion_identity_conflict_stays_deterministic () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-completion-identity-conflict" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-completion-identity-conflict" ]
         (F.resolver_snapshot
            ~source:"hitl-completion-identity-conflict"
            [ { id = "hitl-completion-identity-conflict"
              ; base_url = server.base_url
              }
            ]);
       let entry = pending_entry ~base_path () in
       let replacement_call_id = "replacement-call" in
       let replace_bound_identity () =
         match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
         | Some { exact_attempt = QT.Exact_bound binding; _ } ->
           let transition_exn operation = function
             | Ok { Masc.Keeper_approval_queue_result.write_outcome = Masc.Keeper_approval_queue_result.Fsync_completed; _ } -> ()
             | Ok { Masc.Keeper_approval_queue_result.write_outcome = Masc.Keeper_approval_queue_result.Visible_sync_unconfirmed detail; _ } ->
               failf "%s was not durable: %s" operation detail
             | Error error ->
               failf
                 "%s failed: %s"
                 operation
                 (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error)
           in
           Q.release_summary_exact_attempt_before_dispatch
             ~id:entry.id
             ~input_hash:entry.input_hash
             ~sequence:entry.sequence
             ~slot_id:binding.slot_id
             ~call_id:binding.call_id
             ~plan_fingerprint:binding.plan_fingerprint
             ~request_body_sha256:binding.request_body_sha256
           |> transition_exn "release original identity";
           Q.bind_summary_exact_attempt
             ~id:entry.id
             ~input_hash:entry.input_hash
             ~sequence:entry.sequence
             ~slot_id:"replacement-slot"
             ~call_id:replacement_call_id
             ~plan_fingerprint:(String.make 64 'a')
             ~request_body_sha256:(String.make 64 'b')
           |> transition_exn "bind replacement identity"
         | Some { exact_attempt = QT.Exact_unbound; _ } ->
           fail "after_bind observed an unbound exact attempt"
         | None -> fail "after_bind lost the pending approval"
       in
       let delivered = ref false in
       (match
          Worker.For_testing.execute_prepared_flow_with_queue_ops
            ~queue_ops:
              (exact_queue_ops ~after_bind:replace_bound_identity ())
            ~net
            ~clock
            ~on_summary:(fun _ -> delivered := true)
            (prepare_exn entry)
        with
        | Worker.Exact_rejection_blocked
            (Masc.Keeper_approval_queue_result.Exact_attempt_identity_conflict binding) ->
          check string
            "typed replacement identity survives"
            replacement_call_id
            binding.call_id
        | Worker.Exact_rejection_blocked rejection ->
          failf
            "wrong deterministic rejection: %s"
            (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string
               (Masc.Keeper_approval_queue_result.Exact_attempt_rejected rejection))
        | Worker.Executed ->
          fail "deterministic completion conflict reported success"
        | Worker.Identity_unbound_blocked ->
          fail "deterministic completion conflict lost its bound identity");
       check bool "rejected completion delivered no summary" false !delivered;
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound { call_id; status = QT.Exact_dispatch_uncertain; _ }
           ; summary_status = QT.Summary_pending
           ; summary_attempt_disposition = QT.Summary_attempt_in_flight
           ; _
           } ->
         check string
           "deterministic conflict retained replacement identity"
           replacement_call_id
           call_id
       | _ ->
         fail "deterministic completion conflict mutated durable uncertainty state")
;;

let test_flow_execution_failure_quarantines_and_allows_successor () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-flow-failure" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let failed = F.start_server ~sw ~net ~clock F.Abort_after_request in
       let fixtures : F.target_fixture list =
         [ { id = "hitl-flow-failed"; base_url = failed.base_url } ]
       in
       publish_lane
         [ "hitl-flow-failed" ]
         (F.resolver_snapshot ~source:"hitl-flow-failure" fixtures);
       select_auto_judge_mode base_path;
       let entry = pending_entry ~input_tag:"failed" ~base_path () in
       let successor = pending_entry ~input_tag:"successor" ~base_path () in
       Worker.For_testing.execute_prepared_flow
         ~net
         ~clock
         ~on_summary:(fun _ -> fail "flow execution failure delivered a summary")
         (prepare_exn entry)
       |> require_executed;
       check int "failed candidate dispatched once" 1 (F.post_count failed);
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
        | Some
            { input_hash
            ; sequence
            ; summary_status = QT.Summary_failed { reason }
            ; exact_attempt =
                QT.Exact_bound
                  { slot_id
                  ; call_id
                  ; plan_fingerprint
                  ; request_body_sha256
                  ; status = QT.Exact_quarantined QT.Exact_flow_execution_failed
                  ; _
                  }
            ; _
            } ->
          check
            string
            "terminal summary reason"
            "Auto Judge exact attempt quarantined: flow_execution_failed"
            reason;
          check string "quarantine input identity" entry.input_hash input_hash;
          check int "quarantine sequence identity" entry.sequence sequence;
          check string "quarantine opaque slot identity" "hitl-flow-failed" slot_id;
          check bool "quarantine call identity" true (String.length call_id > 0);
          check bool
            "quarantine plan identity"
            true
            (String.length plan_fingerprint > 0);
          check bool
            "quarantine request identity"
            true
            (String.length request_body_sha256 > 0)
        | _ -> fail "flow execution failure was not terminally quarantined");
       let successor_server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-flow-successor" ]
         (F.resolver_snapshot
            ~source:"hitl-flow-successor"
            [ { id = "hitl-flow-successor"
              ; base_url = successor_server.base_url
              }
            ]);
       let resumed = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "quarantined entry does not stall a later owner entry"
         [ successor.id ]
         resumed.started_ids;
       F.await_first_request successor_server;
       check int "failed entry dispatched once" 1 (F.post_count failed);
       check int
         "successor dispatches once"
         1
         (F.post_count successor_server))
;;


let test_manual_resolution_race_is_conclusive () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-manual-resolution-race" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let in_flight_entry : QT.pending_approval option ref = ref None in
       let server =
         F.start_server
           ~on_request_before_reply:(fun () ->
             match !in_flight_entry with
             | None -> fail "manual resolution raced before entry publication"
             | Some entry ->
               (match
                  Q.resolve_with_policy
                    ~base_path
                    ~id:entry.id
                    ~decision:(QT.Decision.Reject "manual operator resolution")
                    ~source:QT.Human_operator
                    ()
                with
                | Ok _ -> ()
                | Error error -> fail (Q.resolve_error_to_string error)))
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-manual-resolution-race" ]
         (F.resolver_snapshot
            ~source:"hitl-manual-resolution-race"
            [ { id = "hitl-manual-resolution-race"; base_url = server.base_url } ]);
       let entry = pending_entry ~base_path () in
       in_flight_entry := Some entry;
       let delivered = ref false in
       let finish_outcome = ref None in
       (match
          Worker.For_testing.spawn_with_queue_ops
            ~queue_ops:(exact_queue_ops ())
            ~sw
            ~entry
            ~on_summary:(fun _ -> delivered := true)
            ~on_finish:(fun outcome -> finish_outcome := Some outcome)
            ()
        with
        | Ok Worker.Worker_forked -> ()
        | Error detail -> fail detail);
       await_condition
         ~clock
         ~failure:"manual resolution race did not finish"
         (fun () -> Option.is_some !finish_outcome);
       check int "in-flight request dispatched exactly once" 1 (F.post_count server);
       check bool "late Auto Judge summary was not delivered" false !delivered;
       check bool
         "manual resolution is conclusive for owner cleanup"
         true
         (match !finish_outcome with
           | Some Worker.Conclusive_terminalization -> true
           | Some Worker.Terminalization_persistence_uncertain
           | Some Worker.Terminalization_identity_unbound
           | Some Worker.Terminalization_rejected
           | None -> false);
       check bool
         "manually resolved source left pending queue"
         true
         (Option.is_none (Q.For_testing.get_pending_entry_unchecked ~id:entry.id)))
;;

let test_cancellation_after_dispatch_is_terminal () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-cancellation" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Delay_then_reply
              (60.0, F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-cancelled" ]
         (F.resolver_snapshot
            ~source:"hitl-cancellation"
            [ { id = "hitl-cancelled"; base_url = server.base_url } ]);
       let entry = pending_entry ~base_path () in
       (match
          Eio.Fiber.first
            (fun () ->
               Worker.For_testing.execute_prepared_flow
                 ~net
                 ~clock
                 ~on_summary:(fun _ -> fail "cancelled flow delivered a summary")
                 (prepare_exn entry)
               |> require_executed)
            (fun () ->
               F.await_first_request server;
               raise Cancel_after_request_arrived)
        with
        | exception Cancel_after_request_arrived -> ()
        | () -> fail "cancellation trigger did not win");
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
        | Some
            { exact_attempt =
                QT.Exact_bound
                  { status = QT.Exact_quarantined QT.Exact_cancellation; _ }
            ; _
            } ->
          ()
        | _ -> fail "post-dispatch cancellation was not terminally quarantined");
       (* Boot recovery leaves this row alone. A cancelled judgment reached
          no verdict and nothing re-runs one: [reserve_summary_attempt_retry]
          has no arm for a bound quarantined row. The row stays pending and
          an operator decides it. *)
       install_queue base_path;
       let recovery = Gate.resume_persisted_auto_judges ~base_path in
       check int "boot recovery does not request the cancelled row" 0 recovery.requested;
       check (list string) "and starts no worker for it" [] recovery.started_ids;
       check bool
         "nor reports it skipped"
         false
         (List.mem entry.id recovery.skipped_ids);
       check int "and records no failure" 0 (List.length recovery.failures))
;;

let test_spawn_preserves_cancellation_origin_backtrace () =
  let previous_backtrace_status = Printexc.backtrace_status () in
  Fun.protect
    ~finally:(fun () -> Printexc.record_backtrace previous_backtrace_status)
    (fun () ->
       Printexc.record_backtrace true;
       run_eio @@ fun ~sw ~net ~clock ->
       with_temp_dir "hitl-cancellation-backtrace" @@ fun base_path ->
       Fun.protect
         ~finally:Q.For_testing.reset_runtime_state
         (fun () ->
            install_queue base_path;
            Prompt_registry.set_markdown_dir
              (Masc_test_deps.source_path "config/prompts");
            let server =
              F.start_server
                ~sw
                ~net
                ~clock
                (F.Reply (F.openai_response (judgment_json "approve")))
            in
            publish_lane
              [ "hitl-cancellation-backtrace" ]
              (F.resolver_snapshot
                 ~source:"hitl-cancellation-backtrace"
                 [ { id = "hitl-cancellation-backtrace"
                   ; base_url = server.base_url
                   }
                 ]);
            let entry = pending_entry ~base_path () in
            let expected_backtrace = ref None in
            let finish_outcome = ref None in
            let payload = Failure "injected HITL cancellation origin" in
            let bind_writer _path _body =
              raise_injected_cancellation expected_backtrace payload
            in
            let observed_payload, observed_backtrace =
              match
                Eio.Switch.run
                @@ fun worker_sw ->
                match
                  Worker.For_testing.spawn_with_queue_ops
                    ~queue_ops:(exact_queue_ops ~bind_writer ())
                    ~sw:worker_sw
                    ~entry
                    ~on_summary:(fun _ ->
                      fail "cancelled worker delivered a summary")
                    ~on_finish:(fun outcome -> finish_outcome := Some outcome)
                    ()
                with
                | Ok Worker.Worker_forked -> ()
                | Error detail -> fail detail
              with
              | exception Eio.Cancel.Cancelled observed_payload ->
                observed_payload, Printexc.get_raw_backtrace ()
              | () -> fail "injected cancellation did not leave the worker"
            in
            check bool
              "cancellation payload identity is preserved"
              true
              (observed_payload == payload);
            let expected_backtrace =
              match !expected_backtrace with
              | Some backtrace -> backtrace
              | None -> fail "injected cancellation origin was not captured"
            in
            check_backtrace_starts_at_origin
              "cancellation origin raw backtrace is preserved"
              expected_backtrace
              observed_backtrace;
            check bool
              "pre-bind cancellation reports identity-unbound"
               true
               (match !finish_outcome with
                | Some Worker.Terminalization_identity_unbound -> true
                | Some Worker.Conclusive_terminalization
                | Some Worker.Terminalization_persistence_uncertain
                | Some Worker.Terminalization_rejected
                | None -> false);
            check int
              "cancelled before-dispatch callback made no request"
              0
              (F.post_count server)))
;;

let test_prebind_cancellation_withholds_production_gate_drain () =
  let previous_backtrace_status = Printexc.backtrace_status () in
  Fun.protect
    ~finally:(fun () -> Printexc.record_backtrace previous_backtrace_status)
    (fun () ->
       Printexc.record_backtrace true;
       run_eio @@ fun ~sw ~net ~clock ->
       with_temp_dir "hitl-prebind-cancellation-gate" @@ fun base_path ->
       Fun.protect
         ~finally:Q.For_testing.reset_runtime_state
         (fun () ->
            install_queue base_path;
            Prompt_registry.set_markdown_dir
              (Masc_test_deps.source_path "config/prompts");
            let server =
              F.start_server
                ~sw
                ~net
                ~clock
                (F.Reply (F.openai_response (judgment_json "approve")))
            in
            publish_lane
              [ "hitl-prebind-cancellation-gate" ]
              (F.resolver_snapshot
                 ~source:"hitl-prebind-cancellation-gate"
                 [ { id = "hitl-prebind-cancellation-gate"
                   ; base_url = server.base_url
                   }
                 ]);
            select_auto_judge_mode base_path;
            let cancelled =
              pending_entry ~input_tag:"cancelled" ~base_path ()
            in
            let successor =
              pending_entry ~input_tag:"successor" ~base_path ()
            in
            let bind_calls = ref 0 in
            let expected_backtrace = ref None in
            let payload =
              Failure "injected Gate pre-bind cancellation origin"
            in
            let observed_payload, observed_backtrace =
              match
                Eio.Switch.run
                @@ fun worker_sw ->
                (* Keep the fixture's server root context alive for the
                   successor drain. Only the injected worker belongs to this
                   failing supervision scope; reinstalling the global context
                   also forks its dispatch daemon into that scope. *)
                match
                  Gate.For_testing.spawn_auto_judge_entry_with_worker
                    ~spawn_worker:
                      (fun ~sw:_ ~entry ~on_summary ~on_finish () ->
                         Worker.For_testing.spawn_with_queue_ops
                           ~queue_ops:
                             (exact_queue_ops
                                ~bind_writer:(fun _path _body ->
                                  incr bind_calls;
                                  raise_injected_cancellation
                                    expected_backtrace
                                    payload)
                                ())
                           ~sw:worker_sw
                           ~entry
                           ~on_summary
                           ~on_finish
                           ())
                    cancelled
                with
                | Ok true -> ()
                | Ok false -> fail "production Gate did not claim oldest work"
                | Error detail -> fail detail
              with
              | exception Eio.Cancel.Cancelled observed_payload ->
                observed_payload, Printexc.get_raw_backtrace ()
              | () -> fail "Gate worker cancellation did not reach its supervisor"
            in
            check bool
              "Gate cancellation payload identity is preserved"
              true
              (observed_payload == payload);
            let expected_backtrace =
              match !expected_backtrace with
              | Some backtrace -> backtrace
              | None -> fail "Gate cancellation origin was not captured"
            in
            check_backtrace_starts_at_origin
              "Gate cancellation raw backtrace is preserved"
              expected_backtrace
              observed_backtrace;
            check int "Gate invokes the cancelled bind exactly once" 1 !bind_calls;
            check int
              "pre-bind Gate cancellation performs no provider POST"
              0
              (F.post_count server);
            (match Q.For_testing.get_pending_entry_unchecked ~id:cancelled.id with
             | Some
                 { exact_attempt = QT.Exact_unbound
                 ; summary_status = QT.Summary_pending
                 ; summary_attempt_disposition =
                     QT.Summary_attempt_identity_unbound
                 ; _
                 } ->
               ()
             | _ -> fail "Gate drained or mutated the cancelled pending entry");
            match Q.For_testing.get_pending_entry_unchecked ~id:successor.id with
            | Some
                { exact_attempt = QT.Exact_unbound
                ; summary_status = QT.Summary_pending
                ; summary_attempt_disposition = QT.Summary_attempt_ready
                ; _
                } ->
              ()
            | _ -> fail "Gate drained or dispatched successor work"))
;;

let test_bound_cancellation_cleanup_uncertainty_preserves_origin () =
  let previous_backtrace_status = Printexc.backtrace_status () in
  Fun.protect
    ~finally:(fun () -> Printexc.record_backtrace previous_backtrace_status)
    (fun () ->
       Printexc.record_backtrace true;
       run_eio @@ fun ~sw ~net ~clock ->
       with_temp_dir "hitl-bound-cancellation-uncertain" @@ fun base_path ->
       Fun.protect
         ~finally:Q.For_testing.reset_runtime_state
         (fun () ->
            install_queue base_path;
            Prompt_registry.set_markdown_dir
              (Masc_test_deps.source_path "config/prompts");
            let server =
              F.start_server
                ~sw
                ~net
                ~clock
                (F.Reply (F.openai_response (judgment_json "approve")))
            in
            publish_lane
              [ "hitl-bound-cancellation-uncertain" ]
              (F.resolver_snapshot
                 ~source:"hitl-bound-cancellation-uncertain"
                 [ { id = "hitl-bound-cancellation-uncertain"
                   ; base_url = server.base_url
                   }
                 ]);
            let entry = pending_entry ~base_path () in
            let expected_backtrace = ref None in
            let finish_outcome = ref None in
            let payload =
              Failure "injected bound HITL cancellation origin"
            in
            let observed_payload, observed_backtrace =
              match
                Eio.Switch.run
                @@ fun worker_sw ->
                match
                  Worker.For_testing.spawn_with_queue_ops
                    ~queue_ops:
                      (exact_queue_ops
                         ~quarantine_writer:unknown_writer
                         ~after_bind:(fun () ->
                           raise_injected_cancellation
                             expected_backtrace
                             payload)
                         ())
                    ~sw:worker_sw
                    ~entry
                    ~on_summary:(fun _ ->
                      fail "cancelled worker delivered a summary")
                    ~on_finish:(fun outcome -> finish_outcome := Some outcome)
                    ()
                with
                | Ok Worker.Worker_forked -> ()
                | Error detail -> fail detail
              with
              | exception Eio.Cancel.Cancelled observed_payload ->
                observed_payload, Printexc.get_raw_backtrace ()
              | () -> fail "injected cancellation did not leave the worker"
            in
            check bool
              "bound cancellation payload identity is preserved"
              true
              (observed_payload == payload);
            let expected_backtrace =
              match !expected_backtrace with
              | Some backtrace -> backtrace
              | None -> fail "bound cancellation origin was not captured"
            in
            check_backtrace_starts_at_origin
              "bound cancellation raw backtrace is preserved"
              expected_backtrace
              observed_backtrace;
            check bool
              "failed bound cleanup reports persistence uncertainty"
              true
               (match !finish_outcome with
                | Some Worker.Terminalization_persistence_uncertain -> true
                | Some Worker.Conclusive_terminalization
                | Some Worker.Terminalization_identity_unbound
                | Some Worker.Terminalization_rejected
                | None -> false);
            check int
              "cancellation before dispatch performs no provider POST"
              0
              (F.post_count server);
            match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
            | Some
                { exact_attempt = QT.Exact_bound _
                ; summary_status = QT.Summary_pending
                ; _
                } ->
              ()
            | _ ->
              fail
                "failed cancellation cleanup did not preserve the durable binding"))
;;

let test_pre_worker_start_failure_preserves_unbound_pending () =
  run_eio @@ fun ~sw:_ ~net:_ ~clock:_ ->
  with_temp_dir "hitl-pre-worker-start-failure" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       select_auto_judge_mode base_path;
       let entry = pending_entry ~base_path () in
       (match
          Gate.For_testing.spawn_auto_judge_entry_with_worker
            ~spawn_worker:
              (fun ~sw:_ ~entry:_ ~on_summary:_ ~on_finish:_ () ->
                 Error "no usable exact-output lane slots")
            entry
        with
        | Error detail ->
          check
            string
            "pre-worker failure is returned"
            "no usable exact-output lane slots"
            detail
        | Ok _ -> fail "pre-worker failure was reported as a successful start");
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt = QT.Exact_unbound
           ; summary_status = QT.Summary_pending
           ; summary_attempt_disposition =
               QT.Summary_attempt_pre_worker_unavailable
                 { reason_code =
                     QT.Summary_pre_worker_auto_judge_unavailable
                 ; operator_detail = "no usable exact-output lane slots"
                 }
           ; _
           } ->
         ()
       | _ -> fail "pre-worker failure lost its durable typed reason");
       ())
;;

let test_detached_worker_start_survives_keeper_turn_stop () =
  run_eio @@ fun ~sw:_ ~net:_ ~clock:_ ->
  with_temp_dir "hitl-detached-worker-start" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       select_auto_judge_mode base_path;
       let entry = pending_entry ~base_path () in
       let worker_entered, resolve_worker_entered = Eio.Promise.create () in
       let allow_worker_finish, resolve_allow_worker_finish = Eio.Promise.create () in
       let worker_finished, resolve_worker_finished = Eio.Promise.create () in
       let keeper_turn_stopped =
         match
           Eio.Switch.run
           @@ fun turn_sw ->
           Eio_context.with_turn_switch turn_sw
           @@ fun () ->
           (match
              Gate.For_testing.spawn_auto_judge_entry_with_detached_worker
                ~spawn_worker:
                  (fun ~sw:_ ~entry:_ ~on_summary:_ ~on_finish () ->
                     Eio.Promise.resolve resolve_worker_entered ();
                     Eio.Promise.await allow_worker_finish;
                     on_finish Worker.Terminalization_identity_unbound;
                     Eio.Promise.resolve resolve_worker_finished ();
                     Ok Worker.Worker_forked)
                entry
            with
            | Ok true -> ()
            | Ok false -> fail "detached Gate worker did not acquire the entry"
            | Error detail -> fail detail);
           Eio.Switch.fail
             turn_sw
             Masc.Keeper_owner_signals.Stop_active_child
         with
         | exception Masc.Keeper_owner_signals.Stop_active_child -> true
         | exception
             Eio.Cancel.Cancelled Masc.Keeper_owner_signals.Stop_active_child ->
           true
         | () -> false
       in
       check bool "Keeper turn received its stop signal" true keeper_turn_stopped;
       Eio.Promise.await worker_entered;
       Eio.Promise.resolve resolve_allow_worker_finish ();
       Eio.Promise.await worker_finished;
       check
         (list string)
         "server-root worker released the owner after the stopped turn"
         []
         (Gate.For_testing.active_auto_judges_for_owner
            ~base_path
            ~keeper_name:entry.keeper_name))
;;

(* The judge runs in a fiber of the server's switch, here [judge_sw]. An
   exception that escapes the fiber ends that switch, and with it the server:
   [Eio.Switch.run] raises it here and the case fails. A judgment that is not
   saved ends with its own approval instead. The owner's next approval keeps
   waiting and the owner's claim is given back. [inspect] reads what the
   approval was left with. *)
let unsaved_judgment_ends_with_its_approval ~label ~queue_ops ~inspect =
  run_eio_without_context @@ fun ~sw ~net ~clock ~mono_clock ->
  with_temp_dir label @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       (* Keep one slot so the successor cannot legitimately start in
          parallel. *)
       with_hitl_concurrency 1 @@ fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ label ]
         (F.resolver_snapshot
            ~source:label
            [ { id = label; base_url = server.base_url } ]);
       select_auto_judge_mode base_path;
       let unsaved = pending_entry ~input_tag:"unsaved" ~base_path () in
       let successor = pending_entry ~input_tag:"successor" ~base_path () in
       let ended, resolve_ended = Eio.Promise.create () in
       Eio.Switch.run (fun judge_sw ->
         Eio_context.with_test_env ~net ~clock ~mono_clock ~sw:judge_sw
         @@ fun () ->
         (match
            Gate.For_testing.spawn_auto_judge_entry_with_worker
              ~spawn_worker:
                (fun ~sw ~entry ~on_summary ~on_finish () ->
                   Worker.For_testing.spawn_with_queue_ops
                     ~queue_ops
                     ~sw
                     ~entry
                     ~on_summary
                     ~on_finish:(fun outcome ->
                       on_finish outcome;
                       Eio.Promise.resolve resolve_ended outcome)
                     ())
              unsaved
          with
          | Ok true -> ()
          | Ok false -> fail "production Gate chain did not claim oldest work"
          | Error detail -> fail detail);
         match
           F.await_within_fixture_budget
             ~clock
             ~failure:"the judge did not end"
             ended
         with
         | Worker.Terminalization_persistence_uncertain -> ()
         | Worker.Conclusive_terminalization
         | Worker.Terminalization_identity_unbound
         | Worker.Terminalization_rejected ->
           fail "an unsaved judgment ended as another outcome");
       check int "only the unsaved entry dispatched" 1 (F.post_count server);
       (match Q.For_testing.get_pending_entry_unchecked ~id:successor.id with
        | Some
            { exact_attempt = QT.Exact_unbound
            ; summary_status = QT.Summary_pending
            ; _
            } ->
          ()
        | _ -> fail "an unsaved judgment started the owner's next approval");
       check bool
         "the owner's claim is given back"
         true
         (Gate.For_testing.claim_auto_judge successor);
       Gate.For_testing.release_auto_judge successor;
       inspect ~base_path ~id:unsaved.id)
;;

let test_visible_uncertainty_withholds_production_drain () =
  unsaved_judgment_ends_with_its_approval
    ~label:"hitl-uncertain-lifecycle"
    ~queue_ops:(exact_queue_ops ~complete_writer:visible_after_rename_writer ())
    ~inspect:(fun ~base_path:_ ~id ->
      match Q.For_testing.get_pending_entry_unchecked ~id with
      | Some
          { exact_attempt = QT.Exact_bound { status = QT.Exact_completed; _ }
          ; summary_status = QT.Summary_available _
          ; summary_attempt_disposition =
              QT.Summary_attempt_persistence_uncertain
          ; _
          } ->
        ()
      | _ -> fail "uncertain completion did not remain durably visible")
;;

(* The mark cannot be written either, and the store closes, as after any other
   write it refuses. The next start leaves the approval to a person. *)
let test_a_full_disk_leaves_the_approval_to_the_next_start () =
  unsaved_judgment_ends_with_its_approval
    ~label:"hitl-full-disk"
    ~queue_ops:(exact_queue_ops ~complete_writer:full_disk_writer ())
    ~inspect:(fun ~base_path ~id ->
      (match Q.list_pending_entries_for_workspace ~base_path with
       | Error _ -> ()
       | Ok _ -> fail "the approval store stayed open after a write it refused");
      install_queue base_path;
      match Q.For_testing.get_pending_entry_unchecked ~id with
      | Some
          { exact_attempt =
              QT.Exact_bound { status = QT.Exact_restart_quarantined; _ }
          ; summary_status = QT.Summary_pending
          ; summary_attempt_disposition =
              QT.Summary_attempt_persistence_uncertain
          ; _
          } ->
        ()
      | _ -> fail "the next start did not leave the approval to a person")
;;

(* The judge breaks when it saves its judgment and again when it cleans up. No
   start sorts the approval out while the server goes on, so it is marked. *)
let test_a_judge_that_raises_leaves_its_approval_marked () =
  let queue_ops =
    Worker.For_testing.make_exact_queue_ops
      ~complete:
        (fun ~id:_ ~input_hash:_ ~sequence:_ ~slot_id:_ ~call_id:_
             ~plan_fingerprint:_ ~request_body_sha256:_ ~summary:_ ->
           raise Judge_broke)
      ~quarantine:
        (fun ~id:_ ~input_hash:_ ~sequence:_ ~slot_id:_ ~call_id:_
             ~plan_fingerprint:_ ~request_body_sha256:_ ~cause:_ ->
           raise Judge_broke)
      ()
  in
  unsaved_judgment_ends_with_its_approval
    ~label:"hitl-raising-judge"
    ~queue_ops
    ~inspect:(fun ~base_path:_ ~id ->
      match Q.For_testing.get_pending_entry_unchecked ~id with
      | Some
          { exact_attempt =
              QT.Exact_bound { status = QT.Exact_dispatch_uncertain; _ }
          ; summary_attempt_disposition =
              QT.Summary_attempt_persistence_uncertain
          ; _
          } ->
        ()
      | _ -> fail "an approval without a judge says that it is being judged")
;;

let test_same_owner_workers_run_in_parallel_with_bound () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-owner-fifo-drain" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       with_hitl_concurrency 2 @@ fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let release_first, resolve_release_first = Eio.Promise.create () in
       let server =
         F.start_server
           ~on_request_before_reply:(fun () -> Eio.Promise.await release_first)
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-owner-fifo-drain" ]
         (F.resolver_snapshot
            ~source:"hitl-owner-fifo-drain"
            [ { id = "hitl-owner-fifo-drain"; base_url = server.base_url } ]);
       select_auto_judge_mode base_path;
       let first =
         pending_entry
           ~input_tag:"first"
           ~include_request_context:false
           ~base_path
           ()
       in
       let second = pending_entry ~input_tag:"second" ~base_path () in
       check
         (option yojson)
         "FIFO head reproduces absent causal context"
         None
         first.request_context;
       let initial = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "production recovery fills both same-owner worker slots in queue order"
         [ first.id; second.id ]
         initial.started_ids;
       F.await_first_request server;
       let concurrent = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "concurrent recovery cannot overfill the owner bound"
         []
         concurrent.started_ids;
       await_condition
         ~clock
         ~failure:"second same-owner worker did not reach the provider concurrently"
         (fun () -> F.post_count server = 2);
       check int
         "both same-owner requests arrive before the first response is released"
         2
         (F.post_count server);
       check
         (list string)
         "both worker identities remain independently claimed"
         (List.sort String.compare [ first.id; second.id ])
         (Gate.For_testing.active_auto_judges_for_owner
            ~base_path
            ~keeper_name:first.keeper_name);
       ignore (Eio.Promise.try_resolve resolve_release_first ());
       await_condition
         ~clock
         ~failure:"parallel same-owner workers did not complete"
         (fun () ->
            Option.is_none (Q.For_testing.get_pending_entry_unchecked ~id:first.id)
            && Option.is_none
                 (Q.For_testing.get_pending_entry_unchecked ~id:second.id));
       check int
         "each owner entry dispatches exactly once"
         2
         (F.post_count server))
;;

let test_concurrent_owner_recovery_drains_only_completed_owner () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-concurrent-owner-drain" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       with_hitl_concurrency 1 @@ fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let first_arrived, resolve_first_arrived = Eio.Promise.create () in
       let second_arrived, resolve_second_arrived = Eio.Promise.create () in
       let release_first, resolve_release_first = Eio.Promise.create () in
       let release_second, resolve_release_second = Eio.Promise.create () in
       let response = F.openai_response (judgment_json "approve") in
       let server =
         F.start_server ~sw ~net ~clock
           (F.Reply_with (fun index _body ->
              (match index with
               | 0 ->
                 Eio.Promise.resolve resolve_first_arrived ();
                 Eio.Promise.await release_first
               | 1 ->
                 Eio.Promise.resolve resolve_second_arrived ();
                 Eio.Promise.await release_second
               | _ -> ());
              `OK, response))
       in
       publish_lane
         [ "hitl-concurrent-owner-drain" ]
         (F.resolver_snapshot
            ~source:"hitl-concurrent-owner-drain"
            [ { id = "hitl-concurrent-owner-drain"; base_url = server.base_url } ]);
       select_auto_judge_mode base_path;
       let first_a =
         pending_entry ~keeper_name:"owner-a" ~input_tag:"a-first" ~base_path ()
       in
       let next_a =
         pending_entry ~keeper_name:"owner-a" ~input_tag:"a-next" ~base_path ()
       in
       let first_b =
         pending_entry ~keeper_name:"owner-b" ~input_tag:"b-first" ~base_path ()
       in
       let next_b =
         pending_entry ~keeper_name:"owner-b" ~input_tag:"b-next" ~base_path ()
       in
       let start_sweeps, resolve_start_sweeps = Eio.Promise.create () in
       let launch_sweep () =
         let ready, resolve_ready = Eio.Promise.create () in
         let finished, resolve_finished = Eio.Promise.create () in
         Eio.Fiber.fork ~sw (fun () ->
           Eio.Promise.resolve resolve_ready ();
           Eio.Promise.await start_sweeps;
           Eio.Promise.resolve resolve_finished
             (Gate.resume_persisted_auto_judges ~base_path));
         ready, finished
       in
       let ready_a, sweep_a = launch_sweep () in
       let ready_b, sweep_b = launch_sweep () in
       let await ~failure promise =
         F.await_within_fixture_budget ~clock ~failure promise
       in
       await ~failure:"first recovery fiber did not reach the start barrier" ready_a;
       await ~failure:"second recovery fiber did not reach the start barrier" ready_b;
       Eio.Promise.resolve resolve_start_sweeps ();
       let report_a = await ~failure:"first recovery sweep did not return" sweep_a in
       let report_b = await ~failure:"second recovery sweep did not return" sweep_b in
       check (list string)
         "overlapping production sweeps admit each owner's first entry exactly once"
         (List.sort String.compare [ first_a.id; first_b.id ])
         (List.sort String.compare (report_a.started_ids @ report_b.started_ids));
       check int "concurrent sweeps have no admission failures" 0
         (List.length report_a.failures + List.length report_b.failures);
       check bool "concurrent sweeps read the durable queue" true
         (Option.is_none report_a.queue_error && Option.is_none report_b.queue_error);
       await ~failure:"first owner did not dispatch" first_arrived;
       await ~failure:"second owner did not dispatch while first was held" second_arrived;
       let active (entry : QT.pending_approval) =
         Gate.For_testing.active_auto_judges_for_owner
           ~base_path ~keeper_name:entry.keeper_name
       in
       let pending (entry : QT.pending_approval) =
         Q.For_testing.get_pending_entry_unchecked ~id:entry.id
       in
       let check_waiting ~label entry =
         match pending entry with
         | Some { exact_attempt = QT.Exact_unbound
                ; summary_status = QT.Summary_pending; _ } -> ()
         | _ -> failf "%s was dispatched or removed before its owner slot was free" label
       in
       check (list string) "owner A has one live worker" [ first_a.id ] (active first_a);
       check (list string) "owner B has one live worker" [ first_b.id ] (active first_b);
       check_waiting ~label:"owner A successor" next_a;
       check_waiting ~label:"owner B successor" next_b;
       check int "both owners dispatched before either response is released" 2
         (F.post_count server);
       let while_held = Gate.resume_persisted_auto_judges ~base_path in
       check (list string) "a further sweep cannot duplicate either owner" []
         while_held.started_ids;
       (* The first HTTP request may belong to either owner. Observe which real
          completion wins rather than assuming a scheduler or owner order. *)
       Eio.Promise.resolve resolve_release_first ();
       let completed first next =
         Option.is_none (pending first) && Option.is_none (pending next)
         && active first = []
       in
       await_condition ~clock
         ~failure:"worker completion did not release its slot and drain its successor"
         (fun () -> completed first_a next_a || completed first_b next_b);
       let held_first, held_next =
         if completed first_a next_a then first_b, next_b else first_a, next_a
       in
       check (list string) "the other owner remains independently active"
         [ held_first.id ] (active held_first);
       check bool "the held owner's first approval is still pending" true
         (Option.is_some (pending held_first));
       check_waiting ~label:"held owner successor" held_next;
       check int "only the completed owner's successor dispatched" 3
         (F.post_count server);
       Eio.Promise.resolve resolve_release_second ();
       await_condition ~clock
         ~failure:"second owner did not release and drain after its response"
         (fun () -> completed first_a next_a && completed first_b next_b);
       check int "all four durable approvals dispatched exactly once" 4
         (F.post_count server);
       let after_completion = Gate.resume_persisted_auto_judges ~base_path in
       check (list string) "completed approvals do not redispatch" []
         after_completion.started_ids;
       check int "completed recovery leaves the provider request count unchanged" 4
         (F.post_count server))
;;

let test_require_human_head_does_not_stop_owner_drain () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-require-human-drain" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       with_hitl_concurrency 2 @@ fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Replies
              [ F.openai_response (judgment_json "require_human")
              ; F.openai_response (judgment_json "approve")
              ])
       in
       publish_lane
         [ "hitl-require-human-head" ]
         (F.resolver_snapshot
            ~source:"hitl-require-human-head"
            [ { id = "hitl-require-human-head"; base_url = server.base_url } ]);
       select_auto_judge_mode base_path;
       let head = pending_entry ~input_tag:"require-human-head" ~base_path () in
       let successor = pending_entry ~input_tag:"successor" ~base_path () in
       let recovery = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "recovery starts both owner entries"
         [ head.id; successor.id ]
         recovery.started_ids;
       await_condition
         ~clock
         ~failure:"same-owner judgments did not both reach the provider"
         (fun () -> F.post_count server = 2);
       await_condition
         ~clock
         ~failure:"successor did not complete after Require_human head"
         (fun () ->
            Option.is_none
              (Q.For_testing.get_pending_entry_unchecked ~id:successor.id));
       (match Q.For_testing.get_pending_entry_unchecked ~id:head.id with
        | Some
            { exact_attempt =
                QT.Exact_bound { status = QT.Exact_completed; _ }
            ; summary_status =
                QT.Summary_available { judgment = QT.Require_human; _ }
            ; summary_attempt_disposition = QT.Summary_attempt_settled
            ; _
            } ->
          ()
        | _ -> fail "Require_human head lost its durable operator-visible state");
       check int "both same-owner entries judged once" 2 (F.post_count server))
;;

let test_orphaned_start_reservation_recovers_a_worker () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-orphan-start-reservation" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       with_hitl_concurrency 1 @@ fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       let server =
         F.start_server
           ~sw
           ~net
           ~clock
           (F.Reply (F.openai_response (judgment_json "approve")))
       in
       publish_lane
         [ "hitl-orphan-start-reservation" ]
         (F.resolver_snapshot
            ~source:"hitl-orphan-start-reservation"
            [ { id = "hitl-orphan-start-reservation"
              ; base_url = server.base_url
              }
            ]);
       select_auto_judge_mode base_path;
       let entry = pending_entry ~input_tag:"orphan-start" ~base_path () in
       (* A hard restart strands the durable start reservation: reserve wrote it,
          but the in-memory admission and the settle-to-identity-unbound fiber
          both died with the process, so no live claim remains. *)
       (match
          Q.mark_summary_attempt_pre_worker_unavailable
            ~base_path
            ~id:entry.id
            ~input_hash:entry.input_hash
            ~sequence:entry.sequence
            ~reason_code:QT.Summary_pre_worker_start_reserved
            ~operator_detail:Masc.Keeper_approval_queue_result.summary_attempt_start_reserved_operator_detail
        with
        | Ok true -> ()
        | Ok false -> fail "start reservation was not stored"
        | Error error -> fail (Masc.Keeper_approval_queue_result.exact_attempt_error_to_string error));
       (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
        | Some
            { summary_attempt_disposition =
                QT.Summary_attempt_pre_worker_unavailable
                  { reason_code = QT.Summary_pre_worker_start_reserved; _ }
            ; _
            } ->
          ()
        | _ -> fail "the orphan was not left in a start reservation");
       let resumed = Gate.resume_persisted_auto_judges ~base_path in
       check
         (list string)
         "boot recovery reclaims the orphaned reservation and starts a worker"
         [ entry.id ]
         resumed.started_ids;
       await_condition
         ~clock
         ~failure:"reclaimed reservation did not reach the provider"
         (fun () -> F.post_count server = 1);
       await_condition
         ~clock
         ~failure:"reclaimed reservation did not complete"
         (fun () ->
            Option.is_none
              (Q.For_testing.get_pending_entry_unchecked ~id:entry.id)))
;;

let test_judge_effect_prompt_comes_from_registry () =
  Prompt_registry.set_markdown_dir
    (Masc_test_deps.source_path "config/prompts");
  match Worker.For_testing.system_prompt () with
  | Error detail -> fail ("Gate judgment prompt unavailable: " ^ detail)
  | Ok prompt ->
    check bool "prompt is non-empty" true (String.trim prompt <> "");
    (* Registry ownership is a fact about where the text came from, not
       about which words it contains: the shipped prompt is edited (it
       moved to Korean on 2026-09-01) and a sentence pinned here goes stale
       without saying so. The resolution names the file the slot was read
       from and whether an override replaced it. *)
    let resolution = Prompt_registry.resolve_prompt Prompt_names.judge_effect in
    check (option string)
      "the slot resolves against its group file"
      (Some "judge.md")
      (Option.map Filename.basename resolution.file_path);
    check bool "no override stands in for the shipped text" false
      resolution.has_override;
    check string "the worker renders the registry's text" resolution.effective
      prompt;
    (* A field name, not wording: the judge reads who sent a message under
       this key, so a renamed key must reach the prompt. *)
    check bool "the prompt names the field that says who sent a message" true
      (String_util.contains_substring prompt Agent_core.Types.Input_speaker.key)
;;


(* {1 Run-registry outcome}

   A finished exact run reached [Exact_lane_run_registry.Succeeded] whether or
   not it produced a summary: [Flow_semantic_candidates_exhausted] quarantines
   the candidate, returns [Executed] like a judged run, and the caller
   synthesised an output for the missing summary. A run that judged nothing was
   indistinguishable from one that did.

   Both arms are pinned here because the decision is now a named function and
   the outcome type has a variant for each. *)

let summary_fixture () : QT.hitl_context_summary =
  { summary_version = QT.current_hitl_context_summary_version
  ; generated_at = 1000.0
  ; model_run_id = "run-fixture"
  ; context_summary = "context"
  ; key_questions = [ "q1" ]
  ; judgment = QT.Approve
  ; rationale = "because"
  }
;;

let test_observed_summary_earns_succeeded () =
  let outcome, output =
    Worker.For_testing.run_outcome_of_observed_summary
      ~last_outcome:None
      (Some (summary_fixture ()))
  in
  (match outcome with
   | Masc.Exact_lane_run_registry.Succeeded -> ()
   | Masc.Exact_lane_run_registry.Cancelled -> Alcotest.fail "expected Succeeded, got Cancelled"
   | Masc.Exact_lane_run_registry.Failed { code; _ } ->
     Alcotest.failf "expected Succeeded, got Failed %s" code);
  Alcotest.(check bool) "output carries the summary" true (output <> `Null)
;;

(* The point of the whole sink: a flow that ends without a summary tells the
   run registry which branch it was on, instead of every failure arriving as
   one indistinguishable code. *)
let test_missing_summary_reports_the_last_branch () =
  List.iter
    (fun (outcome_variant, expected_code) ->
       match
         Worker.For_testing.run_outcome_of_observed_summary
           ~last_outcome:(Some outcome_variant)
           None
       with
       | Masc.Exact_lane_run_registry.Failed { code; detail }, _ ->
         Alcotest.(check string) "code is the branch" expected_code code;
         Alcotest.(check bool)
           "detail names the branch too"
           true
           (let n = String.length expected_code in
            let rec scan i =
              i + n <= String.length detail
              && (String.sub detail i n = expected_code || scan (i + 1))
            in
            scan 0)
       | Masc.Exact_lane_run_registry.Succeeded, _ ->
         Alcotest.fail "a run with no summary was recorded as Succeeded"
       | Masc.Exact_lane_run_registry.Cancelled, _ ->
         Alcotest.fail "expected Failed, got Cancelled")
    Worker.
      [ Candidates_exhausted, "exact_candidates_exhausted"
      ; Execution_failed, "exact_execution_failed"
      ; Provenance_mismatch, "exact_provenance_mismatch"
      ; Cli_slots_exhausted, "exact_cli_slots_exhausted"
      ]
;;

let test_missing_summary_earns_failed () =
  let outcome, output =
    Worker.For_testing.run_outcome_of_observed_summary ~last_outcome:None None
  in
  (match outcome with
   | Masc.Exact_lane_run_registry.Failed { code; detail } ->
     Alcotest.(check string) "code names the absent branch" "no_branch_recorded" code;
     Alcotest.(check bool) "detail is not empty" true (String.trim detail <> "")
   | Masc.Exact_lane_run_registry.Succeeded ->
     Alcotest.fail "a run that produced no summary was recorded as Succeeded"
   | Masc.Exact_lane_run_registry.Cancelled -> Alcotest.fail "expected Failed, got Cancelled"
  );
  Alcotest.(check bool) "no output is synthesised" true (output = `Null)
;;

let test_resolved_source_is_not_a_judgment_failure () =
  let outcome, output =
    Worker.For_testing.run_outcome_of_observed_summary
      ~last_outcome:(Some Worker.Source_resolved) None in
  (match outcome with
   | Masc.Exact_lane_run_registry.Cancelled -> ()
   | Masc.Exact_lane_run_registry.Succeeded -> Alcotest.fail "no judgment was produced"
   | Masc.Exact_lane_run_registry.Failed _ -> Alcotest.fail "resolved source was called a failure");
  Alcotest.(check string) "cancellation records why no judgment exists"
    "source_resolved_without_recorded_judgment"
    Yojson.Safe.Util.(member "reason" output |> to_string)
;;

let test_source_resolution_preserves_prior_failure () =
  let last = Worker.For_testing.next_observed_outcome
    (Some Worker.Execution_failed) Worker.Source_resolved in
  (match last with
   | Some Worker.Execution_failed -> ()
   | _ -> Alcotest.fail "source resolution erased the execution failure");
  let outcome, _ = Worker.For_testing.run_outcome_of_observed_summary
    ~last_outcome:last None in
  match outcome with
  | Masc.Exact_lane_run_registry.Failed { code; _ } ->
    Alcotest.(check string) "actual failure keeps its code" "exact_execution_failed" code
  | _ -> Alcotest.fail "prior provider failure was cancelled"
;;

(* ── CLI lane slots ────────────────────────────────────────────────
   The walk calls a CLI slot after the HTTP slots before it fail. These drive
   the real worker flow against an unreachable HTTP slot and an injected cli
   runner; the runtime table below is what lets [is_official_client] admit
   the cli ids, exactly like the fusion panel fixture. Each official client's
   account declares [max-concurrent], as the account of a client in an exact
   lane must (#53025), so it publishes seats and the walk runs the client
   instead of passing the slot as unservable. *)

let cli_runtime_fixture ~oauth_source =
  Printf.sprintf {|
[runtime]
default = "main"

[providers.stub-http]
display-name = "Stub HTTP"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[providers.claude_code]
display-name = "Claude Code Max Subscription"
protocol = "claude-code"
command = "/usr/bin/true"
max-concurrent = 4

[providers.agy]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
args = ["acp"]
credentials = { type = "file", path = %S }
max-concurrent = 4

[runtime.orders.main]
steps = [{ service = "stub-http", model = "gpt-5.4" }]

[runtime.orders.claude-sonnet-5]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[runtime.orders.claude-opus-5-5]
steps = [{ service = "claude-code", model = "claude-opus-5-5" }]

[runtime.orders.gemini]
steps = [{ service = "antigravity", model = "gemini" }]

[runtime.services.stub-http.models."gpt-5.4"]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000

[runtime.services.claude-code.models.claude-opus-5-5]
max-context = 1000000

[runtime.services.antigravity.models.gemini]
max-context = 128000
|} oauth_source
;;

let cli_primary = "claude_code.claude-sonnet-5"
let cli_secondary = "claude_code.claude-opus-5-5"

let with_cli_runtimes f =
  let path = Filename.temp_file "hitl-cli-runtime" ".toml" in
  let oauth_source = Filename.temp_file "hitl-cli-oauth" ".json" in
  Fun.protect
    ~finally:(fun () ->
      List.iter (fun path -> try Sys.remove path with Sys_error _ -> ())
        [path; oauth_source])
    (fun () ->
       let channel = open_out path in
       Fun.protect
         ~finally:(fun () -> close_out channel)
         (fun () -> output_string channel (cli_runtime_fixture ~oauth_source));
       match Runtime.init_default ~config_path:path with
       | Error detail -> failf "cli runtime fixture must initialize: %s" detail
       | Ok () -> f ())
;;

let publish_unreachable_lane_with_cli ?(cli_only = false) ~official_clients ~source () =
  let fixtures : F.target_fixture list =
    [ { id = "hitl-cli-unreachable"; base_url = "http://127.0.0.1:1" } ]
  in
  publish_lane
    ~official_clients
    (if cli_only then [] else [ "hitl-cli-unreachable" ])
    (F.resolver_snapshot ~source fixtures)
;;

(* RFC exact-lane-walks-one-slot-list Q1: a bind is masc's own record, so a
   CLI bind the queue refuses stops the walk as an HTTP one does. The HTTP
   slot failed and was released; the first CLI bind is refused, so no client
   runs, the second CLI slot is never bound, and the typed rejection ends the
   run with the released binding left for the operator. *)
let test_a_cli_bind_rejection_stops_the_walk () =
  run_eio @@ fun ~sw:_ ~net ~clock ->
  with_temp_dir "hitl-cli-bind-rejected" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       publish_unreachable_lane_with_cli
         ~official_clients:[ cli_primary; cli_secondary ]
         ~source:"hitl-cli-bind-rejected" ();
       let entry = pending_entry ~base_path () in
       let cli_bind_rejections = ref 0 in
       let bind
             ~id
             ~input_hash
             ~sequence
             ~slot_id
             ~call_id
             ~plan_fingerprint
             ~request_body_sha256
         =
         (* Reject exactly the cli binds — their identity carries the
            cli-oneshot plan fingerprint — as a typed queue rejection. *)
         if Astring.String.is_prefix ~affix:"cli-oneshot:" plan_fingerprint
         then (
           incr cli_bind_rejections;
           Error
             (Masc.Keeper_approval_queue_result.Exact_attempt_rejected (Masc.Keeper_approval_queue_result.Exact_attempt_summary_not_pending id)))
         else
           Q.bind_summary_exact_attempt
             ~id
             ~input_hash
             ~sequence
             ~slot_id
             ~call_id
             ~plan_fingerprint
             ~request_body_sha256
       in
       let runner ~runtime:{Runtime_instance.id=runtime_id;_} ~system_prompt:_ ~output_schema:_ ~prompt:_ =
         failf "no cli slot may run without a durable binding (%s)" runtime_id
       in
       (match
          Worker.For_testing.execute_prepared_flow_with_queue_ops
            ~queue_ops:(Worker.For_testing.make_exact_queue_ops ~bind ())
            ~cli_runner:runner
            ~net
            ~clock
            ~on_summary:(fun _ -> fail "a rejected walk delivered a summary")
            (prepare_exn entry)
        with
        | Worker.Exact_rejection_blocked
            (Masc.Keeper_approval_queue_result.Exact_attempt_summary_not_pending id) ->
          check string "the rejection names the approval" entry.id id
        | Worker.Exact_rejection_blocked _ | Worker.Executed | Worker.Identity_unbound_blocked ->
          fail "a refused cli bind must stop the walk with its typed rejection");
       check int "the walk stopped at the first cli bind" 1 !cli_bind_rejections;
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { slot_id; status = QT.Exact_released_before_dispatch; _ }
           ; summary_status = QT.Summary_pending
           ; _
           } ->
         check string
           "the released identity is the catalog slot"
           "hitl-cli-unreachable"
           slot_id
       | _ -> fail "a stopped walk must leave the released binding as it was")
;;

(* A person resolves the approval between slots: the HTTP slot failed and
   was released, then the CLI bind finds no such approval. The walk still
   stops there (Q1), but a vanished source is a resolution, not a
   rejection, so the run is conclusive and the owner's later work may
   drain. *)
let test_a_source_resolved_before_the_cli_bind_is_conclusive () =
  run_eio @@ fun ~sw ~net:_ ~clock ->
  with_temp_dir "hitl-cli-bind-source-resolved" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       publish_unreachable_lane_with_cli
         ~official_clients:[ cli_primary ]
         ~source:"hitl-cli-bind-source-resolved" ();
       let entry = pending_entry ~base_path () in
       let cli_binds = ref 0 in
       let bind
             ~id
             ~input_hash
             ~sequence
             ~slot_id
             ~call_id
             ~plan_fingerprint
             ~request_body_sha256
         =
         if Astring.String.is_prefix ~affix:"cli-oneshot:" plan_fingerprint
         then (
           incr cli_binds;
           match
             Q.resolve_with_policy
               ~base_path
               ~id
               ~decision:(QT.Decision.Reject "resolved while the walk ran")
               ~source:QT.Human_operator
               ()
           with
           | Ok _ -> ()
           | Error error -> fail (Q.resolve_error_to_string error));
         Q.bind_summary_exact_attempt
           ~id
           ~input_hash
           ~sequence
           ~slot_id
           ~call_id
           ~plan_fingerprint
           ~request_body_sha256
       in
       let ran = ref 0 in
       let runner ~runtime:(_ : Runtime_instance.t) ~system_prompt:_ ~output_schema:_ ~prompt:_ =
         incr ran;
         Ok (Yojson.Safe.to_string (judgment_json "approve"))
       in
       let delivered = ref false in
       let finish_outcome = ref None in
       (match
          Worker.For_testing.spawn_with_queue_ops
            ~queue_ops:(Worker.For_testing.make_exact_queue_ops ~bind ())
            ~cli_runner:runner
            ~sw
            ~entry
            ~on_summary:(fun _ -> delivered := true)
            ~on_finish:(fun outcome -> finish_outcome := Some outcome)
            ()
        with
        | Ok Worker.Worker_forked -> ()
        | Error detail -> fail detail);
       await_condition
         ~clock
         ~failure:"the walk over a resolved approval did not finish"
         (fun () -> Option.is_some !finish_outcome);
       check int "the walk stopped at the first cli bind" 1 !cli_binds;
       check int "no client ran for a resolved approval" 0 !ran;
       check bool "no summary was delivered" false !delivered;
       check bool
         "a resolved source is conclusive for owner cleanup"
         true
         (match !finish_outcome with
          | Some Worker.Conclusive_terminalization -> true
          | Some Worker.Terminalization_persistence_uncertain
          | Some Worker.Terminalization_identity_unbound
          | Some Worker.Terminalization_rejected
          | None -> false);
       check bool
         "the resolved approval left the pending queue"
         true
         (Option.is_none (Q.For_testing.get_pending_entry_unchecked ~id:entry.id)))
;;

let test_cli_slot_answers_after_catalog_exhaustion ?(cli_only = false) () =
  run_eio @@ fun ~sw:_ ~net ~clock ->
  with_temp_dir "hitl-cli-summary" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       publish_unreachable_lane_with_cli ~cli_only
         ~official_clients:[ cli_primary ]
         ~source:"hitl-cli-summary" ();
       if cli_only then
         (match Worker.snapshot_topology_readiness () with
          | Ok () -> ()
          | Error detail -> fail detail);
       let entry = pending_entry ~base_path () in
       let original =
         match Original.prepare ~entry with
         | Ok original -> original
         | Error detail -> fail detail
       in
       let expected_prompt =
         Original.output_contract original ^ "\n\n"
         ^ Yojson.Safe.to_string (Original.context_bundle original)
         ^ "\n\n" ^ judge_schema_instruction ()
       in
       let seen_runtime = ref None in
       let runner ~runtime:{Runtime_instance.id=runtime_id;_} ~system_prompt:_ ~output_schema:_ ~prompt =
         seen_runtime := Some runtime_id;
         check string "CLI prompt preserves original bytes plus the Core schema contract"
           expected_prompt prompt;
         check bool
           "the cli prompt carries the judgment contract"
           true
           (Astring.String.is_infix ~affix:"judgment" prompt);
         Ok (Yojson.Safe.to_string (judgment_json "approve"))
       in
       let summary = ref None in
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:(exact_queue_ops ())
         ~cli_runner:runner
         ~net
         ~clock
         ~on_summary:(fun observed -> summary := Some observed)
         (prepare_exn entry)
       |> require_executed;
       check (option string) "the declared cli slot ran" (Some cli_primary) !seen_runtime;
       check bool "the cli summary reached on_summary" true (Option.is_some !summary);
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound { slot_id; status = QT.Exact_completed; _ }
           ; _
           } ->
         check string "completion is bound to the cli identity" cli_primary slot_id
       | _ -> fail "the cli summary did not complete the durable attempt")
;;

(* A body the provider parser cannot read is a failure of the provider's
   answer, not of masc, so the approval walks on to its CLI slot
   (RFC-exact-lane-walks-one-slot-list Q1). The HTTP binding is released
   before the CLI one binds. *)
let test_invalid_provider_response_runs_cli () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-invalid-provider-cli" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       let server =
         F.start_server ~sw ~net ~clock (F.Reply "not-provider-json")
       in
       publish_lane ~official_clients:[ cli_primary ]
         [ "hitl-invalid-provider-response" ]
         (F.resolver_snapshot ~source:"hitl invalid provider response"
            [ { id = "hitl-invalid-provider-response"; base_url = server.base_url } ]);
       let entry = pending_entry ~base_path () in
       let first_binding = ref None in
       let after_bind () =
         match !first_binding, Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
         | None, Some { exact_attempt = QT.Exact_bound binding; _ } ->
           first_binding := Some binding
         | Some _, _ -> ()
         | None, _ -> fail "HTTP dispatch must have a durable binding"
       in
       let cli_calls = ref 0 in
       let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
         incr cli_calls;
         Ok (Yojson.Safe.to_string (judgment_json "approve"))
       in
       let delivered = ref false in
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:(exact_queue_ops ~after_bind ())
         ~cli_runner:runner ~net ~clock
         ~on_summary:(fun _ -> delivered := true)
         (prepare_exn entry)
       |> require_executed;
       check int "invalid provider response came from one HTTP request" 1
         (F.post_count server);
       check (pair int bool) "the CLI slot answers and the summary is delivered"
         (1, true) (!cli_calls, !delivered);
       (match !first_binding with
        | Some { QT.slot_id; _ } ->
          check string "the first binding was the HTTP slot"
            "hitl-invalid-provider-response" slot_id
        | None -> fail "the HTTP slot was never bound");
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound { slot_id; status = QT.Exact_completed; _ }
           ; _
           } ->
         check string "completion is bound to the cli identity" cli_primary slot_id
       | _ -> fail "the cli summary did not complete the durable attempt")
;;

let test_cli_walk_advances_past_domain_invalid_output () =
  run_eio @@ fun ~sw:_ ~net ~clock ->
  with_temp_dir "hitl-cli-advance" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       publish_unreachable_lane_with_cli
         ~official_clients:[ cli_primary; cli_secondary ]
         ~source:"hitl-cli-advance" ();
       let entry = pending_entry ~base_path () in
       let runner ~runtime:{Runtime_instance.id=runtime_id;_} ~system_prompt:_ ~output_schema:_ ~prompt:_ =
         if String.equal runtime_id cli_primary
         then Ok "{}" (* valid JSON, invalid judgment domain *)
         else Ok (Yojson.Safe.to_string (judgment_json "require_human"))
       in
       let summary = ref None in
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:(exact_queue_ops ())
         ~cli_runner:runner
         ~net
         ~clock
         ~on_summary:(fun observed -> summary := Some observed)
         (prepare_exn entry)
       |> require_executed;
       check bool "the second cli slot answered" true (Option.is_some !summary);
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound { slot_id; status = QT.Exact_completed; _ }
           ; _
           } ->
         check string
           "completion is bound to the advancing cli identity"
           cli_secondary
           slot_id
       | _ -> fail "the advancing cli walk did not complete the durable attempt")
;;

let test_cli_quota_order_keeps_durable_dispatch_identity () =
  run_eio @@ fun ~sw:_ ~net ~clock ->
  with_temp_dir "hitl-cli-quota-order" @@ fun base_path ->
  Fun.protect
    ~finally:(fun () ->
      Q.For_testing.reset_runtime_state ();
      Runtime_quota_window.reset_for_testing ())
    (fun () ->
       Runtime_quota_window.reset_for_testing ();
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       let separate = "agy.gemini" in
       publish_unreachable_lane_with_cli
         ~official_clients:[cli_primary; cli_secondary; separate]
         ~source:"hitl-cli-quota-order" ();
       let calls = ref [] in
       let dispatched_call_ids = ref [] in
       let execute input_tag =
         let entry = pending_entry ~base_path ~input_tag () in
         let runner ~runtime:{Runtime_instance.id=runtime_id;_} ~system_prompt:_ ~output_schema:_ ~prompt:_ =
           (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
            | Some { exact_attempt = QT.Exact_bound { slot_id; call_id; _ }; _ } ->
              check string "dispatch names the durable bound slot" runtime_id slot_id;
              check bool "each dispatch has a fresh durable call id" false
                (List.mem call_id !dispatched_call_ids);
              dispatched_call_ids := call_id :: !dispatched_call_ids
            | _ -> fail "CLI dispatch has no durable identity");
           calls := !calls @ [runtime_id];
           if String.equal runtime_id cli_primary then (
             let scope = match Runtime.quota_scope_of_runtime_id runtime_id with
               | Some scope -> scope | None -> fail "missing fixture scope" in
             Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope;
             Error (Masc.Fusion_official_client.Setup_failure "typed adapter quota already recorded"))
           else if String.equal runtime_id separate then
             Ok (Yojson.Safe.to_string (judgment_json "require_human"))
           else fail "same-account sibling must follow the separate candidate"
         in
         let summary = ref None in
         Worker.For_testing.execute_prepared_flow_with_queue_ops
           ~queue_ops:(exact_queue_ops ()) ~cli_runner:runner ~net ~clock
           ~on_summary:(fun value -> summary := Some value) (prepare_exn entry)
         |> require_executed;
         check bool "separate account produced summary" true (Option.is_some !summary);
         match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
         | Some { exact_attempt = QT.Exact_bound { slot_id; status = QT.Exact_completed; _ }; _ } ->
           check string "completion keeps successful CLI identity" separate slot_id
         | _ -> fail "CLI summary must durably complete"
       in
       execute "first";
       check (list string) "failure reorders before release and next bind"
         [cli_primary; separate] !calls;
       execute "second";
       check (list string) "prior quota reorders initial CLI dispatch"
         [cli_primary; separate; separate] !calls)
;;

let test_cli_walk_exhaustion_quarantines_the_last_cli_identity () =
  run_eio @@ fun ~sw:_ ~net ~clock ->
  with_temp_dir "hitl-cli-exhausted" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       publish_unreachable_lane_with_cli
         ~official_clients:[ cli_primary; cli_secondary ]
         ~source:"hitl-cli-exhausted" ();
       let entry = pending_entry ~base_path () in
       let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
         Error (Masc.Fusion_official_client.Setup_failure "subscription window exhausted")
       in
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:(exact_queue_ops ())
         ~cli_runner:runner
         ~net
         ~clock
         ~on_summary:(fun _ -> fail "an exhausted cli walk delivered a summary")
         (prepare_exn entry)
       |> require_executed;
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { slot_id
                 ; status = QT.Exact_quarantined QT.Exact_flow_execution_failed
                 ; _
                 }
           ; summary_attempt_disposition = QT.Summary_attempt_settled
           ; _
           } ->
         check string
           "the quarantined identity is the last cli slot"
           cli_secondary
           slot_id
       | _ -> fail "cli exhaustion did not quarantine under the last cli identity")
;;

(* RFC-exact-lane-waits-for-a-stated-reset R5: a slot whose provider stated a
   time is not called, and the entry settles as that slot, called and refused
   for its account, would have left it -- quarantined as an execution failure.
   Settling through an unbound entry would instead stop it as identity
   unbound and withhold the owner's drain. *)

let runtime_exn runtime_id =
  match Runtime.get_runtime_by_id runtime_id with
  | Some runtime -> runtime
  | None -> failf "the fixture runtime %s must exist" runtime_id
;;

let with_stated_reset (runtime : Runtime_instance.t) f =
  Runtime_quota_window.reset_for_testing ();
  Fun.protect
    ~finally:Runtime_quota_window.reset_for_testing
    (fun () ->
       Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
         ~scope:(Runtime_instance.quota_scope_of_runtime runtime)
         ~resets_at:(Time_compat.now () +. 3600.0);
       f ())
;;

let refuse_every_cli_run ~runtime:{ Runtime_instance.id = runtime_id; _ }
      ~system_prompt:_ ~output_schema:_ ~prompt:_ =
  failf "a held cli slot must not run (%s)" runtime_id
;;

let check_settled_as_held ~id ~expected_slot ~failure =
  match Q.For_testing.get_pending_entry_unchecked ~id with
  | Some
      { exact_attempt =
          QT.Exact_bound
            { slot_id
            ; call_id
            ; status = QT.Exact_quarantined QT.Exact_flow_execution_failed
            ; _
            }
      ; summary_attempt_disposition = QT.Summary_attempt_settled
      ; _
      } ->
    check string "the settled identity" expected_slot slot_id;
    call_id
  | _ -> fail failure
;;

let test_a_held_cli_slot_settles_without_a_call () =
  run_eio @@ fun ~sw:_ ~net ~clock ->
  with_temp_dir "hitl-cli-held" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       publish_unreachable_lane_with_cli ~cli_only:true
         ~official_clients:[ cli_primary ]
         ~source:"hitl-cli-held" ();
       with_stated_reset (runtime_exn cli_primary) @@ fun () ->
       let entry = pending_entry ~base_path () in
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:(exact_queue_ops ())
         ~cli_runner:refuse_every_cli_run
         ~net
         ~clock
         ~on_summary:(fun _ -> fail "a held walk delivered a summary")
         (prepare_exn entry)
       |> require_executed;
       let call_id =
         check_settled_as_held ~id:entry.id ~expected_slot:cli_primary
           ~failure:"a held cli slot must settle the entry as an execution failure"
       in
       check bool "the settled identity was never dispatched" true
         (Astring.String.is_prefix ~affix:"held-hitl-" call_id))
;;

let test_held_cli_slots_settle_the_catalog_binding () =
  run_eio @@ fun ~sw:_ ~net ~clock ->
  with_temp_dir "hitl-cli-held-after-http" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       publish_unreachable_lane_with_cli
         ~official_clients:[ cli_primary ]
         ~source:"hitl-cli-held-after-http" ();
       with_stated_reset (runtime_exn cli_primary) @@ fun () ->
       let entry = pending_entry ~base_path () in
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:(exact_queue_ops ())
         ~cli_runner:refuse_every_cli_run
         ~net
         ~clock
         ~on_summary:(fun _ -> fail "a held walk delivered a summary")
         (prepare_exn entry)
       |> require_executed;
       ignore
         (check_settled_as_held ~id:entry.id ~expected_slot:"hitl-cli-unreachable"
            ~failure:"held cli slots must settle the exhausted catalog binding"
          : string))
;;

(* The client's answer is no judgment, and the account of the one slot left
   starts to rest while that client runs. The walk releases the failed call
   and then finds the last slot held, so the approval settles under the
   released identity, with the cause of its own failure. *)
let test_a_released_cli_identity_settles_with_its_own_cause () =
  run_eio @@ fun ~sw:_ ~net ~clock ->
  with_temp_dir "hitl-cli-released-cause" @@ fun base_path ->
  Fun.protect
    ~finally:(fun () ->
      Q.For_testing.reset_runtime_state ();
      Runtime_quota_window.reset_for_testing ())
    (fun () ->
       Runtime_quota_window.reset_for_testing ();
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       let separate = "agy.gemini" in
       publish_unreachable_lane_with_cli ~cli_only:true
         ~official_clients:[ cli_primary; separate ]
         ~source:"hitl-cli-released-cause" ();
       let entry = pending_entry ~base_path () in
       let runner ~runtime:{ Runtime_instance.id = runtime_id; _ }
             ~system_prompt:_ ~output_schema:_ ~prompt:_ =
         check string "only the first client runs" cli_primary runtime_id;
         Runtime_quota_window.note_exhausted
           ~source:Runtime_quota_window.Provider_quota_refused
           ~scope:(Runtime_instance.quota_scope_of_runtime (runtime_exn separate))
           ~resets_at:(Time_compat.now () +. 3600.0);
         Ok "{}" (* valid JSON, invalid judgment domain *)
       in
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:(exact_queue_ops ())
         ~cli_runner:runner
         ~net
         ~clock
         ~on_summary:(fun _ -> fail "an invalid judgment delivered a summary")
         (prepare_exn entry)
       |> require_executed;
       match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
       | Some
           { exact_attempt =
               QT.Exact_bound
                 { slot_id
                 ; status = QT.Exact_quarantined QT.Exact_domain_invalid_output
                 ; _
                 }
           ; summary_attempt_disposition = QT.Summary_attempt_settled
           ; _
           } ->
         check string "the settled identity is the client that answered" cli_primary slot_id
       | _ -> fail "the released identity did not settle with the cause of its failure")
;;

(* Take every seat of [runtime_id]'s client account while [f] runs. *)
let with_busy_account runtime_id f =
  let seats =
    match Masc.Exact_lane_slots.account_scheduler (runtime_exn runtime_id) with
    | Some seats -> seats
    | None -> failf "the account of %s published no seats" runtime_id
  in
  let count = (Slot_scheduler.snapshot seats).Slot_scheduler.max_slots in
  for _ = 1 to count do
    check bool "a free seat" true (Slot_scheduler.try_acquire seats)
  done;
  Fun.protect
    ~finally:(fun () ->
      for _ = 1 to count do
        Slot_scheduler.release seats
      done)
    (fun () -> f seats)
;;

(* The catalog slot failed and every seat of the client account is taken, so
   the walk waits with no call in flight. The row waits for a person all that
   time. The person's answer ends the wait while every seat is still taken:
   the judge finishes without running the client, and its place is free for the
   Keeper's next approval. *)
let test_a_row_waits_for_a_person_while_its_walk_waits_for_a_seat () =
  run_eio @@ fun ~sw ~net:_ ~clock ->
  with_temp_dir "hitl-cli-busy-account" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       publish_unreachable_lane_with_cli
         ~official_clients:[ cli_primary ]
         ~source:"hitl-cli-busy-account" ();
       let entry = pending_entry ~base_path () in
       let ran = ref 0 in
       let runner ~runtime:(_ : Runtime_instance.t) ~system_prompt:_ ~output_schema:_ ~prompt:_ =
         incr ran;
         Ok (Yojson.Safe.to_string (judgment_json "approve"))
       in
       let delivered = ref false in
       let finish_outcome = ref None in
       with_busy_account cli_primary (fun seats ->
         (match
            Worker.For_testing.spawn_with_queue_ops
              ~queue_ops:(exact_queue_ops ())
              ~cli_runner:runner
              ~sw
              ~entry
              ~on_summary:(fun _ -> delivered := true)
              ~on_finish:(fun outcome -> finish_outcome := Some outcome)
              ()
          with
          | Ok Worker.Worker_forked -> ()
          | Error detail -> fail detail);
         await_condition
           ~clock
           ~failure:"the walk did not wait for the busy account"
           (fun () -> (Slot_scheduler.snapshot seats).Slot_scheduler.queue_length > 0);
         (match Q.For_testing.get_pending_entry_unchecked ~id:entry.id with
          | Some row ->
            check bool "the row waits for a person" true
              (Masc.Keeper_gate_person.waits_for_person ~base_path row)
          | None -> fail "the approval left the queue before anyone answered it");
         match
           Q.resolve_with_policy
             ~base_path
             ~id:entry.id
             ~decision:(QT.Decision.Reject "answered while the walk waited")
             ~source:QT.Human_operator
             ()
         with
         | Ok _ ->
           await_condition
             ~clock
             ~failure:"the judge of an answered approval went on waiting for a seat"
             (fun () -> Option.is_some !finish_outcome);
           check int "the walk left the account's line" 0
             (Slot_scheduler.snapshot seats).Slot_scheduler.queue_length
         | Error error -> fail (Q.resolve_error_to_string error));
       check int "no client ran for an answered approval" 0 !ran;
       check bool "no summary was delivered" false !delivered;
       check bool
         "an answered approval is conclusive for owner cleanup"
         true
         (match !finish_outcome with
          | Some Worker.Conclusive_terminalization -> true
          | Some Worker.Terminalization_persistence_uncertain
          | Some Worker.Terminalization_identity_unbound
          | Some Worker.Terminalization_rejected
          | None -> false);
       check bool
         "the answered approval did not come back to the queue"
         true
         (Option.is_none (Q.For_testing.get_pending_entry_unchecked ~id:entry.id)))
;;

let test_a_held_http_lane_settles_without_a_request () =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir "hitl-http-held" @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       let server = F.start_server ~sw ~net ~clock (F.Reply "never-requested") in
       let runtime = runtime_exn "stub-http.gpt-5.4" in
       let held_slot = "hitl-held" in
       publish_lane
         ~runtime_observations:
           [ ( held_slot
             , { Runtime_exact_output_registry.candidate =
                   runtime.Runtime_instance.candidate_backpressure
               ; quota_scope = Runtime_instance.quota_scope_of_runtime runtime
               ; window = None
               } ) ]
         [ held_slot ]
         (F.resolver_snapshot ~source:"hitl held http lane"
            [ { id = held_slot; base_url = server.base_url } ]);
       with_stated_reset runtime @@ fun () ->
       let entry = pending_entry ~base_path () in
       let prepared = prepare_exn entry in
       check (list string) "a held slot stays in the walk's list" [ held_slot ]
         (Worker.For_testing.slot_ids prepared);
       Worker.For_testing.execute_prepared_flow_with_queue_ops
         ~queue_ops:(exact_queue_ops ())
         ~net
         ~clock
         ~on_summary:(fun _ -> fail "a held lane delivered a summary")
         prepared
       |> require_executed;
       check int "the held slot received no request" 0 (F.post_count server);
       let call_id =
         check_settled_as_held ~id:entry.id ~expected_slot:held_slot
           ~failure:"a held HTTP lane must settle the entry as an execution failure"
       in
       check bool "the settled identity was never dispatched" true
         (Astring.String.is_prefix ~affix:"held-hitl-" call_id))
;;


(* The metric label text is the contract with anything reading the
   [HitlSummaryOutcomes] counter, so this suite keeps its own copy of every
   pair and checks the module still spells them the same way.

   [pinned_label] is deliberately an exhaustive match rather than a lookup:
   a variant added to [flow_outcome] stops this file from compiling until
   someone decides what the new branch is called on the wire. The list below
   is not enforced the same way -- nothing makes you append to it -- but the
   compile error lands first, which is where both get noticed. *)
let pinned_label : Worker.flow_outcome -> string = function
  | Ok_summary -> "ok_summary"
  | Ok_summary_cli -> "ok_summary_cli"
  | Source_resolved -> "exact_source_resolved"
  | Identity_unbound -> "exact_identity_unbound"
  | Identity_unbound_source_changed -> "exact_identity_unbound_source_changed"
  | Terminal_sync_unconfirmed -> "exact_terminal_sync_unconfirmed"
  | Terminal_persistence_failure -> "exact_terminal_persistence_failure"
  | Terminal_rejected -> "exact_terminal_rejected"
  | Provenance_mismatch -> "exact_provenance_mismatch"
  | Domain_invalid_output -> "exact_domain_invalid_output"
  | Attempt_replay -> "exact_attempt_replay"
  | Attempt_start_failed -> "exact_attempt_start_failed"
  | Measurement_start_failed -> "exact_measurement_start_failed"
  | Measurement_callback_failed -> "exact_measurement_callback_failed"
  | Candidates_exhausted -> "exact_candidates_exhausted"
  | Bind_failed -> "exact_bind_failed"
  | Release_failed -> "exact_release_failed"
  | Execution_failed -> "exact_execution_failed"
  | Cli_slots_exhausted -> "exact_cli_slots_exhausted"
  | Slots_held -> "exact_slots_held"
  | Cancellation -> "exact_cancellation"
  | Cancellation_settlement_failed -> "exact_cancellation_settlement_failed"
  | Crashed -> "crashed"
;;

let all_outcomes =
  Worker.
    [ Ok_summary
    ; Ok_summary_cli
    ; Source_resolved
    ; Identity_unbound
    ; Identity_unbound_source_changed
    ; Terminal_sync_unconfirmed
    ; Terminal_persistence_failure
    ; Terminal_rejected
    ; Provenance_mismatch
    ; Domain_invalid_output
    ; Attempt_replay
    ; Attempt_start_failed
    ; Measurement_start_failed
    ; Measurement_callback_failed
    ; Candidates_exhausted
    ; Bind_failed
    ; Release_failed
    ; Execution_failed
    ; Cli_slots_exhausted
    ; Slots_held
    ; Cancellation
    ; Cancellation_settlement_failed
    ; Crashed ]
;;

let test_outcome_labels_are_stable () =
  Alcotest.(check int)
    "every flow_outcome is listed"
    23
    (List.length all_outcomes);
  List.iter
    (fun outcome ->
       let expected = pinned_label outcome in
       Alcotest.(check string)
         (Printf.sprintf "label for %s" expected)
         expected
         (Worker.outcome_label outcome))
    all_outcomes
;;

let test_outcome_labels_are_distinct () =
  let labels = List.sort_uniq String.compare (List.map pinned_label all_outcomes) in
  Alcotest.(check int)
    "no two outcomes share a label"
    (List.length all_outcomes)
    (List.length labels)
;;

(* ── Immutable judge original ──────────────────── *)

let original_fields =
  [ "schema", `String Original.schema
  ; "approval_id", `String "approval-1"
  ; "input_hash", `String "hash-1"
  ; "sequence", `Int 3
  ; "system_prompt", `String "judge this"
  ; "output_contract", `String "answer with the schema"
  ; "context_bundle", `Assoc [ "task", `String "t-1"; "facts", `List [ `Int 1 ] ]
  ]
;;

let original_of_fields fields =
  match Original.of_json (`Assoc fields) with
  | Ok original -> original
  | Error detail -> Alcotest.fail detail
;;

let test_judge_original_round_trips_and_ignores_key_order () =
  let original = original_of_fields original_fields in
  (match Original.of_json (Original.to_json original) with
   | Ok again ->
     check bool "decoding what was encoded gives the same original" true
       (Original.to_json again = Original.to_json original)
   | Error detail -> Alcotest.fail detail);
  let digest value =
    match Original.digest value with
    | Ok digest -> digest
    | Error detail -> Alcotest.fail detail
  in
  check string "the digest does not depend on the key order read"
    (digest original)
    (digest (original_of_fields (List.rev original_fields)));
  check int "a judgment request is three messages" 3 (List.length (Original.messages original));
  let with_context context =
    original_of_fields
      (("context_bundle", context) :: List.remove_assoc "context_bundle" original_fields)
  in
  let nested_left =
    with_context
      (`Assoc
         [ "z", `Assoc [ "b", `Float 1.0; "a", `String "exact text\n" ]
         ; "a", `List [ `String "second"; `String "first" ]
         ])
  in
  let nested_right =
    with_context
      (`Assoc
         [ "a", `List [ `String "second"; `String "first" ]
         ; "z", `Assoc [ "a", `String "exact text\n"; "b", `Int 1 ]
         ])
  in
  check (list string) "nested key and numeric forms preserve exact message bytes"
    (original_message_texts nested_left) (original_message_texts nested_right);
  check string "equivalent nested originals retain the same digest"
    (digest nested_left) (digest nested_right);
  let reordered_array =
    with_context
      (`Assoc
         [ "a", `List [ `String "first"; `String "second" ]
         ; "z", `Assoc [ "a", `String "exact text\n"; "b", `Int 1 ]
         ])
  in
  check bool "array order remains part of model input" true
    (original_message_texts nested_left <> original_message_texts reordered_array)
;;

let test_judge_original_refuses_loose_shapes () =
  let refused label json =
    match Original.of_json json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (label ^ " must be refused")
  in
  refused "an extra field" (`Assoc (("extra", `Null) :: original_fields));
  refused "a missing field" (`Assoc (List.remove_assoc "input_hash" original_fields));
  refused "another schema"
    (`Assoc (("schema", `String "keeper.hitl-judge-original.v0") :: List.remove_assoc "schema" original_fields));
  refused "a blank approval id"
    (`Assoc (("approval_id", `String " ") :: List.remove_assoc "approval_id" original_fields));
  refused "a negative sequence"
    (`Assoc (("sequence", `Int (-1)) :: List.remove_assoc "sequence" original_fields));
  refused "not an object" (`List []);
  refused "duplicate nested context keys"
    (`Assoc
       (("context_bundle", `Assoc [ "same", `Int 1; "same", `Int 2 ])
        :: List.remove_assoc "context_bundle" original_fields));
  refused "non-finite context number"
    (`Assoc
       (("context_bundle", `Assoc [ "number", `Float Float.nan ])
        :: List.remove_assoc "context_bundle" original_fields))
;;

let () =
  run
    "Hitl_summary_worker"
    [ ( "domain"
      , [ test_case "typed judgments" `Quick test_parse_typed_judgments
        ; test_case "invalid judgment fails loud" `Quick test_invalid_judgment_fails_loud
        ; test_case "exact context bundle" `Quick test_context_bundle_is_exact
        ; test_case "host context identifies registered clone" `Quick
            test_host_context_identifies_registered_clone_and_destination_state
        ; test_case "host context reads repositories from remote syntax and gh --repo" `Quick
            test_host_context_reads_repositories_from_remote_syntax_and_gh_repo_flag
        ; test_case "host context reports missing task link" `Quick
            test_host_context_reports_a_missing_durable_task_link
        ; test_case "the judge is not shown the Keeper's reasoning" `Quick
            test_the_judge_is_not_shown_the_keepers_reasoning
        ; test_case "the judge sees what the box refused" `Quick
            test_the_judge_sees_what_the_box_refused
        ; test_case "a turn without reasoning reports nothing cut" `Quick
            test_a_turn_without_reasoning_reports_nothing_cut
        ; test_case "a context of another shape is carried through" `Quick
            test_a_context_of_another_shape_is_carried_through
        ; test_case "the newest reasoning can be kept" `Quick
            test_the_newest_reasoning_can_be_kept
        ; test_case "the budget keeps the newest, not the first" `Quick
            test_the_budget_keeps_the_newest_not_the_first
        ; test_case
            "missing context is reported as partial"
            `Quick
            test_missing_context_is_reported_as_partial
        ; test_case
            "missing context does not change flow admission"
            `Quick
            test_missing_context_does_not_change_flow_admission
        ; test_case
            "closed nonhierarchical schema"
            `Quick
            test_schema_is_closed_nonhierarchical_contract
        ; test_case
            "JSON-syntax request is prompt-only and carries canonical schema"
            `Quick
            test_json_syntax_request_is_prompt_only_and_carries_canonical_domain_schema
        ; test_case
            "HITL flow takes a freed permit between an interactive turn and background work"
            `Quick
            test_hitl_flow_takes_a_freed_permit_between_an_interactive_turn_and_background_work
        ; test_case
            "prompt is registry-owned"
            `Quick
            test_judge_effect_prompt_comes_from_registry
        ] )
    ; ( "production exact flow"
      , [ test_case
            "order completion and replay"
            `Quick
            test_flow_order_completion_and_replay
        ; test_case
            "pre-dispatch failure advances to AGENT_CORE successor"
            `Quick
            test_predispatch_failure_advances_only_to_agent_core_successor
        ; test_case
            "JSON-syntax candidate admits without structured capability"
            `Quick
            test_json_syntax_candidate_is_admitted_without_structured_capability
        ; test_case
            "between-candidate cancellation terminalizes released identity"
            `Quick
            test_cancellation_between_candidates_terminalizes_released_identity
        ; test_case
            "visible bind blocks dispatch"
            `Quick
            test_visible_bind_blocks_dispatch
        ; test_case
            "visible advance blocks successor"
            `Quick
            test_visible_advance_blocks_successor
        ; test_case
            "visible completion blocks Gate delivery"
            `Quick
            test_visible_completion_blocks_gate_delivery
        ; test_case
            "completion identity conflict stays deterministic"
            `Quick
            test_completion_identity_conflict_stays_deterministic
        ; test_case
            "flow execution failure quarantines and allows successor"
            `Quick
            test_flow_execution_failure_quarantines_and_allows_successor
        ; test_case
            "manual resolution race is conclusive"
            `Quick
            test_manual_resolution_race_is_conclusive
        ; test_case
            "post-dispatch cancellation is terminal"
            `Quick
            test_cancellation_after_dispatch_is_terminal
        ; test_case
            "spawn preserves cancellation origin backtrace"
            `Quick
            test_spawn_preserves_cancellation_origin_backtrace
        ; test_case
            "pre-bind cancellation withholds production Gate drain"
            `Quick
            test_prebind_cancellation_withholds_production_gate_drain
        ; test_case
            "bound cancellation cleanup uncertainty preserves origin"
            `Quick
            test_bound_cancellation_cleanup_uncertainty_preserves_origin
        ; test_case
            "pre-worker start failure preserves unbound pending"
            `Quick
            test_pre_worker_start_failure_preserves_unbound_pending
        ; test_case
            "worker start survives Keeper turn stop"
            `Quick
            test_detached_worker_start_survives_keeper_turn_stop
        ; test_case
            "visible uncertainty withholds production drain"
            `Quick
            test_visible_uncertainty_withholds_production_drain
        ; test_case
            "a full disk leaves the approval to the next start"
            `Quick
            test_a_full_disk_leaves_the_approval_to_the_next_start
        ; test_case
            "a judge that raises leaves its approval marked"
            `Quick
            test_a_judge_that_raises_leaves_its_approval_marked
        ; test_case
            "same-owner workers run in parallel within the bound"
            `Quick
            test_same_owner_workers_run_in_parallel_with_bound
        ; test_case
            "concurrent owner recovery drains only the completed owner"
            `Quick
            test_concurrent_owner_recovery_drains_only_completed_owner
        ; test_case
            "Require_human head does not stop owner drain"
            `Quick
            test_require_human_head_does_not_stop_owner_drain
        ; test_case
            "orphaned start reservation recovers a worker on restart"
            `Quick
            test_orphaned_start_reservation_recovers_a_worker
        ] )
    ; ( "cli_lane_slots"
      , [ test_case
            "a cli bind rejection stops the walk"
            `Quick
            test_a_cli_bind_rejection_stops_the_walk
        ; test_case
            "a source resolved before the cli bind is conclusive"
            `Quick
            test_a_source_resolved_before_the_cli_bind_is_conclusive
        ; test_case
            "a cli slot answers after catalog exhaustion"
            `Quick
            (fun () -> test_cli_slot_answers_after_catalog_exhaustion ())
        ; test_case "CLI-only Host Gate completes its durable judgment" `Quick
            (fun () -> test_cli_slot_answers_after_catalog_exhaustion ~cli_only:true ())
        ; test_case "an invalid provider response runs the CLI slot" `Quick
            test_invalid_provider_response_runs_cli
        ; test_case
            "the cli walk advances past domain-invalid output"
            `Quick
            test_cli_walk_advances_past_domain_invalid_output
        ; test_case
            "quota ordering preserves durable CLI dispatch identities"
            `Quick
            test_cli_quota_order_keeps_durable_dispatch_identity
        ; test_case
            "cli exhaustion quarantines the last cli identity"
            `Quick
            test_cli_walk_exhaustion_quarantines_the_last_cli_identity
        ; test_case "a held cli slot settles without a call" `Quick
            test_a_held_cli_slot_settles_without_a_call
        ; test_case "held cli slots settle the catalog binding" `Quick
            test_held_cli_slots_settle_the_catalog_binding
        ; test_case "a released cli identity settles with its own cause" `Quick
            test_a_released_cli_identity_settles_with_its_own_cause
        ; test_case "a row waits for a person while its walk waits for a seat" `Quick
            test_a_row_waits_for_a_person_while_its_walk_waits_for_a_seat
        ; test_case "a held HTTP lane settles without a request" `Quick
            test_a_held_http_lane_settles_without_a_request
        ] )
    ; ( "flow_outcome_labels"
      , [ test_case
            "every outcome keeps its metric label"
            `Quick
            test_outcome_labels_are_stable
        ; test_case
            "no two outcomes share a label"
            `Quick
            test_outcome_labels_are_distinct
        ] )
    ; ( "run_registry_outcome"
      , [ test_case
            "an observed summary earns Succeeded"
            `Quick
            test_observed_summary_earns_succeeded
        ; test_case
            "a missing summary earns Failed"
            `Quick
            test_missing_summary_earns_failed
        ; test_case
            "a missing summary reports the branch it died on"
            `Quick
            test_missing_summary_reports_the_last_branch
        ; test_case
            "a resolved source ends without a judgment failure"
            `Quick
            test_resolved_source_is_not_a_judgment_failure
        ; test_case
            "source resolution preserves an earlier failure"
            `Quick
            test_source_resolution_preserves_prior_failure
        ] )
    ; ( "judge_original"
      , [ test_case
            "round trips and ignores key order"
            `Quick
            test_judge_original_round_trips_and_ignores_key_order
        ; test_case
            "refuses loose shapes"
            `Quick
            test_judge_original_refuses_loose_shapes
        ] )
    ]
;;
