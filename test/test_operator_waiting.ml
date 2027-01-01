(* What begins to wait for the operator reaches the desktop of the server's
   host: which waits count, that a start tells nothing, and the notice's words,
   click target and removal. *)

open Alcotest
open Masc
module Fixture = Masc_test_rbac_fixture
module Queue = Keeper_approval_queue
module Waiting = Server_operator_waiting

let operator_keeper = "asker"
let person_keeper = "worker-keeper"

(* Long enough for a fiber to wake on an idle machine. *)
let signal_wait_s = 5.0

(* How long a case listens to show that nothing was told. *)
let quiet_wait_s = 0.5

let ok show = function
  | Ok value -> value
  | Error error -> fail (show error)
;;

let change_name change =
  let began, item =
    match change with
    | Waiting.Began item -> "began", item
    | Waiting.Ended item -> "ended", item
  in
  let of_item =
    match item with
    | Waiting.Installation_question { declaration_id; ask_id; _ } ->
      Printf.sprintf "addon %s/%s" declaration_id ask_id
    | Waiting.Question { ask_id; keeper_name; prompts } ->
      Printf.sprintf "question %s of %s: %s" ask_id keeper_name (String.concat "|" prompts)
    | Waiting.Held_tool_call { approval_id; keeper_name; tool_name } ->
      Printf.sprintf "tool call %s of %s: %s" approval_id keeper_name tool_name
    | Waiting.Gate_request { approval_id; keeper_name; tool_name; _ } ->
      Printf.sprintf "gate request %s of %s: %s" approval_id keeper_name tool_name
    | Waiting.Goal_confirmation { goal_id; title } -> Printf.sprintf "goal %s: %s" goal_id title
  in
  began ^ " " ^ of_item
;;

(* An installation with an operator's Keeper and a person's, its Gate queue
   loaded as a starting server loads it. *)
let with_workspace ?(operator_keepers = [ operator_keeper ]) f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Unix.realpath (Filename.temp_dir "operator-waiting-" "") in
  let goal_hook = Atomic.get Workspace_hooks.on_goal_projection_mutation_fn in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.on_goal_projection_mutation_fn goal_hook;
      Queue.For_testing.reset_runtime_state ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       Fixture.with_fixture ~base_path ~operator_keepers (fun t ->
         Fixture.create_person_keeper t ~owner:t.worker_user_id ~keeper_id:"keeper-w"
           ~engine_name:person_keeper;
         let config = Workspace.default_config base_path in
         ignore (Workspace.init config ~agent_name:None);
         Queue.For_testing.reset_runtime_state ();
         ignore
           (Queue.install_persistence ~base_path
            |> ok Keeper_approval_queue_result.install_error_to_string);
         Server_dashboard_http.install_goal_projection_observer ();
         f ~clock:(Eio.Stdenv.clock env) ~base_path ~config))
;;

let watching ~clock ~config f =
  let told = Eio.Stream.create max_int in
  let take_within seconds =
    Eio.Time.with_timeout clock seconds (fun () -> Ok (change_name (Eio.Stream.take told)))
  in
  Eio.Switch.run @@ fun sw ->
  Waiting.install ~sw ~config ~tellers:[ Eio.Stream.add told ];
  let expect label expected =
    match take_within signal_wait_s with
    | Ok change -> check string label expected change
    | Error `Timeout -> failf "%s: nothing was told" label
  in
  let expect_quiet label =
    match take_within quiet_wait_s with
    | Ok change -> failf "%s: told %s" label change
    | Error `Timeout -> ()
  in
  f ~expect ~expect_quiet
;;

let ask ~base_path ~keeper_name ask_id =
  let question =
    Keeper_ask.question ~question_id:"q1" ~header:"Route" ~prompt:"Which way?" ~choices:[]
      ~mode:Keeper_ask.Single ~free_text:(Keeper_ask.Free_text_allowed { hint = None })
    |> ok Keeper_ask.invalid_question_to_string
  in
  let continuation = ok Fun.id (Keeper_continuation_channel.dashboard ~thread_id:"thread-1") in
  Keeper_ask.ask ~ask_id ~keeper_name ~questions:[ question ] ~continuation ~asked_at:1000.0 ()
  |> ok Keeper_ask.invalid_ask_to_string
  |> Keeper_ask_store.record_ask ~base_path
  |> ok Fun.id
;;

let test_shared_id_in_different_journals () =
  let other = "second-asker" and id = "shared" in
  with_workspace ~operator_keepers:[ operator_keeper; other ] @@ fun ~clock ~base_path ~config ->
  ask ~base_path ~keeper_name:operator_keeper id;
  watching ~clock ~config @@ fun ~expect ~expect_quiet ->
  ask ~base_path ~keeper_name:other id;
  expect "new question in the second journal" "began question shared of second-asker: Which way?";
  Keeper_ask_store.withdraw ~base_path ~keeper_name:operator_keeper ~ask_id:id
    ~reason:"no longer needed" ~now:1100.0
  |> ok Keeper_ask_store.withdraw_failure_to_string;
  expect "only the first question was withdrawn" "ended question shared of asker: Which way?";
  expect_quiet "the second question is still open"
;;

let test_a_question_is_told_from_the_asking_to_its_end () =
  with_workspace @@ fun ~clock ~base_path ~config ->
  ask ~base_path ~keeper_name:operator_keeper "ask-before";
  watching ~clock ~config @@ fun ~expect ~expect_quiet ->
  ask ~base_path ~keeper_name:person_keeper "ask-of-a-person";
  expect_quiet "a question open at the start, and one of a person's Keeper";
  ask ~base_path ~keeper_name:operator_keeper "ask-1";
  expect "asked" "began question ask-1 of asker: Which way?";
  Keeper_ask_store.withdraw ~base_path ~keeper_name:operator_keeper ~ask_id:"ask-1"
    ~reason:"no longer needed" ~now:1100.0
  |> ok Keeper_ask_store.withdraw_failure_to_string;
  expect "withdrawn" "ended question ask-1 of asker: Which way?";
  expect_quiet "nothing else changed"
;;

let test_installation_waits_have_distinct_destinations () =
  with_workspace @@ fun ~clock ~base_path:_ ~config ->
  let store = Lane_addon_store.of_config config in
  let question =
    Keeper_ask.question ~question_id:"q1" ~header:"Topic" ~prompt:"Private source"
      ~choices:[] ~mode:Keeper_ask.Single ~free_text:(Keeper_ask.Free_text_allowed { hint = None })
    |> ok Keeper_ask.invalid_question_to_string in
  let record declaration_id =
    Lane_addon_asks.ask ~declaration_id ~ask_id:"same" ~title:"Course" ~questions:[question]
      ~asked_at:1000. () |> ok Fun.id |> Lane_addon_asks.record store |> ok Fun.id |> ignore in
  watching ~clock ~config @@ fun ~expect ~expect_quiet ->
  record "a";
  expect "first installation" "began addon a/same";
  record "b";
  expect "unrelated question" "began addon b/same";
  let waits () = Waiting.current ~config Waiting.Installation_questions |> ok Fun.id in
  (match List.map Waiting.notice (waits ()) with
   | [a; b] ->
     check bool "the notices open different questions" true (a.path <> b.path && a.topic <> b.topic);
     List.iter (fun (notice : Waiting.notice) ->
       check string "the installation names the notice" "Course" notice.title;
       check string "only the count is sent, without the question" "질문 1개가 도착했어요." notice.body)
       [a; b]
   | _ -> fail "lost a pending question");
  ignore (Lane_addon_asks.withdraw store ~declaration_id:"a" ~ask_id:"same" ~reason:"withdrawn" ~now:1001.
    |> ok Fun.id);
  expect "only this installation closes" "ended addon a/same";
  match waits () with
  | [Waiting.Installation_question {declaration_id = "b"; _}] -> expect_quiet "the second question stays open"
  | _ -> fail "the open installation is missing"
;;

(* A push service that never answers keeps its teller in one call; the
   desktop is told anyway. *)
let test_a_stuck_teller_holds_back_no_other () =
  with_workspace @@ fun ~clock ~base_path ~config ->
  let told = Eio.Stream.create max_int in
  Eio.Switch.run @@ fun sw ->
  let stuck (_ : Waiting.change) = Eio.Fiber.await_cancel () in
  Waiting.install ~sw ~config ~tellers:[ stuck; Eio.Stream.add told ];
  ask ~base_path ~keeper_name:operator_keeper "ask-1";
  match
    Eio.Time.with_timeout clock signal_wait_s (fun () -> Ok (change_name (Eio.Stream.take told)))
  with
  | Ok change -> check string "told past the stuck teller" "began question ask-1 of asker: Which way?" change
  | Error `Timeout -> fail "a stuck teller held back the other"
;;

let test_a_held_tool_call_is_told_until_it_is_decided () =
  with_workspace @@ fun ~clock ~base_path ~config ->
  watching ~clock ~config @@ fun ~expect ~expect_quiet:_ ->
  let registry = Keeper_tool_approval_registry.shared () in
  Eio.Switch.run @@ fun sw ->
  Eio.Fiber.fork ~sw (fun () ->
    ignore
      (Keeper_tool_approval_registry.await ~base_path registry ~clock ~on_registered:ignore
         ~keeper_name:operator_keeper ~tool_call_id:"call-1" ~approval_id:"approval-1"
         ~tool_name:"deploy" ~args:"{}" ~question:"Deploy?" ~because:"policy"
         ~timeout_sec:signal_wait_s));
  expect "held" "began tool call approval-1 of asker: deploy";
  check bool "the wait is answered" true
    (Keeper_tool_approval_registry.settle ~base_path registry ~keeper_name:operator_keeper
       ~tool_call_id:"call-1" ~approval_id:"approval-1" Keeper_tool_approval_registry.Approve);
  expect "decided" "ended tool call approval-1 of asker: deploy"
;;

let submit ?(keeper_name = operator_keeper) ?input ~base_path tool_name =
  let input =
    Option.value input ~default:(`Assoc [ "call", `String tool_name ])
  in
  let submission : Keeper_approval_queue_result.pending_submission =
    Queue.submit_pending ~keeper_name ~tool_name
      ~input ~call_summary:None ~base_path
      ~origin:Keeper_approval_origin.unavailable ()
    |> ok Keeper_approval_queue_result.storage_error_to_string
  in
  submission.approval_id
;;

let test_a_gate_request_is_told_when_no_judge_takes_it () =
  with_workspace @@ fun ~clock ~base_path ~config ->
  let set_workspace_lane mode = ignore (ok Fun.id (Keeper_gate_mode.set config ~actor:"operator" mode)) in
  set_workspace_lane Keeper_gate_mode.Auto_judge;
  ignore
    (ok Fun.id (Keeper_gate_mode.set_external config ~actor:"operator" Keeper_gate_mode.Manual));
  watching ~clock ~config @@ fun ~expect ~expect_quiet ->
  let for_the_judge = submit ~base_path "filesystem_write" in
  expect_quiet "a request the Auto Judge takes";
  let external_call = submit ~base_path Keeper_identity_gate.gate_operation in
  expect "a call to an external service, whose lane is manual"
    (Printf.sprintf "began gate request %s of asker: identity_call" external_call);
  set_workspace_lane Keeper_gate_mode.Manual;
  (* What the mode route sends after it stored the mode. *)
  Sse.broadcast ~about:Sse_about.Workspace (`Assoc [ "type", `String "gate_mode_changed" ]);
  expect "the judge no longer takes the first one"
    (Printf.sprintf "began gate request %s of asker: filesystem_write" for_the_judge);
  ignore
    (Queue.resolve_with_policy ~base_path ~id:external_call
       ~decision:Keeper_approval_queue_rules_types.Decision.Approve
       ~source:Keeper_approval_queue_rules_types.Human_operator ()
     |> ok Queue.resolve_error_to_string);
  expect "decided" (Printf.sprintf "ended gate request %s of asker: identity_call" external_call);
  let held =
    submit ~base_path
      ~input:(`Assoc [ Keeper_gate_types.held_tool_key, `String "WebSearch" ])
      Keeper_gate_types.(scoped_review_operation Person_only)
  in
  expect "a review goes by the tool whose call it holds"
    (Printf.sprintf "began gate request %s of asker: WebSearch" held)
;;

(* The approver changes while an existing request is queued. The observer
   can see a stopped worker directly after the manual wait, without ever
   seeing a running worker. The same Inbox address must sound again. *)
let test_gate_wait_changes_at_the_same_address () =
  with_workspace @@ fun ~clock ~base_path ~config ->
  let set_lane mode = ignore (Keeper_gate_mode.set config ~actor:"operator" mode |> ok Fun.id) in
  set_lane Keeper_gate_mode.Manual;
  let id = submit ~base_path "filesystem_write" in
  let pending =
    match Queue.get_pending_entry_for_workspace ~base_path ~id
          |> ok Keeper_approval_queue_result.storage_error_to_string with
    | Some entry -> entry
    | None -> fail "missing queued request"
  in
  let initial =
    match Waiting.current ~config Waiting.Gate_requests |> ok Fun.id with
    | [ Waiting.Gate_request { approval_id; reason = Queued; _ } as item ] when String.equal id approval_id ->
      Waiting.notice item
    | _ -> fail "expected a single manual wait"
  in
  let told = Eio.Stream.create max_int in
  Eio.Switch.run @@ fun sw ->
  Waiting.install ~sw ~config ~tellers:[ Eio.Stream.add told ];
  let take () = Eio.Time.with_timeout_exn clock signal_wait_s (fun () -> Eio.Stream.take told) in
  set_lane Keeper_gate_mode.Auto_judge;
  let private_detail = "private worker detail" in
  let stored =
    Queue.mark_summary_attempt_pre_worker_unavailable
      ~base_path ~id ~input_hash:pending.input_hash ~sequence:pending.sequence
      ~reason_code:Keeper_approval_queue_rules_types.Summary_pre_worker_auto_judge_unavailable
      ~operator_detail:private_detail
    |> ok Keeper_approval_queue_result.exact_attempt_error_to_string
  in
  check bool "the worker could not start" true stored;
  let blocked =
    match take () with
    | Waiting.Began (Waiting.Gate_request { approval_id; reason = Blocked; _ } as item)
      when String.equal id approval_id -> Waiting.notice item
    | change -> failf "expected a replacement notice, got %s" (change_name change)
  in
  check string "open the original request" initial.path blocked.path;
  check string "replace the same notification" initial.topic blocked.topic;
  check bool "explain the new reason" true (not (String.equal initial.body blocked.body));
  check bool "worker details stay off the notification" false
    (String_util.contains_substring (blocked.title ^ blocked.body) private_detail);
  Sse.broadcast ~about:Sse_about.Workspace (`Assoc [ "type", `String "gate_mode_changed" ]);
  (match Eio.Time.with_timeout clock quiet_wait_s (fun () -> Ok (Eio.Stream.take told)) with
   | Error `Timeout -> ()
   | Ok change -> failf "unchanged wait produced %s" (change_name change));
  ignore
    (Queue.resolve_with_policy ~base_path ~id
       ~decision:(Keeper_approval_queue_rules_types.Decision.Reject "test finished")
       ~source:Keeper_approval_queue_rules_types.Human_operator ()
     |> ok Queue.resolve_error_to_string);
  match take () with
  | Waiting.Ended item -> check string "withdraw the replacement" blocked.topic (Waiting.notice item).topic
  | change -> failf "expected the notice to end, got %s" (change_name change)
;;

let set_phase config (goal : Goal_store.goal) phase =
  match
    Goal_store.transact_goal config ~goal_id:goal.id (fun (current : Goal_store.goal) ->
      Ok ({ current with phase }, ()))
  with
  | Ok _ -> ()
  | Error error -> fail (Goal_store.write_error_to_string error)
;;

let test_a_goal_is_told_while_it_awaits_confirmation () =
  with_workspace @@ fun ~clock ~base_path:_ ~config ->
  watching ~clock ~config @@ fun ~expect ~expect_quiet ->
  let goal =
    match
      Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config
        ~title:"Ship it" ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"observed" ()
    with
    | Ok (goal, _, _) -> goal
    | Error error -> fail (Goal_store.write_error_to_string error)
  in
  expect_quiet "a Goal being worked on";
  set_phase config goal Goal_phase.Awaiting_confirmation;
  expect "its completion needs a person" (Printf.sprintf "began goal %s: Ship it" goal.id);
  set_phase config goal Goal_phase.Completed;
  expect "confirmed" (Printf.sprintf "ended goal %s: Ship it" goal.id)
;;

(* Each row the dashboard reads says what the sender above tells: a wait of the
   operator's Keeper, a Gate row only when it waits for a person, every Goal
   confirmation. A browser that receives the pushes stays quiet for exactly
   these, so the rows that say true are the sender's lists. *)
let test_the_dashboard_rows_say_which_waits_are_pushed () =
  with_workspace @@ fun ~clock ~base_path ~config ->
  ask ~base_path ~keeper_name:operator_keeper "ask-of-the-operator";
  ask ~base_path ~keeper_name:person_keeper "ask-of-a-person";
  ignore
    (ok Fun.id (Keeper_gate_mode.set config ~actor:"operator" Keeper_gate_mode.Auto_judge));
  ignore
    (ok Fun.id (Keeper_gate_mode.set_external config ~actor:"operator" Keeper_gate_mode.Manual));
  let for_the_judge = submit ~base_path "filesystem_write" in
  let gate_of_the_operator = submit ~base_path Keeper_identity_gate.gate_operation in
  let gate_of_a_person =
    submit ~keeper_name:person_keeper ~base_path Keeper_identity_gate.gate_operation
  in
  let goal =
    match
      Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config
        ~title:"Ship it" ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"observed" ()
    with
    | Ok (goal, _, _) -> goal
    | Error error -> fail (Goal_store.write_error_to_string error)
  in
  set_phase config goal Goal_phase.Awaiting_confirmation;
  let registry = Keeper_tool_approval_registry.shared () in
  let held = [ operator_keeper, "approval-of-the-operator"; person_keeper, "approval-of-a-person" ] in
  Eio.Switch.run @@ fun sw ->
  List.iter
    (fun (keeper_name, approval_id) ->
       Eio.Fiber.fork ~sw (fun () ->
         ignore
           (Keeper_tool_approval_registry.await ~base_path registry ~clock ~on_registered:ignore
              ~keeper_name ~tool_call_id:("call-" ^ approval_id) ~approval_id ~tool_name:"deploy"
              ~args:"{}" ~question:"Deploy?" ~because:"policy" ~timeout_sec:signal_wait_s)))
    held;
  let authz_state =
    match Runtime_account_access.current_multi_account_zone () with
    | None -> fail "the fixture installs an authorization zone"
    | Some (zone, _) -> (
      match Authz_zone.read zone with
      | Ok trusted -> (trusted :> Authz_zone.snapshot).Authz_zone.state
      | Error (_ : Authz_zone.uncertain) -> fail "the fixture's zone cannot be read")
  in
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ()) ~authz_state
      ~reads_keeper:(Fun.const true)
      ~query:
        "{ keeperAsks(includeResolved: false) { ... on KeeperAsksList { asks { askId \
         pushedToOperator viewerCanAnswer } } } keeperToolApprovals { approvalId \
         pushedToOperator viewerCanAnswer } \
         dashboardGate { approvalQueue { ... on DashboardGateApprovalQueueReady { items { \
         approvalId waitsForPerson pushedToOperator } } } } planning { ... on PlanningSnapshot \
         { goals { goalId pushedToOperator } } } }"
      ()
  in
  let sent source =
    match Waiting.current ~config source with
    | Error error -> fail error
    | Ok items ->
      List.map
        (function
          | Waiting.Installation_question { ask_id; _ } | Waiting.Question { ask_id; _ } -> ask_id
          | Waiting.Held_tool_call { approval_id; _ } | Waiting.Gate_request { approval_id; _ } ->
            approval_id
          | Waiting.Goal_confirmation { goal_id; _ } -> goal_id)
        items
      |> List.sort compare
  in
  let sent_by_source =
    List.map
      (fun source -> source, sent source)
      Waiting.[ Questions; Held_tool_calls; Gate_requests; Goal_confirmations ]
  in
  List.iter
    (fun (keeper_name, approval_id) ->
       ignore
         (Keeper_tool_approval_registry.settle ~base_path registry ~keeper_name
            ~tool_call_id:("call-" ^ approval_id) ~approval_id
            Keeper_tool_approval_registry.Approve
          : bool))
    held;
  let json = Yojson.Safe.from_string response.body in
  let open Yojson.Safe.Util in
  check (list string) "no field failed" []
    (match member "errors" json with
     | `List errors -> List.map (fun error -> member "message" error |> to_string) errors
     | _ -> []);
  let said ?(field = "pushedToOperator") rows ~id =
    List.map
      (fun row ->
         ( member id row |> to_string
         , match member field row with
           | `Bool said -> string_of_bool said
           | _ -> "null" ))
      (to_list rows)
    |> List.sort compare
  in
  let data = member "data" json in
  let pairs = list (pair string string) in
  let check_rows label source expected rows =
    check pairs label expected rows;
    check (list string) (label ^ ": the rows that say true are what the sender lists")
      (List.assoc source sent_by_source)
      (List.filter_map (fun (id, said) -> if String.equal said "true" then Some id else None) rows)
  in
  check_rows "questions" Waiting.Questions
    [ "ask-of-a-person", "false"; "ask-of-the-operator", "true" ]
    (said (data |> member "keeperAsks" |> member "asks") ~id:"askId");
  check_rows "held tool calls" Waiting.Held_tool_calls
    [ "approval-of-a-person", "false"; "approval-of-the-operator", "true" ]
    (said (data |> member "keeperToolApprovals") ~id:"approvalId");
  check pairs "an Admin answers the questions of the operator's Keeper only"
    [ "ask-of-a-person", "false"; "ask-of-the-operator", "true" ]
    (said ~field:"viewerCanAnswer" (data |> member "keeperAsks" |> member "asks") ~id:"askId");
  check pairs "and the held calls of that Keeper only"
    [ "approval-of-a-person", "false"; "approval-of-the-operator", "true" ]
    (said ~field:"viewerCanAnswer" (data |> member "keeperToolApprovals") ~id:"approvalId");
  let gate_rows = data |> member "dashboardGate" |> member "approvalQueue" |> member "items" in
  check_rows "Gate rows" Waiting.Gate_requests
    (List.sort compare
       [ for_the_judge, "false"; gate_of_the_operator, "true"; gate_of_a_person, "false" ])
    (said gate_rows ~id:"approvalId");
  check (list string) "the person's Gate row waits for a person, as the operator's does"
    [ gate_of_a_person ]
    (List.filter_map
       (fun row ->
          let id = member "approvalId" row |> to_string in
          if String.equal id gate_of_a_person && member "waitsForPerson" row = `Bool true
          then Some id
          else None)
       (to_list gate_rows));
  check_rows "Goal confirmations" Waiting.Goal_confirmations [ goal.id, "true" ]
    (said (data |> member "planning" |> member "goals") ~id:"goalId")
;;

(* A fake terminal-notifier, the only program on PATH for the length of [f].
   [started ()] gives the arguments of each start since the last call. *)
let with_recording_notifier f =
  let dir = Filename.temp_dir "operator-waiting-notifier-" "" in
  let record = Filename.concat dir "argv" in
  let notifier = Filename.concat dir "terminal-notifier" in
  let end_of_start = "<end of start>" in
  Out_channel.with_open_bin notifier (fun channel ->
    Printf.fprintf channel "#!/bin/sh\nprintf '%%s\\n' \"$@\" '%s' >> '%s'\n" end_of_start record);
  Unix.chmod notifier 0o700;
  let path = Sys.getenv "PATH" in
  Unix.putenv "PATH" dir;
  let started () =
    let lines = In_channel.with_open_bin record In_channel.input_lines in
    Sys.remove record;
    List.fold_right
      (fun line starts ->
         match starts with
         | _ when String.equal line end_of_start -> [] :: starts
         | argv :: rest -> (line :: argv) :: rest
         | [] -> fail "an argument after the last start")
      lines []
  in
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "PATH" path;
      Fs_compat.remove_tree dir)
    (fun () -> f ~started)
;;

let with_desktop f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init ~cwd_default:(Eio.Stdenv.fs env) ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing @@ fun () -> with_recording_notifier f
;;

(* What a click opens on the notice [item] posts. *)
let opened ~started item =
  Waiting.tell_operator (Waiting.Began item);
  match started () with
  | [ argv ] ->
    let rec after = function
      | "-open" :: url :: _ -> url
      | _ :: rest -> after rest
      | [] -> fail "no click target"
    in
    after argv
  | starts -> failf "%d notices" (List.length starts)
;;

let test_a_notice_opens_the_item_and_goes_when_the_wait_ends () =
  Masc_test_deps.with_http_base_url (Some "http://127.0.0.1:8935") @@ fun () ->
  with_desktop @@ fun ~started ->
  (* terminal-notifier reads a value that starts with a bracket as a property
     list unless a backslash, which it takes off, comes first. A NUL in an
     argument would keep it from starting. *)
  let question =
    Waiting.Question
      { ask_id = "ask-1"; keeper_name = operator_keeper; prompts = [ "[urgent] Which way?"; "When\000 exactly?" ] }
  in
  Waiting.tell_operator (Waiting.Began question);
  let group =
    match started () with
    | [ [ "-title"; "\\MASC"; "-subtitle"; "\\Question from asker"
        ; "-message"; "\\[urgent] Which way? / When  exactly?"; "-group"; group
        ; "-open"; "http://127.0.0.1:8935/dashboard#/work/inbox/ask-1?keeper=asker"
        ; "-sound"; "default" ] ] -> group
    | starts -> failf "the notice: %s" (String.concat " ; " (List.map (String.concat " ") starts))
  in
  Waiting.tell_operator (Waiting.Ended question);
  check (list (list string)) "the end takes the same notice away" [ [ "-remove"; group ] ]
    (started ());
  let opened = opened ~started in
  let inbox = "http://127.0.0.1:8935/dashboard#/work/inbox/" in
  check string "a held tool call" (inbox ^ "one?source=tool_approval")
    (opened
       (Waiting.Held_tool_call
          { approval_id = "one"; keeper_name = operator_keeper; tool_name = "deploy" }));
  check string "a Gate request" (inbox ^ "one?source=channel_gate")
    (opened
       (Waiting.Gate_request
          { approval_id = "one"; keeper_name = operator_keeper; tool_name = "identity_call"
          ; reason = Queued }));
  check string "a Goal" (inbox ^ "one?source=goal_confirmation")
    (opened (Waiting.Goal_confirmation { goal_id = "one"; title = "Ship it" }))
;;

(* The notice is on the machine the server runs on, so a click opens a server
   whose operator named no public address at the one it listens on. *)
let test_a_click_opens_a_server_without_a_public_address () =
  Masc_test_deps.with_http_base_url None @@ fun () ->
  Masc_test_deps.with_process_env "MASC_HTTP_PORT" (Some "55138") @@ fun () ->
  with_desktop @@ fun ~started ->
  List.iter
    (fun (bound, reached_at) ->
       Masc_test_deps.with_process_env "MASC_HOST" (Some bound) @@ fun () ->
       check string ("a server bound to " ^ bound)
         (reached_at ^ "/dashboard#/work/inbox/one?source=goal_confirmation")
         (opened ~started (Waiting.Goal_confirmation { goal_id = "one"; title = "Ship it" })))
    [ "127.0.0.1", "http://127.0.0.1:55138"
    ; "0.0.0.0", "http://127.0.0.1:55138"
    ; "::1", "http://[::1]:55138"
    ; "192.168.0.10", "http://192.168.0.10:55138"
    ]
;;

let () =
  run
    "operator_waiting"
    [ ( "told"
      , [ test_case "a question, from the asking to its end" `Quick
            test_a_question_is_told_from_the_asking_to_its_end
        ; test_case "independent installation waits" `Quick test_installation_waits_have_distinct_destinations
        ; test_case "a held tool call, until it is decided" `Quick
            test_a_held_tool_call_is_told_until_it_is_decided
        ; test_case "the same Ask ID in two journals" `Quick test_shared_id_in_different_journals
        ; test_case "a Gate request no judge takes" `Quick
            test_a_gate_request_is_told_when_no_judge_takes_it
        ; test_case "a blocked judge replaces a manual notice at the same address" `Quick
            test_gate_wait_changes_at_the_same_address
        ; test_case "a Goal, while it awaits confirmation" `Quick
            test_a_goal_is_told_while_it_awaits_confirmation
        ; test_case "the dashboard's rows say which waits are pushed" `Quick
            test_the_dashboard_rows_say_which_waits_are_pushed
        ; test_case "a stuck teller holds back no other" `Quick
            test_a_stuck_teller_holds_back_no_other
        ] )
    ; ( "desktop"
      , [ test_case "a notice opens the item and goes when the wait ends" `Quick
            test_a_notice_opens_the_item_and_goes_when_the_wait_ends
        ; test_case "a click opens a server without a public address" `Quick
            test_a_click_opens_a_server_without_a_public_address
        ] )
    ]
;;
