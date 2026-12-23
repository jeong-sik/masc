(* Test funding is a complete historical payout, not an orphan mint. *)
let funding_rows (at : Candle_time.t) (payment : Candle_payment.t) : Candle_event.t list =
  let identity = payment.identity in
  let keeper = match payment.allocations with
    | [allocation] -> allocation.Candle_payment.keeper
    | _ -> Alcotest.fail "funding fixture expects one Keeper" in
  let task_ids = List.map (fun (r : Candle_appraisal.task_relation) -> r.task_id) payment.relations in
  [ {Candle_event.at;body=Candle_event.Half_life_set Candle_decay.Off}
  ; {Candle_event.at;body=Candle_event.Snapshot
      {goal_id=identity.goal_id;request_id=identity.request_id;
       verification_run_id=identity.verification_run_id;criterion_revision="funding-proof";
       passed_at=at;goal_created_at=(match Candle_time.of_rfc3339 "1970-01-01T00:00:00Z" with
         | Ok value -> value | Error detail -> Alcotest.fail detail);
       due_date=None;title="Completed funding fixture";measure=Goal_measure_fixture.done_when "1";
       procedure="completed";linked_task_ids=task_ids}}
  ; {Candle_event.at;body=Candle_event.Payout_owed
      {goal_id=identity.goal_id;request_id=identity.request_id;
       verification_run_id=identity.verification_run_id;passed_at=at;confirmed_at=at}}
  ; {Candle_event.at;body=Candle_event.Candidates
      {goal_id=identity.goal_id;request_id=identity.request_id;
       verification_run_id=identity.verification_run_id;
       tasks=List.map (fun id -> id, Candle_event.Found
         {title="Completed contribution";assignee=Some keeper;
          status=Candle_event.Done {completed_at=(match Candle_time.of_rfc3339 "2026-09-20T00:00:00Z" with
            | Ok value -> value | Error detail -> Alcotest.fail detail)}}) task_ids;
       candidate_task_ids=task_ids;candidate_keepers=[keeper];
       candidate_task_keepers=List.map (fun id -> id, Some keeper) task_ids}}
  ; {Candle_event.at;body=Candle_event.Paid payment}
  ]
;;

(* Confirmed obligations and durable Candidates go through the production
   payout worker. Only the model/source edges are controlled by these tests. *)
open Alcotest
open Masc
module A = Candle_appraisal
module E = Candle_event
module Runs = Exact_lane_run_registry

let () =
  Mirage_crypto_rng_unix.use_default ();
  Prompt_defaults.init ();
  Prompt_registry.set_markdown_dir "../config/prompts"
let ok = function Ok value -> value | Error detail -> fail detail
let restored (config : Workspace.config) name =
  Prompt_preset.restore ~base_path:config.base_path name
  |> Result.map_error Prompt_preset.restore_error_to_string
  |> ok
let at text = ok (Candle_time.of_rfc3339 text)
let now () = 1_790_700_000.
let passed_at = at "2026-09-28T06:32:00Z"
let confirmed_at = at "2026-09-29T05:00:00Z"

let with_workspace f =
  Eio_main.run @@ fun env ->
  Masc_test_deps.init_eio_clock env;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Candle_status.install_appraiser_check (fun () -> Ok ());
  let base_path = Filename.temp_dir "candle-appraisal-flow-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path; Fs_compat.clear_fs ())
    (fun () ->
      let config = Workspace.default_config base_path in
      ignore (Workspace.init config ~agent_name:(Some "planner"));
      let path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path in
      if not (String.starts_with ~prefix:base_path path) then fail "fixture escaped its workspace";
      Fs_compat.mkdir_p (Filename.dirname path);
      Fs_compat.save_file path {|half_life = "off"
[payout]
weight_max = 10
deduction_rate = 10
deduction_floor = 200
share_rounding = "largest_remainder"
remainder_tie_break = "name_ascending"
deduction_rounding = "down"
[payout.grade_criteria]
trivial = "Minor adjustment"
small = "Bounded change"
medium = "Connected feature"
large = "Cross-feature work"
epic = "System outcome"
[payout.grades_milli]
trivial = 1000
small = 2000
medium = 3001
large = 4000
epic = 5000
|};
      f config)

let append config rows =
  match Candle_ledger.update ~base_path:config.Workspace.base_path (fun _ -> Ok (rows, ())) with
  | Ok () -> ()
  | Error error -> fail (Candle_ledger.update_error_to_string Fun.id error)

let events config =
  match Candle_ledger.read ~base_path:config.Workspace.base_path with
  | Ok view -> Candle_ledger.events view
  | Error error -> fail (Candle_ledger.read_error_to_string error)

let obligation ?(request = "request-1") ?(run = "verification-1")
    ?(due_date = Some "2026-09-26") goal_id : Candle_payout.waiting * E.t list =
  let waiting : Candle_payout.waiting =
    {goal_id;request_id=request;verification_run_id=run;passed_at;confirmed_at} in
  waiting,
  [ {E.at=passed_at;body=E.Snapshot
      {goal_id;request_id=request;verification_run_id=run;criterion_revision="criterion-1";
       passed_at;goal_created_at=at "2026-09-20T00:00:00Z";due_date;
       title="Ship the ledger";measure=Goal_measure_fixture.done_when "10";procedure="accepted scenarios";
       linked_task_ids=["task-a";"task-b";"external";"old";"pending"]}}
  ; {E.at=confirmed_at;body=E.Payout_owed
      {goal_id;request_id=request;verification_run_id=run;passed_at;confirmed_at}} ]

let found title assignee status = E.Found {title;assignee=Some assignee;status}
let done_at = at "2026-09-25T00:00:00Z"
let task_rows =
  [ "task-a", found "Store the ledger" "keeper-a" (E.Done {completed_at=done_at})
  ; "task-b", found "Test the ledger" "keeper-b" (E.Done {completed_at=done_at})
  ; "external", found "Operator's contribution" "external-operator" (E.Done {completed_at=done_at})
  ; "old", found "Unrelated older work" "keeper-a" (E.Done {completed_at=at "2026-09-19T00:00:00Z"})
  ; "pending", found "Still running" "keeper-b" E.In_progress ]

let prepare ?(keepers = ["keeper-a";"keeper-b"]) config =
  let sources : Candle_candidates.sources =
    {task_lookups=(fun ~goal_id:_ ids -> Ok (List.map (fun id -> id, List.assoc id task_rows) ids));
     is_keeper=(fun () -> Ok (fun name -> List.mem name keepers))} in
  Candle_candidates.drain_with ~sources ~now ~config |> ok

let prepared ?request ?run ?due_date config goal_id =
  let waiting, rows = obligation ?request ?run ?due_date goal_id in
  append config rows;
  ignore (prepare config);
  waiting

let paid config goal_id =
  List.filter_map (fun (event : E.t) -> match event.body with
    | E.Paid payment when payment.identity.goal_id = goal_id -> Some payment
    | E.Half_life_set _ | E.Paid _ | E.Snapshot _ | E.Payout_owed _ | E.Candidates _ | E.Candidates_fenced _ | E.Candidate_window_held _ | E.Candidate_window_released _
    | E.Unattributed _ | E.Equipped _ | E.Purchased _ | E.Granted _ | E.Gifted _ | E.Gifted_item _ | E.Payout_failed _ -> None) (events config)

let one_payment config goal_id = match paid config goal_id with
  | [payment] -> payment | _ -> fail "expected exactly one Paid row"

(* The worker's settle step for each waiting payout, on this fiber. It skips
   the worker's availability gate and candidate preparation: every caller
   below starts with Candle enabled and Candidates already written. *)
let drain config appraise =
  let base_path = config.Workspace.base_path in
  List.map (Candle_appraise.settle_one ~now ~appraise ~base_path)
    (Candle_appraise.pending ~base_path |> ok)

let trace ?(slot = "fixture.slot") id : A.trace = {run_id=id;slot_id=slot}
let make_runner ?(relation = fun _ -> A.Related) ?(weight = fun name -> if name="keeper-a" then 2 else 1) calls
    ~(identity : A.identity) request =
  let step = List.length !calls + 1 in
  calls := !calls @ [identity, request];
  let decision = match request with
    | A.Grade _ -> A.Grade_decided (Option.get (Candle_grade.of_string "medium"))
    | A.Relation r -> A.Relation_decided (relation r.task_title)
    | A.Weights w -> A.Weights_decided (List.map (fun name -> name, weight name) w.keepers) in
  Ok {A.decision;trace=trace ~slot:("fixture." ^ A.stage request) (identity.goal_id ^ ":" ^ string_of_int step)}

let idle = Candle_payout_worker.For_testing.await_idle

let after_pass ?goal_id label predicate =
  idle ?goal_id ();
  check bool label true (predicate ())

let test_worker_pays_once_with_isolated_inputs_and_integer_evidence () =
  with_workspace @@ fun config ->
  let waiting = prepared config "paid-once" in
  let calls = ref [] in
  Eio.Switch.run (fun sw ->
    Candle_payout_worker.start ~sw ~config ~appraise:(fun _ -> make_runner calls) ();
    after_pass "Paid" (fun () -> paid config waiting.goal_id <> []);
    let never, _ = Eio.Promise.create () in
    Candle_payout_worker.wake ();
    check bool "a settled Goal cannot start another appraisal" false
      (Candle_payout_worker.For_testing.await_held ~goal_id:waiting.goal_id never));
  let p = one_payment config waiting.goal_id in
  check string "payment names the confirmed verifier" waiting.verification_run_id p.identity.verification_run_id;
  check int "grade amount comes from explicit policy" 3001 p.total_milli;
  check int "only the confirmed pass determines lateness" 30 p.overdue_hours;
  check int "30 hours gives a 700/1000 coefficient" 700 p.coefficient;
  check (list (triple string int int)) "remainder precedes per-recipient deduction"
    ["keeper-a",2001,1400;"keeper-b",1000,700]
    (List.map (fun (a : Candle_payment.allocation) -> a.keeper,a.share_milli,a.amount_milli) p.allocations);
  check (list string) "grade, each eligible Task, then weights, exactly once"
    ["grade";"relation";"relation";"relation";"weights"]
    (List.map (fun (_, request) -> A.stage request) !calls);
  List.iter (fun (identity, _) -> check string "judgment keeps payout identity"
    waiting.verification_run_id identity.A.verification_run_id) !calls;
  (match List.map snd !calls with
   | A.Grade goal :: A.Relation first :: A.Relation second :: A.Relation third :: [A.Weights weights] ->
     let keys json = Yojson.Safe.Util.to_assoc json |> List.map fst |> List.sort String.compare in
     check (list string) "grade sees no Task, identity, cost or priority" ["goal";"grades"] (keys (A.input (A.Grade goal)));
     check (list string) "relation sees only one title and the Goal"
       ["goal";"task_title"] (keys (A.input (A.Relation first)));
     check (list string) "each relation retains the original candidate task ID"
       ["task-a";"task-b";"external"] [first.task_id;second.task_id;third.task_id];
     check (list string) "only completion-window tasks are judged"
       ["Store the ledger";"Test the ledger";"Operator's contribution"]
       [first.task_title;second.task_title;third.task_title];
     check (list string) "non-Keeper assignee never enters weights" ["keeper-a";"keeper-b"] weights.keepers;
     check (list string) "old and pending work cannot affect distribution"
       ["task-a";"task-b"] (List.map (fun (task : A.task) -> task.task_id) weights.tasks)
   | _ -> fail "appraisal stage order or isolation changed");
  check string "grade trace survives" "paid-once:1" p.grade_trace.run_id;
  check string "weights trace survives" "paid-once:5" p.weights_trace.run_id;
  check string "grade answering slot survives" "fixture.grade" p.grade_trace.slot_id;
  check string "weights answering slot survives" "fixture.weights" p.weights_trace.slot_id;
  check (list string) "each relation keeps its answering slot"
    ["fixture.relation";"fixture.relation";"fixture.relation"]
    (List.map (fun (r : A.task_relation) -> r.trace.slot_id) p.relations);
  check (list string) "all relation traces survive"
    ["paid-once:2";"paid-once:3";"paid-once:4"]
    (List.map (fun (r : A.task_relation) -> r.trace.run_id) p.relations);
  let decoded = Candle_payment.of_yojson (`Assoc (Candle_payment.to_fields p)) |> ok in
  check bool "ledger decode retains the issued payment and its evidence" true (decoded = p)

let test_equal_task_titles_keep_distinct_retained_appraisals () =
  with_workspace @@ fun config ->
  let waiting, rows = obligation "same-task-titles" in
  append config rows;
  let sources : Candle_candidates.sources = {
    task_lookups=(fun ~goal_id:_ ids -> Ok (List.map (fun id ->
      let lookup = match List.assoc id task_rows with
        | E.Found task -> E.Found {task with title="Same contribution title"}
        | E.Deleted -> E.Deleted
        | E.Found_uncertain task -> E.Found_uncertain task
        | E.Unobserved -> E.Unobserved in
      id, lookup) ids));
    is_keeper=(fun () -> Ok (fun name -> List.mem name ["keeper-a";"keeper-b"]))} in
  ignore (Candle_candidates.drain_with ~sources ~now ~config |> ok);
  let calls = ref [] and relations = ref [] in
  let appraise ~identity request =
    (match request with
     | A.Relation relation ->
       let first () = Candle_appraisal_intent.attempt
         (Candle_appraisal_intent.question
            ~appraiser:{Candle_appraisal_intent.installation="original-installation";package="candle-appraiser"} ~identity
           ~prompt:"Judge only the captured contribution." request |> ok) 0 in
       let intent = first () and replay = first () in
       check string "reconstructing an original request retains its ID"
         (Candle_appraisal_intent.request_id intent) (Candle_appraisal_intent.request_id replay);
       let snapshot = Candle_appraisal_intent.to_worker_request intent in
       check string "the worker retains the original task" relation.task_id
         Yojson.Safe.Util.(to_string (member "task_id" snapshot));
       check bool "only the original Goal/title reach model input" true
         Yojson.Safe.(equal Util.(member "input" snapshot) (A.input request));
       relations := !relations @ [relation.task_id, intent]
     | A.Grade _ | A.Weights _ -> ());
    make_runner calls ~identity request in
  (match drain config appraise with
   | [Candle_appraise.Settled goal_id] -> check string "original payout settled" waiting.goal_id goal_id
   | _ -> fail "the equal-title payout did not settle");
  check (list string) "each original candidate is retained" ["task-a";"task-b";"external"]
    (List.map fst !relations);
  let ids = List.map (fun (_, intent) -> Candle_appraisal_intent.request_id intent) !relations in
  check int "equal titles never reuse another task's model request" 3
    (List.length (List.sort_uniq String.compare ids));
  (match List.map (fun (_, intent) -> A.input (Candle_appraisal_intent.request intent)) !relations with
   | [first;second;third] -> check bool "audit IDs add no model evidence" true (first=second && second=third)
   | _ -> fail "three relation inputs were expected");
  ignore (one_payment config waiting.goal_id)

let test_allowed_large_weights_settle_with_exact_money_and_evidence () =
  let scenario ~goal_id ~amount ~weight_max ~weight expected =
    with_workspace @@ fun config ->
    let path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path:config.base_path in
    Fs_compat.save_file path (Printf.sprintf
      "half_life = \"off\"\n[payout]\nweight_max = %d\ndeduction_rate = 0\ndeduction_floor = 1000\nshare_rounding = \"largest_remainder\"\nremainder_tie_break = \"name_ascending\"\ndeduction_rounding = \"down\"\n[payout.grade_criteria]\ntrivial = \"Minor adjustment\"\nsmall = \"Bounded change\"\nmedium = \"Connected feature\"\nlarge = \"Cross-feature work\"\nepic = \"System outcome\"\n[payout.grades_milli]\ntrivial = 0\nsmall = 0\nmedium = %d\nlarge = 0\nepic = 0\n"
      weight_max amount);
    (match Candle_status.current ~base_path:config.base_path with
     | Candle_config.Enabled policy -> check int "policy admits this exact amount" amount (Option.get (Candle_config.grade_amount_milli policy.payout (Option.get (Candle_grade.of_string "medium"))))
     | Candle_config.Off | Candle_config.Disabled _ -> fail "the explicit representable policy was rejected");
    let waiting = prepared ~due_date:None config goal_id in
    let calls = ref [] in
    (match drain config (make_runner ~weight calls) with
     | [Candle_appraise.Settled settled] -> check string "exact Goal settled" goal_id settled
     | _ -> fail "allowed large weights could not settle their obligation");
    let payment = one_payment config goal_id in
    check string "Paid retains the confirmed run" waiting.verification_run_id payment.identity.verification_run_id;
    check int "configured grade amount stays exact" amount payment.total_milli;
    check int "no lateness deduction" 1000 payment.coefficient;
    check (list (pair string int)) "weights survive the serialized Paid evidence"
      ["keeper-a",weight "keeper-a";"keeper-b",weight "keeper-b"]
      (List.map (fun (a : Candle_payment.allocation) -> a.keeper,a.weight) payment.allocations);
    check (list (triple string int int)) "exact shares, amounts and name tie ordering"
      (List.map (fun (keeper, amount) -> keeper,amount,amount) expected)
      (List.map (fun (a : Candle_payment.allocation) -> a.keeper,a.share_milli,a.amount_milli) payment.allocations);
    let balance = match Candle_balance.of_events ~at:(ok (Candle_stamp.at ~now)) (events config) with
      | Ok balance -> balance | Error error -> fail (Candle_balance.error_to_string error) in
    List.iter (fun (keeper, paid) -> check int "ledger replay credits the allocation exactly" paid
      (Candle_balance.balance balance ~keeper)) expected;
    let supply = Candle_balance.supply balance in
    check string "all and only the configured money was issued" (string_of_int amount) supply.issued_milli;
    check string "no currency burned" "0" supply.burned_milli;
    check string "circulation conserves the payout" (string_of_int amount) supply.circulating_milli;
    ignore (drain config (make_runner ~weight calls));
    check int "the settled Goal is paid once" 1 (List.length (paid config goal_id))
  in
  scenario ~goal_id:"max-weight-tie" ~amount:1 ~weight_max:max_int ~weight:(fun _ -> max_int)
    ["keeper-a",1;"keeper-b",0];
  List.iter (fun factor ->
    scenario ~goal_id:"scaled-proportions" ~amount:10 ~weight_max:(2 * factor)
      ~weight:(fun name -> if name="keeper-a" then 2 * factor else factor)
      ["keeper-a",7;"keeper-b",3]) [1;max_int / 2];
  scenario ~goal_id:"max-money-tie" ~amount:max_int ~weight_max:max_int ~weight:(fun _ -> max_int)
    ["keeper-a",(max_int / 2) + 1;"keeper-b",max_int / 2]

let test_invalid_weights_wait_for_an_event_not_a_pulse () =
  with_workspace @@ fun config ->
  ignore (prepared config "rejected");
  let accept = ref false in
  let calls = ref [] in
  let runner ~identity request = match request with
    | A.Weights _ when not !accept ->
      calls := !calls @ [identity, request];
      (* The payout boundary validates even a transport's typed answer. *)
      Ok {A.decision=A.Weights_decided ["outsider",1];trace=trace "invalid-weights"}
    | A.Grade _ | A.Relation _ | A.Weights _ -> make_runner calls ~identity request in
  Eio.Switch.run (fun sw ->
    Candle_payout_worker.start ~sw ~config ~appraise:(fun _ -> runner) ();
    after_pass "refused weights" (fun () -> List.exists (fun (_, r) -> A.stage r="weights") !calls);
    let rejected_calls = List.length !calls in
    check int "invalid weights mint nothing" 0 (List.length (paid config "rejected"));
    Candle_payout_worker.pulse ();
    idle ();
    check int "pulse does not repeat rejected model input" rejected_calls (List.length !calls);
    accept := true;
    Candle_payout_worker.wake ();
    after_pass "event retry settlement" (fun () -> paid config "rejected" <> []));
  ignore (one_payment config "rejected")

let test_refused_transport_waits_for_an_event () =
  with_workspace @@ fun config ->
  ignore (prepared config "provider-refusal");
  let accept = ref false in
  let attempts = ref 0 in
  let calls = ref [] in
  let runner ~identity request =
    incr attempts;
    if !accept then make_runner calls ~identity request
    else Error (A.Invalid_response "provider refused the unchanged request") in
  Eio.Switch.run (fun sw ->
    Candle_payout_worker.start ~sw ~config ~appraise:(fun _ -> runner) ();
    after_pass "provider refusal" (fun () -> !attempts > 0);
    let refused_attempts = !attempts in
    check int "refusal has no payment" 0
      (List.length (paid config "provider-refusal"));
    Candle_payout_worker.pulse ();
    idle ();
    check int "pulse does not redispatch refused request" refused_attempts !attempts;
    accept := true;
    Candle_status.install_appraiser_check (fun () -> Error "publication unavailable");
    Fun.protect
      ~finally:(fun () -> Candle_status.install_appraiser_check (fun () -> Ok ()))
      (fun () ->
        Candle_payout_worker.wake ();
        idle ();
        check int "an unavailable pass does not call the provider"
          refused_attempts !attempts);
    Candle_payout_worker.pulse ();
    after_pass "the retained event retries after availability recovers"
      (fun () -> paid config "provider-refusal" <> []));
  ignore (one_payment config "provider-refusal")

let test_transport_recovery_is_retried_by_pulse () =
  with_workspace @@ fun config ->
  ignore (prepared config "transport");
  let available = ref false in
  let attempted = ref false in
  let calls = ref [] in
  let runner ~identity request =
    attempted := true;
    if !available then make_runner calls ~identity request
    else Error (A.Transport_unavailable "fixture binding is resting") in
  Eio.Switch.run (fun sw ->
    Candle_payout_worker.start ~sw ~config ~appraise:(fun _ -> runner) ();
    after_pass "transport deferral" (fun () -> !attempted);
    available := true;
    Candle_payout_worker.pulse ();
    after_pass "transport recovery" (fun () -> paid config "transport" <> []));
  ignore (one_payment config "transport")

let test_execution_rejection_waits_for_event_and_preserves_preceding_work () =
  with_workspace @@ fun config ->
  let waiting = prepared config "execution-refusal" in
  let accept = ref false in
  let calls = ref [] in
  let runner ~identity request =
    match request with
    | A.Relation _ when not !accept ->
      calls := !calls @ [identity, request];
      Error (A.Execution_rejected "fixture provider rejected the relation request")
    | A.Grade _ | A.Relation _ | A.Weights _ -> make_runner calls ~identity request in
  Eio.Switch.run (fun sw ->
    Candle_payout_worker.start ~sw ~config ~appraise:(fun _ -> runner) ();
    after_pass "permanent relation refusal" (fun () ->
      List.exists (fun (_, request) -> A.stage request = "relation") !calls);
    check (list string) "grade succeeded before the failed relation"
      ["grade";"relation"] (List.map (fun (_, request) -> A.stage request) !calls);
    let before = events config in
    check int "execution refusal pays nobody" 0 (List.length (paid config waiting.goal_id));
    (match Candle_payout.state ~goal_id:waiting.goal_id before with
     | Candle_payout.Waiting current -> check bool "same confirmed obligation remains" true (current=waiting)
     | Candle_payout.No_obligation | Candle_payout.Failed _ | Candle_payout.Settled ->
       fail "execution refusal consumed or failed the obligation");
    List.iter (fun () ->
      Candle_payout_worker.pulse ();
      idle ();
      check int "maintenance pulse repeats neither grade nor relation" 2 (List.length !calls);
      check bool "pulse appends no synthetic failure or payment fact" true
        (events config = before)) [(); ()];
    accept := true;
    Candle_payout_worker.wake ();
    after_pass "change event resumes the refused obligation" (fun () -> paid config waiting.goal_id <> []));
  let payment = one_payment config waiting.goal_id in
  check string "resumed payment keeps its confirmed verifier" waiting.verification_run_id
    payment.identity.verification_run_id;
  check (list string) "one fresh complete appraisal follows the event"
    ["grade";"relation";"grade";"relation";"relation";"relation";"weights"]
    (List.map (fun (_, request) -> A.stage request) !calls)

let test_unrelated_and_external_only_work_mint_nothing () =
  with_workspace @@ fun config ->
  ignore (prepared config "unrelated");
  let calls = ref [] in
  ignore (drain config (make_runner ~relation:(fun _ -> A.Unrelated) calls));
  check int "unrelated work receives no payment" 0 (List.length (paid config "unrelated"));
  check bool "no weights call without related work" false
    (List.exists (fun (_, request) -> A.stage request="weights") !calls);
  (match List.rev (events config) with
   | {E.body=E.Unattributed {reason=E.All_unrelated _;_};_} :: _ -> ()
   | _ -> fail "unrelated contribution did not settle explicitly");
  let _, rows = obligation "external-only" in
  append config rows;
  ignore (prepare ~keepers:[] config);
  let prior_calls = List.length !calls in
  ignore (drain config (make_runner calls));
  check int "no Keeper means no model call" prior_calls (List.length !calls);
  check int "external-only work receives no payment" 0 (List.length (paid config "external-only"));
  (match Candle_payout.state ~goal_id:"external-only" (events config) with
   | Candle_payout.Settled -> () | _ -> fail "external-only contribution stayed open")

(* Only the external operator's Task is related. Related work exists, but no
   Keeper did it, so the payout closes as no_related_keepers rather than
   all_unrelated, with no weights call and no Paid row. *)
let test_related_work_done_by_no_keeper_closes_as_no_related_keepers () =
  with_workspace @@ fun config ->
  ignore (prepared config "external-related");
  let calls = ref [] in
  let relation title = if title = "Operator's contribution" then A.Related else A.Unrelated in
  ignore (drain config (make_runner ~relation calls));
  check (list string) "grade, then one relation per candidate, and no weights"
    ["grade";"relation";"relation";"relation"]
    (List.map (fun (_, request) -> A.stage request) !calls);
  check int "related work without a Keeper receives no payment" 0
    (List.length (paid config "external-related"));
  (match List.rev (events config) with
   | {E.body=E.Unattributed {goal_id;reason=E.No_related_keepers attribution;_};_} :: _ ->
     check string "the confirmed Goal closes" "external-related" goal_id;
     check (list (pair string bool)) "every relation decision is kept"
       ["task-a", false; "task-b", false; "external", true]
       (List.map (fun (r : A.task_relation) -> r.task_id, r.relation = A.Related)
          attribution.relations)
   | _ -> fail "related work without a Keeper did not close as no_related_keepers");
  (match Candle_payout.state ~goal_id:"external-related" (events config) with
   | Candle_payout.Settled -> () | _ -> fail "related work without a Keeper stayed open")

(* The operator confirms another verifier run of a Goal whose payout failed. *)
let confirm_another_run ?due_date config goal_id =
  let next, rows = obligation ~request:"later-request" ~run:"later-verification" ?due_date goal_id in
  (match rows with
   | snapshot :: owed :: [] ->
     append config [snapshot];
     check bool "another run can owe a payout" true
       (Option.is_some (Candle_payout.owed_pass ~goal_id:next.goal_id ~request_id:next.request_id
         ~verification_run_id:next.verification_run_id ~passed_at:(Candle_time.to_rfc3339 passed_at) (events config)));
     append config [owed]
   | _ -> fail "invalid fixture");
  ignore (prepare config);
  next

let test_unreadable_due_date_fails_once_and_a_new_pass_can_repair_it () =
  with_workspace @@ fun config ->
  let failed = prepared ~due_date:(Some "2026-9-26") config "due-repair" in
  let calls = ref [] in
  ignore (drain config (make_runner calls));
  check int "unreadable due date calls no model" 0 (List.length !calls);
  (match Candle_payout.state ~goal_id:failed.goal_id (events config) with
   | Candle_payout.Failed (current, E.Unreadable_due_date due_date) ->
     check string "failure names exact run" failed.verification_run_id current.verification_run_id;
     check string "failure keeps the due date nobody can read" "2026-9-26" due_date
   | _ -> fail "bad due date was not an explicit failed payout");
  let before_retry = List.length (events config) in
  ignore (drain config (make_runner calls));
  check int "same failed obligation writes no repeated row" before_retry (List.length (events config));
  check bool "same confirmation cannot owe the failed run again" true
    (Option.is_none (Candle_payout.owed_pass ~goal_id:failed.goal_id ~request_id:failed.request_id
      ~verification_run_id:failed.verification_run_id ~passed_at:(Candle_time.to_rfc3339 passed_at) (events config)));
  let next = confirm_another_run ~due_date:None config failed.goal_id in
  ignore (drain config (make_runner calls));
  let payment = one_payment config failed.goal_id in
  check string "repair pays the new exact run" next.verification_run_id payment.identity.verification_run_id;
  check int "corrected no-due policy removes penalty" 1000 payment.coefficient

let test_arithmetic_alone_cannot_authorize_an_outsider () =
  with_workspace @@ fun config ->
  let waiting = prepared config "forged" in
  let identity : A.identity = {goal_id=waiting.goal_id;request_id=waiting.request_id;verification_run_id=waiting.verification_run_id} in
  let relations = List.map (fun task_id -> {A.task_id;relation=A.Related;trace=trace task_id})
      ["task-a";"task-b";"external"] in
  let forged = Candle_payment.make ~distribution:{Candle_math.share_rounding=Candle_math.Largest_remainder;tie_break=Candle_math.Name_ascending;deduction_rounding=Candle_math.Floor} ~identity ~grade:(Option.get (Candle_grade.of_string "medium")) ~total_milli:3001
      ~grade_trace:(trace "grade") ~relations ~weights_trace:(trace "weights")
      ~weight_max:10 ~deduction_rate:10 ~deduction_floor:200 ~overdue_hours:30 ~weights:["outsider",1] |> ok in
  let result = Candle_ledger.update ~base_path:config.base_path (fun view ->
    Result.map (fun () -> [{E.at=confirmed_at;body=E.Paid forged}], ())
      (Candle_payout.validate_settlement waiting (Candle_ledger.events view) (E.Paid forged))) in
  (match result with Error (Candle_ledger.Refused _) -> () | _ -> fail "outsider was admitted by valid arithmetic");
  check int "no forged Paid row reaches the ledger" 0 (List.length (paid config waiting.goal_id))

let test_settlement_requires_complete_snapshot_candidates () =
  with_workspace @@ fun config ->
  let waiting=prepared config "candidate-omission" in
  let original=events config in
  let identity : A.identity = {goal_id=waiting.goal_id;request_id=waiting.request_id;verification_run_id=waiting.verification_run_id} in
  let payment ids weights =
    let relations=List.map (fun task_id -> {A.task_id;relation=A.Related;trace=trace task_id}) ids in
    Candle_payment.make ~distribution:{Candle_math.share_rounding=Candle_math.Largest_remainder;tie_break=Candle_math.Name_ascending;deduction_rounding=Candle_math.Floor} ~identity ~grade:(Option.get (Candle_grade.of_string "medium")) ~total_milli:3001
      ~grade_trace:(trace "grade") ~relations ~weights_trace:(trace "weights")
      ~weight_max:10 ~deduction_rate:10 ~deduction_floor:200 ~overdue_hours:30 ~weights |> ok in
  let full=payment ["task-a";"task-b";"external"] ["keeper-a",1;"keeper-b",1] in
  check bool "complete eligible Snapshot proof can settle" true
    (Result.is_ok (Candle_payout.validate_settlement waiting original (E.Paid full)));
  List.iter (fun keepers ->
    let modified = List.map (fun (event : E.t) -> match event.body with
      | E.Candidates_fenced c -> {event with body=E.Candidates_fenced {c with candidate_keepers=keepers}}
      | _ -> event) original in
    let forged = payment ["task-a";"task-b";"external"] (List.map (fun keeper -> keeper, 1) keepers) in
    check bool "changing only durable Keeper set cannot redirect payout" true
      (Result.is_error (Candle_payout.validate_settlement waiting modified (E.Paid forged))))
    [["keeper-a";"keeper-b";"external-operator"];["keeper-a"]];
  let mixed_eligibility = List.map (fun (event : E.t) -> match event.body with
    | E.Candidates_fenced c -> {event with body=E.Candidates_fenced {c with
        tasks=List.map (fun (id, task) -> id, (match task with
          | E.Found task when id="task-b" -> E.Found {task with assignee=Some "keeper-a"}
          | _ -> task)) c.tasks;
        candidate_keepers=["keeper-a"];
        candidate_task_keepers=["task-a",None;"task-b",Some "keeper-a";"external",None]}}
    | _ -> event) original in
  let only_ineligible_related = List.map (fun (r : A.task_relation) ->
    {r with relation=(if r.task_id="task-a" then A.Related else A.Unrelated)}) full.relations in
  let ineligible_payment = Candle_payment.make ~distribution:{Candle_math.share_rounding=Candle_math.Largest_remainder;tie_break=Candle_math.Name_ascending;deduction_rounding=Candle_math.Floor} ~identity ~grade:(Option.get (Candle_grade.of_string "medium")) ~total_milli:3001
    ~grade_trace:(trace "grade") ~relations:only_ineligible_related ~weights_trace:(trace "weights")
    ~weight_max:10 ~deduction_rate:10 ~deduction_floor:200 ~overdue_hours:30 ~weights:["keeper-a",1] |> ok in
  check bool "another eligible task cannot grant an ineligible task its Keeper" true
    (Result.is_error (Candle_payout.validate_settlement waiting mixed_eligibility (E.Paid ineligible_payment)));
  List.iter (fun (omit_observation,omit_candidate) ->
    let modified=List.map (fun (event : E.t) -> match event.body with
      | E.Candidates_fenced c -> {event with body=E.Candidates_fenced {c with
          tasks=(if omit_observation then List.remove_assoc "task-b" c.tasks else c.tasks);
          candidate_task_ids=(if omit_candidate then List.filter ((<>) "task-b") c.candidate_task_ids else c.candidate_task_ids);
          candidate_keepers=(if omit_candidate then List.filter ((<>) "keeper-b") c.candidate_keepers else c.candidate_keepers)}}
      | _ -> event) original in
    let forged=if omit_candidate then payment ["task-a";"external"] ["keeper-a",1] else full in
    check bool "omitted eligible worker cannot redirect another worker's payout" true
      (Result.is_error (Candle_payout.validate_settlement waiting modified (E.Paid forged))))
    [false,true;true,false;true,true];
  let missing_ineligible=List.map (fun (event : E.t) -> match event.body with
    | E.Candidates_fenced c -> {event with body=E.Candidates_fenced {c with tasks=List.remove_assoc "pending" c.tasks}}
    | _ -> event) original in
  check bool "Snapshot coverage also requires ineligible task observations" true
    (Result.is_error (Candle_payout.validate_settlement waiting missing_ineligible (E.Paid full)))

let test_legacy_boundary_candidates_do_not_dispatch_an_appraiser () =
  with_workspace @@ fun config ->
  let waiting, rows = obligation "legacy-boundary" in
  let tasks = List.map (fun (id, lookup) -> id,
    if id = "task-a" then found "Store the ledger" "keeper-a"
      (E.Done {completed_at=at "2026-09-20T00:00:00Z"})
    else lookup) task_rows in
  let candidate : E.t = {at=confirmed_at;body=E.Candidates
    {goal_id=waiting.goal_id;request_id=waiting.request_id;
     verification_run_id=waiting.verification_run_id;tasks;
     candidate_task_ids=["task-a";"task-b";"external"];
     candidate_keepers=["keeper-a";"keeper-b"];
     candidate_task_keepers=["task-a",Some "keeper-a";"task-b",Some "keeper-b";"external",None]}} in
  append config (rows @ [candidate]);
  let calls = ref 0 in
  let runner ~identity:_ _ = incr calls; Error (A.Transport_unavailable "unexpected dispatch") in
  (match Candle_appraise.settle_one ~now ~appraise:runner ~base_path:config.base_path waiting with
   | Candle_appraise.Rejected _ -> ()
   | _ -> fail "legacy boundary evidence must not be appraised");
  check int "the appraiser was never called" 0 !calls;
  check int "no payment was written" 0 (List.length (paid config waiting.goal_id));
  check bool "the obligation remains waiting" true
    (match Candle_payout.state ~goal_id:waiting.goal_id (events config) with
     | Candle_payout.Waiting _ -> true | _ -> false)

let test_disable_during_appraisal_preserves_the_obligation () =
  List.iter (fun remove_file ->
    with_workspace @@ fun config ->
    let waiting = prepared config "disabled-during-call" in
    let calls = ref [] in
    let runner ~identity request =
      (match request with
       | A.Weights _ ->
         let path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path:config.base_path in
         if remove_file then Sys.remove path else Fs_compat.save_file path "invalid = true\n"
       | A.Grade _ | A.Relation _ -> ());
      make_runner calls ~identity request in
    (match drain config runner with
     | [Candle_appraise.Retry_later _] -> ()
     | _ -> fail "disabled Candle accepted a settlement");
    check int "an accepted model answer cannot override disable" 0 (List.length (paid config waiting.goal_id));
    (match Candle_payout.state ~goal_id:waiting.goal_id (events config) with
     | Candle_payout.Waiting current -> check bool "the original obligation survives" true (current=waiting)
     | _ -> fail "disable consumed the obligation")) [true;false]

let test_disable_before_ledger_decision_preserves_the_obligation () =
  with_workspace @@ fun config ->
  let waiting = prepared config "disable-before-append" in
  let () = match Candle_status.current ~base_path:config.base_path with
    | Candle_config.Enabled _ -> ()
    | Candle_config.Off | Candle_config.Disabled _ -> fail "fixture policy is not enabled" in
  let policy_path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path:config.base_path in
  let policy_text = Fs_compat.load_file policy_path in
  let before = events config in
  let calls = ref [] in
  (* Timestamp generation occurs inside each settlement transaction attempt.
     Disable there to ensure the subsequent availability read refuses append. *)
  let disable_now () = Sys.remove policy_path; now () in
  (match Candle_appraise.settle_one ~now:disable_now ~appraise:(make_runner calls)
           ~base_path:config.base_path waiting with
   | Candle_appraise.Retry_later _ -> ()
   | Candle_appraise.Asked_again _ | Candle_appraise.Rejected _ | Candle_appraise.Settled _ | Candle_appraise.Failed _
   | Candle_appraise.Superseded _ ->
     fail "disable after appraisal did not defer settlement");
  check bool "disable happened after all appraisal stages" true
    (List.exists (fun (_, request) -> A.stage request = "weights") !calls);
  check bool "disabled transaction appended no row" true (events config = before);
  Fs_compat.save_file policy_path policy_text;
  ignore (drain config (make_runner calls));
  ignore (one_payment config waiting.goal_id);
  check int "restored policy settles once" 1 (List.length (paid config waiting.goal_id))

let test_cumulative_overflow_refuses_the_real_settlement () =
  with_workspace @@ fun config ->
  (* Two complete historical payouts leave one milli below the public integer
     limit. This tests cumulative overflow, not the worker's large-ledger scan
     cost: a thousand unrelated obligations can exhaust the scheduling bound
     before the appraiser is reached on CI. *)
  let historical_amount = max_int / 2 in
  let history = List.concat (List.init 2 (fun i ->
    let payment = Candle_payment.make ~distribution:{Candle_math.share_rounding=Candle_math.Largest_remainder;tie_break=Candle_math.Name_ascending;deduction_rounding=Candle_math.Floor}
      ~identity:{A.goal_id="past-" ^ string_of_int i;request_id="past-request";verification_run_id="past-run"}
      ~grade:(Option.get (Candle_grade.of_string "epic")) ~total_milli:historical_amount
      ~grade_trace:(trace "past-grade")
      ~relations:[{A.task_id="past-task";relation=A.Related;trace=trace "past-relation"}]
      ~weights_trace:(trace "past-weights") ~weight_max:1 ~deduction_rate:0
      ~deduction_floor:1000 ~overdue_hours:0 ~weights:["keeper-a",1] |> ok in
    funding_rows confirmed_at payment)) in
  append config history;
  let waiting = prepared ~due_date:None config "overflow" in
  let calls = ref [] in
  (match drain config (make_runner calls) with
   | [Candle_appraise.Rejected _] -> ()
   | _ -> fail "overflowing appraisal was not refused");
  check bool "the actual appraisal reached its weight answer" true
    (List.exists (fun (_, request) -> A.stage request="weights") !calls);
  check int "the new payment was not appended" 0 (List.length (paid config waiting.goal_id));
  let balance = match Candle_balance.of_events ~at:(ok (Candle_stamp.at ~now)) (events config) with
    | Ok balance -> balance | Error error -> fail (Candle_balance.error_to_string error) in
  check int "prior money stays exact" (max_int - 1)
    (Candle_balance.balance balance ~keeper:"keeper-a");
  check int "no other recipient receives a partial credit" 0 (Candle_balance.balance balance ~keeper:"keeper-b");
  (match Candle_payout.state ~goal_id:waiting.goal_id (events config) with
   | Candle_payout.Waiting _ -> () | _ -> fail "overflow consumed the obligation");
  Eio.Switch.run (fun sw ->
    let started_calls = List.length !calls in
    Candle_payout_worker.start ~sw ~config ~appraise:(fun _ -> make_runner calls) ();
    after_pass "overflow refusal in the worker" (fun () -> List.length !calls > started_calls);
    let refused_calls = List.length !calls in
    Candle_payout_worker.pulse ();
    idle ();
    check int "a deterministic ledger refusal is not retried by pulse" refused_calls (List.length !calls))

let test_finite_overflow_retries_after_decay () =
  with_workspace @@ fun config ->
  let historical_amount = max_int / 1000 in
  let history = List.concat (List.init 1000 (fun i ->
    let payment = Candle_payment.make ~distribution:{Candle_math.share_rounding=Candle_math.Largest_remainder;tie_break=Candle_math.Name_ascending;deduction_rounding=Candle_math.Floor}
      ~identity:{A.goal_id="past-" ^ string_of_int i;request_id="past-request";verification_run_id="past-run"}
      ~grade:(Option.get (Candle_grade.of_string "epic")) ~total_milli:historical_amount
      ~grade_trace:(trace "past-grade")
      ~relations:[{A.task_id="past-task";relation=A.Related;trace=trace "past-relation"}]
      ~weights_trace:(trace "past-weights") ~weight_max:1 ~deduction_rate:0
      ~deduction_floor:1000 ~overdue_hours:0 ~weights:["keeper-a",1] |> ok in
    funding_rows confirmed_at payment)) in
  append config history;
  let path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path:config.Workspace.base_path in
  let configured = Fs_compat.load_file path in
  let off = "half_life = \"off\"" in
  Fs_compat.save_file path ("half_life = 1" ^ String.sub configured (String.length off)
    (String.length configured - String.length off));
  let waiting = prepared ~due_date:None config "decay-overflow" in
  let appraise = make_runner (ref []) in
  (match Candle_appraise.settle_one ~now ~appraise ~base_path:config.base_path waiting with
   | Candle_appraise.Retry_later _ -> () | _ -> fail "finite overflow was not retryable");
  check int "retry adds no partial payment" 0 (List.length (paid config waiting.goal_id));
  let later () = now () +. 3600. in
  (match Candle_appraise.settle_one ~now:later ~appraise ~base_path:config.base_path waiting with
   | Candle_appraise.Settled _ -> () | _ -> fail "decay did not free credit capacity");
  (match Candle_appraise.settle_one ~now:later ~appraise ~base_path:config.base_path waiting with
   | Candle_appraise.Superseded _ -> () | _ -> fail "settlement was repeated");
  check int "decay recovery pays exactly once" 1 (List.length (paid config waiting.goal_id))

let test_slow_goal_does_not_block_another_and_wakes_do_not_overlap_it () =
  with_workspace @@ fun config ->
  ignore (prepared config "slow");
  ignore (prepared config "fast");
  let entered, signal_entered = Eio.Promise.create () in
  let release, signal_release = Eio.Promise.create () in
  let slow_grades = ref 0 in
  let calls = ref [] in
  let runner ~identity request =
    (match request with
     | A.Grade _ when identity.A.goal_id="slow" ->
       incr slow_grades;
       if !slow_grades=1 then Eio.Promise.resolve signal_entered ();
       Eio.Promise.await release
     | A.Grade _ | A.Relation _ | A.Weights _ -> ());
    make_runner calls ~identity request in
  Eio.Switch.run (fun sw ->
    Candle_payout_worker.start ~sw ~config ~appraise:(fun _ -> runner) ();
    check bool "the slow appraisal starts" true
      (Candle_payout_worker.For_testing.await_held ~goal_id:"slow" entered);
    Candle_payout_worker.wake ();
    Candle_payout_worker.pulse ();
    after_pass ~goal_id:"fast" "fast Goal while first model is held" (fun () -> paid config "fast" <> []);
    let waiting, signal_waiting = Eio.Promise.create () in
    Eio.Fiber.first
      (fun () ->
        Eio.Promise.resolve signal_waiting ();
        idle ~goal_id:"slow" ();
        fail "held appraisal was reported idle")
      (fun () -> Eio.Promise.await waiting);
    check int "queued wakes cannot overlap an active Goal" 1 !slow_grades;
    Eio.Promise.resolve signal_release ();
    after_pass "slow Goal after model returns" (fun () -> paid config "slow" <> []));
  ignore (one_payment config "fast");
  ignore (one_payment config "slow");
  check int "settled Goal is never appraised again" 1 !slow_grades

let test_clock_reversal_retries_but_malformed_history_rejects () =
  with_workspace @@ fun config ->
  let waiting = prepared config "clock-catchup" in
  let later () = now () +. 60. in
  let future = ok (Candle_stamp.at ~now:later) in
  append config [{E.at=future;body=E.Half_life_set Candle_decay.Off}];
  let calls = ref [] in
  (match Candle_appraise.settle_one ~now ~appraise:(make_runner calls)
      ~base_path:config.base_path waiting with
   | Candle_appraise.Retry_later _ -> () | _ -> fail "early wall clock was not retryable");
  check int "early clock appends no payment" 0 (List.length (paid config waiting.goal_id));
  (match Candle_appraise.settle_one ~now:later ~appraise:(make_runner calls)
      ~base_path:config.base_path waiting with
   | Candle_appraise.Settled _ -> () | _ -> fail "clock catch-up did not settle");
  check int "clock recovery pays exactly once" 1 (List.length (paid config waiting.goal_id));
  let malformed = prepared config "malformed-history" in
  append config [{E.at=confirmed_at;body=E.Half_life_set Candle_decay.Off}];
  (match Candle_appraise.settle_one ~now:later ~appraise:(make_runner calls)
      ~base_path:config.base_path malformed with
   | Candle_appraise.Rejected _ -> () | _ -> fail "reversed historical order became retryable")

(* Only the Add-on port is scripted. The server consumer renders and retains
   original intents, then the real payout worker decides the ledger effect. *)
let addon_reply id state extra =
  let structured_content = `Assoc (["request_id", `String id; "state", `String state] @ extra) in
  Ok {(Mcp_protocol.Mcp_types.tool_result_of_text "scripted Add-on state") with
    structured_content=Some structured_content}
let addon_answer request =
  let output = match Yojson.Safe.Util.(to_string (member "stage" request)) with
    | "grade" -> `Assoc ["grade", `String "medium"]
    | "relation" -> `Assoc ["relation", `String "related"]
    | "weights" ->
      let keepers = Yojson.Safe.Util.(to_list (member "keepers" (member "input" request))) in
      `Assoc ["weights", `Assoc (List.map (fun keeper -> Yojson.Safe.Util.to_string keeper, `Int 1) keepers)]
    | _ -> fail "unexpected appraisal stage" in
  `Assoc ["status", `String "answered"; "output", output; "slot", `String "scripted-addon-exact"]
(* [submitted] is told of each new request. [status] is what the Add-on says of
   the request it holds under an ID. *)
let addon_appraiser ?(slot_endings=(fun _ -> fail "only a refused question needs its slot endings"))
    ?(installation="original-installation") config ~registry ~submitted ~status =
  let call ~arguments =
    match Yojson.Safe.Util.(to_string (member "kind" arguments)) with
    | "read" -> status Yojson.Safe.Util.(to_string (member "request_id" arguments))
    | "submit" ->
      let request = Yojson.Safe.Util.member "request" arguments in
      let id = Yojson.Safe.Util.(to_string (member "request_id" request)) in
      submitted id request;
      status id
    | _ -> fail "unexpected Add-on operation" in
  let store = Lane_addon_store.create ~root:(Filename.concat config.Workspace.base_path "request-ownership") in
  let package_id = "candle-appraiser" in
  let asked ~request_id_at =
    Lane_addon_tool_request_owner.load_chain ~store ~scope:"candle-appraisals" ~request_id_at
    |> Result.map List.length |> Result.map_error Lane_addon_tool_request_owner.error_to_string in
  let retain ~request_id ~request = Lane_addon_tool_request_owner.retain ~store
    ~scope:"candle-appraisals" ~request_id ~installation_id:installation
    ~package_id ~tool:"candle_appraise" ~summary:`Null ~request
    |> Result.map_error (fun error -> Lane_addon_exports.Unavailable (Lane_addon_tool_request_owner.error_to_string error)) in
  Server_candle_appraiser.For_testing.run ~registry ~base_path:config.Workspace.base_path
    ~appraiser:{Candle_appraisal_intent.installation;package=package_id} ~asked ~retain ~call ~slot_endings

let test_retained_addon_results_resume_the_original_payout () =
  with_workspace @@ fun config ->
  let waiting = prepared config "addon-recovery" in
  let records = Hashtbl.create 8 in
  let ready = ref false and submissions = ref 0 in
  let submitted id request =
    incr submissions;
    check bool "each original judgment is submitted once" false (Hashtbl.mem records id);
    Hashtbl.add records id request in
  let status id = match Hashtbl.find_opt records id with
    | None -> addon_reply id "absent" []
    | Some request when !ready -> addon_reply id "finished" ["result", addon_answer request]
    | Some _ -> addon_reply id "pending" [] in
  let appraise = addon_appraiser config ~registry:(Runs.create ()) ~submitted ~status in
  Eio.Switch.run (fun sw ->
    Candle_payout_worker.start ~sw ~config ~appraise ();
    idle ();
    check int "only Grade is pending" 1 !submissions;
    check int "pending judgment cannot authorize payment" 0 (List.length (paid config waiting.goal_id));
    Candle_payout_worker.pulse ();
    idle ();
    check int "a pulse reads the retained original Grade" 1 !submissions;
    ready := true;
    Candle_payout_worker.pulse ();
    after_pass "retained Add-on answers settle original obligation" (fun () -> paid config waiting.goal_id <> []);
    check int "Grade, three original Relations and Weights" 5 !submissions;
    let payment = one_payment config waiting.goal_id in
    check string "same obligation is paid" waiting.request_id payment.identity.request_id;
    check string "trace names the actual answering host slot" "scripted-addon-exact" payment.grade_trace.slot_id;
    Candle_payout_worker.pulse ();
    idle ();
    check int "settled debt is not submitted again" 5 !submissions;
    check int "Paid is appended once" 1 (List.length (paid config waiting.goal_id)))

(* The appraiser is installed anew while a payout is open. Nobody else can read
   what the first installation answered, so the second one is asked every
   question, and its start is the only event. *)
let test_an_appraiser_installed_anew_is_asked_every_question () =
  with_workspace @@ fun config ->
  let waiting = prepared config "another-appraiser" in
  let registry = Runs.create () in
  (* An answer can be read one pass after its question was handed over. *)
  let appraiser ~answers installation =
    let records = Hashtbl.create 8 and asked = ref [] in
    let submitted id request =
      asked := !asked @ [Yojson.Safe.Util.(to_string (member "stage" request)), id];
      Hashtbl.add records id (request, ref false) in
    let status id = match Hashtbl.find_opt records id with
      | None -> addon_reply id "absent" []
      | Some (request, handed_over) when !handed_over && answers request ->
        addon_reply id "finished" ["result", addon_answer request]
      | Some (_, handed_over) -> handed_over := true; addon_reply id "pending" [] in
    addon_appraiser ~installation config ~registry ~submitted ~status, asked in
  let all_but_the_last request = Yojson.Safe.Util.(to_string (member "stage" request)) <> "weights" in
  let first, asked_first = appraiser ~answers:all_but_the_last "first-appraiser" in
  let second, asked_second = appraiser ~answers:(fun _ -> true) "second-appraiser" in
  let present = ref first and installed_anew = ref false in
  let passes count = List.iter (fun _ -> Candle_payout_worker.pulse (); idle ()) (List.init count Fun.id) in
  let every_question = ["grade";"relation";"relation";"relation";"weights"] in
  let stages asked = List.map fst !asked in
  Eio.Switch.run (fun sw ->
    Candle_payout_worker.start ~sw ~config
      ~appraise:(fun why -> !present why)
      ~appraiser_declaration_changed:(fun () ->
        let changed = !installed_anew in
        installed_anew := false;
        changed) ();
    idle ();
    passes 5;
    check (list string) "the first one is asked every question" every_question (stages asked_first);
    check int "and leaves the last one open" 0 (List.length (paid config waiting.goal_id));
    present := second;
    installed_anew := true;
    passes 6);
  check (list string) "the second one is asked every question once" every_question (stages asked_second);
  check (list string) "the first one is asked nothing more" every_question (stages asked_first);
  let payment = one_payment config waiting.goal_id in
  check (list string) "the payout holds the judgments of the second one only" (List.map snd !asked_second)
    ((payment.grade_trace.run_id
      :: List.map (fun (relation : Candle_appraisal.task_relation) -> relation.trace.run_id) payment.relations)
     @ [payment.weights_trace.run_id])

let refused_judgment = `Assoc ["status", `String "input_refused"; "kind", `String "context_overflow"]

(* The Add-on keeps the ending of a request ID for good, so a lost judgment is
   answered only under another one. *)
let test_a_lost_judgment_is_asked_again_and_the_payout_ends ?slot_endings ~lost () =
  with_workspace @@ fun config ->
  let waiting = prepared config "lost-judgment" in
  let records = Hashtbl.create 8 and lane_is_down = ref true and stages = ref [] in
  let submitted id request =
    check bool "a retained attempt is never submitted again" false (Hashtbl.mem records id);
    let stage = Yojson.Safe.Util.(to_string (member "stage" request)) in
    stages := !stages @ [stage, id];
    Hashtbl.add records id
      (if !lane_is_down && String.equal stage "relation" then lost else addon_answer request) in
  let status id = match Hashtbl.find_opt records id with
    | None -> addon_reply id "absent" []
    | Some result -> addon_reply id "finished" ["result", result] in
  let appraise = addon_appraiser ?slot_endings config ~registry:(Runs.create ()) ~submitted ~status in
  let asked () = List.map fst !stages in
  Eio.Switch.run (fun sw ->
    Candle_payout_worker.start ~sw ~config ~appraise ();
    idle ();
    check (list string) "the event of the start asks for the lost relation once more"
      ["grade";"relation";"relation"] (asked ());
    let owed = events config in
    List.iter (fun () ->
      Candle_payout_worker.pulse ();
      idle ();
      check int "a pulse asks for nothing while the lane is down" 3 (List.length !stages)) [();()];
    check bool "a lost judgment writes no ledger row" true (events config = owed);
    lane_is_down := false;
    Candle_payout_worker.wake ();
    after_pass "the next event asks again and the payout ends" (fun () -> paid config waiting.goal_id <> []));
  check (list string) "the kept grade is not asked for again"
    ["grade";"relation";"relation";"relation";"relation";"relation";"weights"] (asked ());
  let payment = one_payment config waiting.goal_id in
  check string "the same obligation is paid" waiting.verification_run_id payment.identity.verification_run_id;
  check (list string) "each judgment names the attempt that answered it"
    (List.filteri (fun index _ -> index >= 3 && index < 6) !stages |> List.map snd)
    (List.map (fun (r : A.task_relation) -> r.trace.run_id) payment.relations)

(* Model slots that cannot take a question refuse it every time. *)
let test_a_refused_judgment_fails_the_payout_and_another_run_is_paid () =
  with_workspace @@ fun config ->
  let refused = prepared config "refused-judgment" in
  let records = Hashtbl.create 8 and takes_relations = ref false and stages = ref [] in
  let submitted id request =
    let stage = Yojson.Safe.Util.(to_string (member "stage" request)) in
    stages := !stages @ [stage, id];
    Hashtbl.add records id
      (if String.equal stage "relation" && not !takes_relations then refused_judgment
       else addon_answer request) in
  let status id = match Hashtbl.find_opt records id with
    | None -> addon_reply id "absent" []
    | Some result -> addon_reply id "finished" ["result", result] in
  let appraise = addon_appraiser ~slot_endings:(fun _ -> Ok [Candle_payout_laws.Refused_it])
    config ~registry:(Runs.create ()) ~submitted ~status in
  let settle () = drain config (appraise Candle_payout_laws.Event) in
  (match settle () with
   | [Candle_appraise.Failed {goal_id;detail=_}] ->
     check string "the payout is reported as failed" refused.goal_id goal_id
   | _ -> fail "a payout that ended unpaid must not be reported as settled");
  (match Candle_payout.state ~goal_id:refused.goal_id (events config), !stages with
   | Candle_payout.Failed (current, E.Judgment_refused {appraisal_id}), ["grade", _; "relation", asked] ->
     check string "the failure names the confirmed run" refused.verification_run_id current.verification_run_id;
     check string "the failure names the refused request" asked appraisal_id
   | _ -> fail "a refused judgment did not end the payout with its reason");
  ignore (settle ());
  check int "a failed payout asks for nothing more" 2 (List.length !stages);
  check int "a refused judgment pays nothing" 0 (List.length (paid config refused.goal_id));
  takes_relations := true;
  let next = confirm_another_run config refused.goal_id in
  ignore (settle ());
  let payment = one_payment config refused.goal_id in
  check string "the later run is paid" next.verification_run_id payment.identity.verification_run_id

(* Use the HTTP mutation boundary and real payout worker. Only model judgment
   is controlled; failed persistence and unrelated edits must not release debt. *)
let test_prompt_mutation_retries_rejected_payout ?(preset=false) ~clear () =
  List.iter (fun key ->
    with_workspace @@ fun config ->
    let bad = "fixture refusal {{appraisal_input}}" in
    let good = "fixture repaired {{appraisal_input}}" in
    let apply request = Server_prompt_override_mutation.apply ~base_path:config.base_path request in
    let applied request = match apply request with
      | Ok _ -> ()
      | Error (Server_prompt_override_mutation.Validation detail
          | Server_prompt_override_mutation.Persistence detail) -> fail detail in
    Fun.protect ~finally:(fun () -> Prompt_registry.clear_prompt_override key) (fun () ->
      if preset then (
        if clear then applied (Server_prompt_override_request.Clear {key})
        else applied (Server_prompt_override_request.Set {key;value=good});
        let snapshot = ok (Prompt_preset.capture ~base_path:config.base_path
          ~name:"repaired" ~description:"repaired appraisal prompt") in
        ok (Prompt_preset.save ~base_path:config.base_path snapshot));
      applied (Server_prompt_override_request.Set {key;value=bad});
      let unchanged_key = if key = Prompt_names.candle_appraiser_grade
        then Prompt_names.candle_appraiser_relation else Prompt_names.candle_appraiser_grade in
      applied (Server_prompt_override_request.Clear {key=unchanged_key});
      if preset then (
        let snapshot = ok (Prompt_preset.capture ~base_path:config.base_path
          ~name:"unchanged" ~description:"unchanged refused appraisal prompt") in
        ok (Prompt_preset.save ~base_path:config.base_path snapshot));
      let waiting = prepared config "prompt-recovery" in
      let calls = ref [] and refusals = ref 0 in
      let appraise (_ : Candle_payout_laws.wake) ~identity request =
        let prompt_key = match request with
          | A.Grade _ -> Prompt_names.candle_appraiser_grade
          | A.Relation _ -> Prompt_names.candle_appraiser_relation
          | A.Weights _ -> Prompt_names.candle_appraiser_weights in
        if String.equal prompt_key key
           && String.equal (Prompt_registry.resolve_prompt key).effective bad
        then (incr refusals; Error (A.Invalid_response "fixture prompt refusal"))
        else make_runner calls ~identity request in
      Eio.Switch.run (fun sw ->
        Candle_payout_worker.start ~sw ~config ~appraise ();
        after_pass "prompt refusal" (fun () -> !refusals = 1);
        Candle_payout_worker.pulse ();
        idle ();
        check int "unchanged prompt stays rejected" 1 !refusals;
        applied (Server_prompt_override_request.Set {key;value=bad});
        idle ();
        check int "identical successful save does not retry rejection" 1 !refusals;
        applied (Server_prompt_override_request.Clear {key=unchanged_key});
        idle ();
        check int "clearing an already default appraisal prompt does not retry" 1 !refusals;
        if preset then (
          ignore (restored config "unchanged");
          idle ();
          check int "identical preset restore does not retry" 1 !refusals);
        applied (Server_prompt_override_request.Clear {key=Prompt_names.keeper});
        idle ();
        check int "unrelated successful mutation does not retry" 1 !refusals;
        (match apply (Server_prompt_override_request.Set {key;value=""}) with
         | Error (Server_prompt_override_mutation.Validation _) -> ()
         | _ -> fail "invalid prompt mutation was not refused");
        idle ();
        check int "invalid mutation does not retry" 1 !refusals;
        let repair = if clear then Server_prompt_override_request.Clear {key}
          else Server_prompt_override_request.Set {key;value=good} in
        let path = Filename.concat (Workspace.masc_dir config) "prompt_overrides.json" in
        let backup = path ^ ".fixture-backup" in
        Sys.rename path backup;
        Unix.mkdir path 0o700;
        Fun.protect ~finally:(fun () -> Unix.rmdir path; Sys.rename backup path) (fun () ->
          (match apply repair with
           | Error (Server_prompt_override_mutation.Persistence _) -> ()
           | _ -> fail "unwritable override store did not refuse mutation");
          idle ();
          check int "failed persistence does not retry" 1 !refusals);
        if preset then (
          let report = restored config "repaired" in
          check int "preset prompt repairs persist" 0 (List.length report.prompt_overrides_result.skipped))
        else applied repair;
        after_pass "same rejected payout after prompt repair" (fun () -> paid config waiting.goal_id <> []);
        let payment = one_payment config waiting.goal_id in
        check string "repair retains original obligation" waiting.request_id payment.identity.request_id;
        check int "refused prompt is not dispatched again" 1 !refusals;
        Candle_payout_worker.pulse ();
        idle ();
        check int "later pulse does not duplicate payment" 1 (List.length (paid config waiting.goal_id)))))
    [Prompt_names.candle_appraiser_grade; Prompt_names.candle_appraiser_relation;
     Prompt_names.candle_appraiser_weights]

let test_configured_grade_and_distribution_reach_the_ledger () =
  List.iter (fun (rounding, tie, deduction, total, expected_shares, expected_amounts, unallocated) ->
    with_workspace @@ fun config ->
    let waiting = prepared config "configured-payout" in
    let path = Config_dir_resolver.candle_toml_path_for_base_path ~base_path:config.base_path in
    Fs_compat.save_file path (Printf.sprintf {|half_life = "off"
[payout]
weight_max = 10
deduction_rate = 10
deduction_floor = 0
share_rounding = "%s"
remainder_tie_break = "%s"
deduction_rounding = "%s"
[payout.grade_criteria]
release = "A verified release outcome"
[payout.grades_milli]
release = %d
|} rounding tie deduction total);
    let release = Option.get (Candle_grade.of_string "release") in
    let appraise (_ : Candle_payout_laws.wake) ~identity:_ request =
      let decision = match request with
        | A.Grade grading ->
          check (list (pair string string)) "configured criteria reach the model"
            ["release","A verified release outcome"]
            (List.map (fun (id, criterion) -> Candle_grade.to_string id, criterion) grading.grades);
          let schema = A.schema request in
          check bool "model schema admits only the configured grade" true
            Yojson.Safe.Util.(member "enum" (member "grade" (member "properties" schema)) = `List [`String "release"]);
          check bool "unconfigured grade is refused" true
            (Result.is_error (A.decode request (`Assoc ["grade",`String "medium"])));
          A.Grade_decided release
        | A.Relation _ -> A.Relation_decided A.Related
        | A.Weights w -> A.Weights_decided (List.map (fun keeper -> keeper,1) w.keepers) in
      Ok {A.decision;trace=trace ("configured-" ^ A.stage request)} in
    Eio.Switch.run (fun sw ->
      Candle_payout_worker.start ~sw ~config ~appraise ();
      after_pass "configured Paid" (fun () -> paid config waiting.goal_id <> []));
    let payment = one_payment config waiting.goal_id in
    check string "configured grade is durable" "release" (Candle_grade.to_string payment.grade);
    check int "configured money reaches payment" total payment.total_milli;
    check (list int) "configured sharing and ties" expected_shares
      (List.map (fun (a : Candle_payment.allocation) -> a.share_milli) payment.allocations);
    check (list int) "configured deduction rounding" expected_amounts
      (List.map (fun (a : Candle_payment.allocation) -> a.amount_milli) payment.allocations);
    check int "unissued remainder is durable" unallocated payment.unallocated_milli;
    (* A different current policy cannot rewrite a recorded grade or distribution. *)
    Fs_compat.save_file path "";
    let replay = ok (Candle_payment.of_yojson (`Assoc (Candle_payment.to_fields payment))) in
    check bool "receipt roundtrip preserves captured policy" true (replay = payment);
    ignore (one_payment config waiting.goal_id))
    ["largest_remainder","name_ascending","down",5,[3;2],[2;1],0;
     "largest_remainder","name_descending","up",5,[2;3],[2;3],0;
     "down","name_ascending","down",5,[2;2],[1;1],1]

let () =
  run "candle_appraisal_flow"
    ["payout",
      [test_case "configured grade and distribution reach ledger" `Quick test_configured_grade_and_distribution_reach_the_ledger
      ;test_case "persisted appraisal prompt set retries rejected payout" `Quick (test_prompt_mutation_retries_rejected_payout ~clear:false)
      ;test_case "preset appraisal prompt set retries rejected payout" `Quick
        (test_prompt_mutation_retries_rejected_payout ~preset:true ~clear:false)
      ;test_case "preset appraisal prompt clear retries rejected payout" `Quick
        (test_prompt_mutation_retries_rejected_payout ~preset:true ~clear:true)
      ;test_case "persisted appraisal prompt clear retries rejected payout" `Quick (test_prompt_mutation_retries_rejected_payout ~clear:true)
      ;test_case "retained Add-on results resume the original payout" `Quick test_retained_addon_results_resume_the_original_payout
      ;test_case "an appraiser that is installed anew is asked every question" `Quick test_an_appraiser_installed_anew_is_asked_every_question
      ;test_case "a lost judgment is asked again and the payout ends" `Quick
        (test_a_lost_judgment_is_asked_again_and_the_payout_ends ~lost:(`Assoc ["status", `String "outcome_unknown"]))
      ;test_case "a question that one slot took is asked again and the payout ends" `Quick
        (test_a_lost_judgment_is_asked_again_and_the_payout_ends ~lost:refused_judgment
          ~slot_endings:(fun _ -> Ok [Candle_payout_laws.Refused_it;Candle_payout_laws.Failed_otherwise]))
      ;test_case "a refused judgment fails the payout and another run is paid" `Quick test_a_refused_judgment_fails_the_payout_and_another_run_is_paid
      ;test_case "finite overflow retries after decay" `Quick test_finite_overflow_retries_after_decay
      ;test_case "clock catch-up retries but malformed history rejects" `Quick test_clock_reversal_retries_but_malformed_history_rejects
      ;test_case "worker pays once with isolated judgments and arithmetic" `Quick test_worker_pays_once_with_isolated_inputs_and_integer_evidence
      ;test_case "equal task titles keep distinct retained appraisals" `Quick test_equal_task_titles_keep_distinct_retained_appraisals
      ;test_case "allowed large weights preserve exact money and Paid evidence" `Quick test_allowed_large_weights_settle_with_exact_money_and_evidence
      ;test_case "invalid weights wait for an event, not a pulse" `Quick test_invalid_weights_wait_for_an_event_not_a_pulse
      ;test_case "provider refusal waits for an event" `Quick test_refused_transport_waits_for_an_event
      ;test_case "pulse retries unavailable transport" `Quick test_transport_recovery_is_retried_by_pulse
      ;test_case "execution refusal holds through pulses and resumes on event" `Quick test_execution_rejection_waits_for_event_and_preserves_preceding_work
      ;test_case "unrelated and external-only work mint nothing" `Quick test_unrelated_and_external_only_work_mint_nothing
      ;test_case "related work done by no Keeper closes as no_related_keepers" `Quick test_related_work_done_by_no_keeper_closes_as_no_related_keepers
      ;test_case "failed due date waits for a new corrected pass" `Quick test_unreadable_due_date_fails_once_and_a_new_pass_can_repair_it
      ;test_case "settlement requires complete Snapshot candidates" `Quick test_settlement_requires_complete_snapshot_candidates
      ;test_case "legacy boundary candidates never dispatch an appraiser" `Quick
          test_legacy_boundary_candidates_do_not_dispatch_an_appraiser
      ;test_case "valid arithmetic cannot authorize an outsider" `Quick test_arithmetic_alone_cannot_authorize_an_outsider
      ;test_case "disable during model call preserves waiting" `Quick test_disable_during_appraisal_preserves_the_obligation
      ;test_case "disable before ledger decision preserves waiting" `Quick test_disable_before_ledger_decision_preserves_the_obligation
      ;test_case "cumulative overflow refuses the real settlement" `Quick test_cumulative_overflow_refuses_the_real_settlement
      ;test_case "slow Goal cannot hold another or overlap itself" `Quick test_slow_goal_does_not_block_another_and_wakes_do_not_overlap_it
]]
