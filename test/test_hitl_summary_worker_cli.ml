open Alcotest
open Test_hitl_summary_worker_fixture

module F = Exact_output_fixture

module Q = Masc.Keeper_approval_queue
module QT = Keeper_approval_queue_rules_types

module Worker = Masc.Hitl_summary_worker
module Request = Masc.Hitl_summary_request
module Runs = Masc.Exact_lane_run_registry

module Original = Masc.Hitl_judge_original
module Slot_scheduler = Llm_provider.Slot_scheduler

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
       let expected_prompt =
         Original.canonical_output_contract () ^ "\n\n"
         ^ Yojson.Safe.to_string (context_bundle entry)
         ^ "\n\n" ^ judge_schema_instruction ()
       in
       let seen_runtime = ref None in
       let runner ~runtime:{Runtime_instance.id=runtime_id;_} ~system_prompt:_ ~output_schema:_ ~prompt =
         seen_runtime := Some runtime_id;
         check string "CLI prompt carries the contract and context plus the Core schema contract"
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

(* A workspace whose approvals are judged by one client. *)
let with_client_judge name f =
  run_eio @@ fun ~sw ~net ~clock ->
  with_temp_dir name @@ fun base_path ->
  Fun.protect
    ~finally:Q.For_testing.reset_runtime_state
    (fun () ->
       install_queue base_path;
       Prompt_registry.set_markdown_dir
         (Masc_test_deps.source_path "config/prompts");
       with_cli_runtimes @@ fun () ->
       publish_unreachable_lane_with_cli ~cli_only:true
         ~official_clients:[ cli_primary ]
         ~source:name ();
       f ~sw ~net ~clock ~base_path)
;;

(* What the judge's model is told, and what it is asked about [entry]. Its answer decides. *)
let sent_about ~net ~clock entry =
  let sent = ref None in
  let runner ~runtime:_ ~system_prompt ~output_schema:_ ~prompt =
    sent := Some (system_prompt, prompt);
    Ok (Yojson.Safe.to_string (judgment_json "approve"))
  in
  let judgment = ref None in
  Worker.For_testing.execute_prepared_flow_with_queue_ops
    ~queue_ops:(exact_queue_ops ())
    ~cli_runner:runner
    ~net
    ~clock
    ~on_summary:(fun (summary : QT.hitl_context_summary) -> judgment := Some summary.judgment)
    (prepare_exn entry)
  |> require_executed;
  (match !judgment with
   | Some QT.Approve -> ()
   | Some _ | None -> fail "the model's answer did not decide");
  match !sent with
  | Some sent -> sent
  | None -> fail "the judge was not asked"
;;

(* It stands between the contract of the answer and the schema, a blank line apart. *)
let question_in asked =
  match Astring.String.cuts ~sep:"\n\n" asked with
  | _ :: question :: _ :: _ -> Yojson.Safe.from_string question
  | [] | [ _ ] | [ _; _ ] -> fail "the client was asked nothing between contract and schema"
;;

(* A judge that is not shown a field reads nothing of it, not even its name. *)
let test_a_field_is_explained_where_the_question_has_it () =
  with_client_judge "hitl-cli-field"
  @@ fun ~sw:_ ~net ~clock ~base_path ->
  let text_for entry = fst (sent_about ~net ~clock entry) in
  let where_told_more entry =
    Masc_test_deps.with_judges_told_more (fun () -> text_for entry)
  in
  let holds affix text = Astring.String.is_infix ~affix text in
  let explained field ~slot ~told ~untold =
    let name = "`" ^ field ^ "`" and meaning = Prompt_registry.get_prompt slot in
    check bool (slot ^ " names its field") true (holds name meaning);
    check bool ("what " ^ field ^ " means, for a question that has it") true
      (holds meaning told);
    check bool ("nothing of " ^ field ^ ", for a question that does not") false
      (holds name untold)
  in
  let shipped = text_for (pending_entry ~input_tag:"as shipped" ~base_path ()) in
  explained Masc.Keeper_gate.destination_key ~slot:Prompt_names.judge_destination
    ~told:
      (text_for
         (pending_entry ~destination:(`Assoc [ "place", `String "masc" ]) ~base_path ()))
    ~untold:shipped;
  let turn = Masc_test_deps.Judge_turn.capture ~base_path ~keeper_name:"keeper" in
  let undeclared =
    where_told_more (pending_entry ~turn ~input_tag:"no declaration" ~base_path ())
  in
  explained Masc.Keeper_gate.returned_key ~slot:Prompt_names.judge_effect_results
    ~told:undeclared ~untold:shipped;
  (* Nothing is missing before the first call, so its judge is not told that it is. *)
  check string "the first call of a turn is judged by the same text" undeclared
    (where_told_more
       (pending_entry
          ~turn:(Masc_test_deps.Judge_turn.first_call ~base_path ~keeper_name:"keeper")
          ~input_tag:"first call" ~base_path ()));
  (* These list no call either, and one has ended. *)
  List.iter
    (fun (label, turn) ->
       check bool (label ^ ": the results are said to be missing") true
         (holds
            (Prompt_registry.get_prompt Prompt_names.judge_effect_results_unseen)
            (where_told_more (pending_entry ~turn ~input_tag:label ~base_path ()))))
    [ "saved before the operator allowed it", Masc_test_deps.Judge_turn.saved_before ()
    ; ( "behind a call too long to be listed"
      , Masc_test_deps.Judge_turn.behind_a_long_call ~base_path ~keeper_name:"keeper" )
    ];
  declare_keeper ~base_path ~instructions:"Host the evening show." "declared";
  explained Request.instructions_key ~slot:Prompt_names.judge_keeper_instructions
    ~told:(where_told_more (pending_entry ~keeper_name:"declared" ~base_path ()))
    ~untold:undeclared
;;

(* Turning the automatic judge on sends its model the call and the conversation. The model
   can belong to another provider than the Keeper's, so the rest goes there only when the
   operator says so as well. *)
let test_the_judge_is_sent_more_only_where_the_operator_says_so () =
  with_client_judge "hitl-cli-told-more"
  @@ fun ~sw:_ ~net ~clock ~base_path ->
  let keeper_name = "host"
  and instructions = "Host the evening show." in
  declare_keeper ~base_path ~instructions keeper_name;
  let turn = Masc_test_deps.Judge_turn.capture ~base_path ~keeper_name in
  let waiting input_tag =
    Masc_test_deps.with_judges_told_more (fun () ->
      pending_entry ~turn ~keeper_name ~input_tag ~base_path ())
  in
  let check_sent entry ~reads_results ~expected ~explains_results =
    let system, asked = sent_about ~net ~clock entry in
    let question = question_in asked in
    check (option yojson) "the declared instructions"
      (if reads_results then Some (`Assoc [ "keeper", `String instructions ]) else None)
      (Request.instructions_told question);
    check (option yojson) "the permitted turn, including its omission count"
      (Some expected) (Request.request_context_told question);
    let slot =
      if explains_results
      then Prompt_names.judge_effect_results
      else Prompt_names.judge_effect_results_unseen
    in
    check bool "the explanation matches the calls that were sent" true
      (Astring.String.is_infix ~affix:(Prompt_registry.get_prompt slot) system);
    asked
  in
  let check_results input_tag ~reads_results =
    check_sent (waiting input_tag) ~reads_results ~explains_results:reads_results
      ~expected:(Masc_test_deps.Judge_turn.expected ~reads_results)
  in
  Masc_test_deps.with_judges_told_more (fun () ->
    let first = check_results "still enabled" ~reads_results:true in
    let second = check_results "the next call of the turn" ~reads_results:true in
    (* A provider whose cache goes by the start of a text reads the turn from there. *)
    let rec same i =
      if i < String.length first && i < String.length second && Char.equal first.[i] second.[i]
      then same (i + 1)
      else i
    in
    check bool "two questions of one turn are the same up to its last call" true
      (Astring.String.is_infix ~affix:"recent page" (String.sub first 0 (same 0)));
    let turn, expected = Masc_test_deps.Judge_turn.media () in
    ignore
      (check_sent (pending_entry ~turn ~keeper_name ~input_tag:"attachment" ~base_path ())
         ~reads_results:true ~explains_results:false ~expected
       : string));
  ignore (check_results "permission withdrawn while pending" ~reads_results:false : string)
;;

(* The row keeps no copy of the instructions and their file can change, so the
   record of the run is where a verdict leads back to what the judge read. *)
let check_run_record ~sw ~clock ~base_path ~keeper_name ~reads_results =
  let declare instructions = declare_keeper ~base_path ~instructions keeper_name in
  declare "Host the evening show.";
  let turn = Masc_test_deps.Judge_turn.capture ~base_path ~keeper_name in
  let entry =
    Masc_test_deps.with_judges_told_more (fun () ->
      pending_entry ~turn ~keeper_name ~base_path ())
  in
  let asked = ref "" in
  let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt =
    asked := prompt;
    declare "Host the late show.";
    Ok (Yojson.Safe.to_string (judgment_json "approve"))
  in
  let finished = ref false in
  (match
     Worker.For_testing.spawn_with_queue_ops
       ~queue_ops:(exact_queue_ops ())
       ~cli_runner:runner
       ~sw
       ~entry
       ~on_summary:ignore
       ~on_finish:(fun (_ : Worker.finish_outcome) -> finished := true)
       ()
   with
   | Ok Worker.Worker_forked -> ()
   | Error detail -> fail detail);
  await_condition ~clock ~failure:"the judge did not finish" (fun () -> !finished);
  let runs = Runs.global () in
  let recorded (run : Runs.run) =
    if String.equal run.actor keeper_name
    then
      Runs.get runs ~run_id:run.run_id
      |> Option.map (fun (run : Runs.run) ->
        let (Runs.Exact_input payload) = run.input in
        ( Yojson.Safe.Util.member Request.instructions_key payload
        , Request.request_context_told payload ))
    else None
  in
  check bool "the judge reads the text of the moment it is asked" reads_results
    (Astring.String.is_infix ~affix:"Host the evening show." !asked);
  let told =
    if reads_results then `Assoc [ "keeper", `String "Host the evening show." ] else `Null
  in
  check (list (pair yojson (option yojson))) "the evidence actually shown to the judge"
    [ told, Some (Masc_test_deps.Judge_turn.expected ~reads_results) ]
    (List.filter_map recorded (Runs.list_runs runs))
;;

let test_a_run_records_the_instructions_that_the_judge_read () =
  with_client_judge "hitl-cli-record"
  @@ fun ~sw ~net:_ ~clock ~base_path ->
  let run = check_run_record ~sw ~clock ~base_path in
  run ~keeper_name:"recorded-basic" ~reads_results:false;
  Masc_test_deps.with_judges_told_more (fun () ->
    run ~keeper_name:"recorded-host" ~reads_results:true)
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

(* A slot whose provider stated a time is not called, and the entry settles as
   that slot, called and refused for its account, would have left it --
   quarantined as an execution failure. Settling through an unbound entry would
   instead stop it as identity unbound and withhold the owner's drain. *)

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

let suites =
  [ ( "cli_lane_slots"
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
      ; test_case "a field is explained where the question has it" `Quick
            test_a_field_is_explained_where_the_question_has_it
      ; test_case "the judge is sent more only where the operator says so" `Quick
          test_the_judge_is_sent_more_only_where_the_operator_says_so
      ; test_case "a run records the instructions that the judge read" `Quick
            test_a_run_records_the_instructions_that_the_judge_read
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
  ]
