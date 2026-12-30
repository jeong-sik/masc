open Alcotest
module G = Panel_seat_graph
module T = Panel_types
module O = Masc.Panel_orchestrator
module M = Masc.Panel_model_call
module A = Panel_attribution

let ok = function Ok value -> value | Error reason -> fail reason
let graph_ok result = result |> Result.map_error G.error_to_string |> ok
let usage = T.reported_usage ~input:3 ~output:2
let step id kind inputs : G.step = { id; kind; inputs }
let spec id : G.model =
  { order = "shared"; instructions = "For " ^ id; web_tools = false;
    max_output_tokens = Some 31; timeout_s = Some 2. }
let model id source = step id (G.Model (spec id)) [source]
let collect id required sources = step id (G.Collect required) sources
let compare_step id source = step id (G.Compare (spec id)) [source]
let plan nodes output =
  G.compile (step "q" G.Input [] :: nodes @ [step "out" G.Output [output]]) |> graph_ok

let route seat success : T.seat_route =
  { seat; route = "shared"; answered_by = (if success then Some "runtime" else None);
    failed_attempts = [] }

module C = Panel_collection

let synthesis ?(sources=[]) text : T.judge_synthesis =
  { consensus = (match sources with
        | [] -> []
        | _ :: _ -> [{text; supporting_models = sources}]);
    contradictions = []; partial_coverage = []; unique_insights = []; blind_spots = [];
    resolved_answer = text; decision = Answer text }

let unexpected id _ = fail ("unexpected comparison " ^ id)
let echo id prompt : (string, T.panel_failure) result = Ok (prompt ^ "/" ^ id)
let providers ?(compare=unexpected) (answer : string -> string -> (string, T.panel_failure) result) : O.calls =
  let model ~id ~model ~prompt =
    check bool "model retains its own settings" true (model = spec id);
    let result = answer id prompt in
    let outcome = match result with
      | Ok text -> T.Answered {model = id; answer = text; usage}
      | Error reason -> T.Failed {failed_model = id; reason; usage} in
    let trace = {T.empty_tool_trace with observed_actors = [T.Panel_actor id]} in
    {M.outcome; traces = [trace]; route = route (T.Panel_seat id) (Result.is_ok result)}
  in
  let compare ~id ~model ~input =
    check bool "comparison retains its own settings" true (model = spec id);
    let result = match compare id input with
      | Error failure -> Error (failure, usage)
      | Ok synthesis ->
          match A.check (C.scope input) synthesis with
          | Ok checked -> Ok (checked, usage)
          | Error detail -> Error (T.Parse_error detail, usage)
    in
    result, [], [route (T.Judge_seat (T.Comparison id)) (Result.is_ok result)]
  in
  {O.model; compare}

let evaluate calls plan question = O.evaluate ~calls ~plan ~question |> graph_ok
let public evidence = match ok (T.resolve_output evidence) with
  | T.Available result -> result
  | T.Unavailable _ -> fail "expected a successful output"
let text evidence = match public evidence with
  | T.One (T.Model_text text) -> text
  | _ -> fail "expected one text output"
let check_output label expected (evidence:T.deliberation_evidence) =
  check bool label true (T.equal_output expected evidence.output)

let single_and_chained () =
  let calls = providers echo in
  let single = plan [model "copy" "q"; model "unwired" "q"] "copy" in
  let first = evaluate calls single "hello" in
  check_output "return the only connected model" (T.Returned (T.Panel_seat "copy")) first;
  check string "plain text has no decision" "hello/copy" (text first);
  check bool "no implicit comparison" true (first.judges = []);
  check bool "no disconnected cost" true (T.equal_usage first.panel_usage usage);
  check bool "actual tool actors" true (first.tool_trace.observed_actors = [T.Panel_actor "copy"]);
  let chained = plan [model "write" "read"; model "read" "q"] "write" in
  let run id prompt = match id, prompt with
    | "read", "private" -> Ok "approved excerpt"
    | "write", "approved excerpt" -> Ok "ready"
    | _ -> fail "a model saw a value outside its input" in
  let result = evaluate (providers run) chained "private" in
  check string "connected follow-up" "ready" (text result);
  check int "same route, two distinct steps" 2 (List.length result.seat_routes)

let ordered_collection () =
  let calls = providers (fun id prompt ->
    if id = "broken" then Error (T.Provider_error "private diagnostics") else echo id prompt) in
  let nodes = [model "a" "q"; model "broken" "q"; model "b" "q";
               collect "responses" 2 ["b"; "q"; "broken"; "a"]] in
  let result = evaluate calls (plan nodes "responses") "Q" in
  check_output "collection follows its cables"
    (T.Collected {responses=[T.Panel_seat "b"; T.Panel_seat "a"];
                  missing=[{input_id="broken"; blocked_by=Failed_input (Panel_seat "broken")}]}) result;
  check bool "collection has no inferred decision or diagnostics" true
    (public result = T.Responses {responses=["b", T.Model_text "Q/b"; "a", T.Model_text "Q/a"]; missing_count=1});
  let replies = `List [`Assoc ["id", `String "b"; "answer", `String "Q/b"];
                       `Assoc ["id", `String "a"; "answer", `String "Q/a"]] in
  let follow id prompt : (string, T.panel_failure) result =
    if id = "next" then (
      let expected = `Assoc ["question", `String "Q"; "missing", `List [`String "broken"];
                             "responses", replies] in
      check bool "explicit context, no provider details" true
        (Yojson.Safe.equal expected (Yojson.Safe.from_string prompt));
      Ok "combined")
    else if id = "broken" then Error (T.Provider_error "private diagnostics")
    else echo id prompt in
  let result = evaluate (providers follow) (plan (model "next" "responses" :: nodes) "next") "Q" in
  check string "the collection feeds an ordinary call" "combined" (text result);
  check (option int) "all invocations counted" (Some 4) result.panel_usage.total_attempts

let skipped_inputs () =
  (* One failure blocks three calls. Exactly two are direct inputs of the
     selected collection. Counting provider failures would understate it. *)
  let graph = plan [
    model "ok" "q"; model "broken" "q"; model "skipped" "broken";
    model "left" "skipped"; model "right" "skipped";
    collect "result" 1 ["q"; "left"; "ok"; "right"]] "result" in
  let run id _ : (string, T.panel_failure) result = match id with
    | "ok" -> Ok "available"
    | "broken" -> Error (T.Provider_error "private")
    | _ -> fail "a blocked model was invoked" in
  let result = evaluate (providers run) graph "Q" in
  check bool "count only unavailable direct inputs" true
    (public result = T.Responses {responses=["ok", T.Model_text "available"]; missing_count=2});
  let omission input_id : T.missing_input = {input_id; blocked_by=Failed_input (Panel_seat "broken")} in
  check_output "retain both skipped inputs and the failure that stopped them"
    (T.Collected {responses=[Panel_seat "ok"]; missing=[omission "left"; omission "right"]}) result

let local_thresholds () =
  let run id prompt : (string, T.panel_failure) result = match id with
    | "a" -> Error (T.Provider_error "private")
    | "b" -> echo id prompt
    | "fallback" ->
        let open Yojson.Safe.Util in
        let fields = Yojson.Safe.from_string prompt |> to_assoc in
        check bool "no implicit question" false (List.mem_assoc "question" fields);
        check (list string) "direct missing predecessor only" ["skipped"]
          (List.assoc "missing" fields |> to_list |> List.map to_string);
        Ok "usable"
    | _ -> fail ("no call should start at " ^ id) in
  let calls = providers run in
  let blocked = [model "a" "q"; model "b" "q"; collect "both" 2 ["a"; "q"; "b"];
                 model "skipped" "both"] in
  let result = evaluate calls (plan blocked "skipped") "ask" in
  check_output "a question never counts as an answer"
    (T.Blocked (T.Too_few_inputs {collector="both";shortage=T.Quorum_shortfall {answered=1; required=2}})) result;
  check int "a blocked node allocates no route" 2 (List.length result.seat_routes);
  let recovered = [collect "some" 1 ["skipped"; "b"]; model "fallback" "some"] @ blocked in
  let result = evaluate calls (plan recovered "fallback") "ask" in
  check string "local failure leaves another branch usable" "usable" (text result);
  check int "a shared input executes once" 3 (List.length result.panel);
  let none = plan [model "a" "q"; collect "one" 1 ["q";"a"]] "one" in
  check_output "zero answers" (T.Blocked (T.Too_few_inputs {collector="one";shortage=T.No_panel_answers {total=1}}))
    (evaluate calls none "ask");
  let direct = evaluate calls (plan [model "a" "q"; model "skipped" "a"] "skipped") "ask" in
  check_output "preserve the causal failure" (T.Blocked (T.Failed_input (T.Panel_seat "a"))) direct;
  check bool "no public answer on failure" true (ok (T.resolve_output direct) = T.Unavailable (T.Call_failed (T.Provider_error "private")))

let attempts_are_not_replies () =
  let module Seat = Masc.Panel_seat in
  let graph = plan [
    model "a" "q"; model "b" "q"; model "c" "q";
    collect "answers" 3 ["a"; "q"; "b"; "c"]; compare_step "review" "answers"
  ] "review" in
  let run last compare =
    let calls = providers ~compare (fun id prompt ->
      if id = "c" then last else echo id prompt) in
    let model ~id ~model ~prompt =
      if id <> "a" then calls.model ~id ~model ~prompt
      else
        (* The second candidate also answers b. Attempts, runtime names
           and original text must not change the set of answering inputs. *)
        let attempt = function
          | "first" -> Error (T.Provider_error "refused" : T.panel_failure)
          | "runtime" -> echo id prompt
          | _ -> fail "undeclared candidate" in
        let walk = Seat.walk {first="first"; rest=["runtime"]} ~attempt in
        let route = Seat.seat_route ~seat:(T.Panel_seat id) ~route:model.order
          ~to_attempt_failure:(fun error -> T.Panel_attempt_failed error) walk in
        match walk with
        | Seat.Exhausted _ -> fail "second candidate can answer"
        | Seat.Answered {answer; _} ->
            {M.outcome=T.Answered {model=id; answer; usage=T.add_usage usage usage};
             traces=[]; route} in
    evaluate {calls with model} graph "Q" in
  let blocked = run (Error T.Timeout) unexpected in
  check_output "retry and original cannot replace the missing input"
    (T.Blocked (T.Too_few_inputs {collector="answers";
      shortage=T.Quorum_shortfall {answered=2; required=3}})) blocked;
  let compare _ (input:C.t) =
    check (option string) "original remains available separately" (Some "Q") input.question;
    let ids = List.map (function
      | C.Text answer -> answer.model
      | C.Analysis _ -> fail "unexpected comparison input") input.replies in
    check (list string) "one reply per connected call" ["a"; "b"; "c"] ids;
    Ok (synthesis ~sources:ids "ready") in
  let result = run (Ok "Q/c") compare in
  check_output "all inputs allow the comparison"
    (T.Returned (T.Judge_seat (T.Comparison "review"))) result;
  check (option int) "provider attempts are still accounted for" (Some 4)
    result.panel_usage.total_attempts

let comparisons () =
  let nodes = [model "a" "q"; model "b" "q"; collect "only-a" 1 ["q";"a"];
               compare_step "check" "only-a"; collect "mixed" 2 ["check";"b"];
               compare_step "review" "mixed"] in
  let compare id (input:C.t) = match id, input.replies with
    | "check", [Text answer] ->
        check (option string) "requested question" (Some "ask") input.question;
        check string "only the connected answer" "a" answer.model;
        Ok (synthesis ~sources:["a"] "finding")
    | "review", [Analysis ("check", _); Text answer] ->
        check (option string) "no question cable" None input.question;
        check string "only the connected raw answer follows the comparison" "b" answer.model;
        Ok (synthesis ~sources:["b";"a"] "ready")
    | _ -> unexpected id input in
  let evidence = evaluate (providers ~compare echo) (plan nodes "review") "ask" in
  check bool "selected comparison keeps its decision" true
    (public evidence = T.One (T.Compared {resolved_answer="ready"; decision=T.Answer "ready"}));
  check (option int) "two comparisons" (Some 2) evidence.judge_usage.total_attempts;
  let compare id input = if id = "check" then Ok (synthesis "no sources") else compare id input in
  let result = evaluate (providers ~compare echo) (plan nodes "review") "ask" in
  (match ok (T.resolve_output result) with
   | T.Unavailable (T.Comparison_failed (T.Parse_error _)) -> ()
   | _ -> fail "a prior cannot introduce an uncited source");
  let compare _ _ = Ok (synthesis ~sources:["b"] "unwired") in
  let result = evaluate (providers ~compare echo) (plan nodes "check") "ask" in
  (match ok (T.resolve_output result) with
   | T.Unavailable (T.Comparison_failed (T.Parse_error _)) -> ()
   | _ -> fail "another model's answer cannot be credited through an absent cable");
  let compare _ _ = Error (T.Timeout : T.judge_failure) in
  let result = evaluate (providers ~compare echo) (plan (model "after" "check" :: nodes) "after") "ask" in
  check_output "failed comparison prevents the follow-up" (T.Blocked (T.Failed_input (T.Judge_seat (T.Comparison "check")))) result;
  check bool "timeout is preserved" true
    (ok (T.resolve_output result) = T.Unavailable (T.Comparison_failed T.Timeout));
  check bool "only the failed comparison is charged" true (T.equal_usage result.judge_usage usage);
  check int "only the model on this path ran" 1 (List.length result.panel)

let comparison_prompts () =
  let graph = plan [
    model "a" "q"; model "b" "q"; model "failed" "q";
    collect "sources" 2 ["b"; "a"]; compare_step "check" "sources";
    model "direct" "check";
    collect "brief" 2 ["b"; "check"; "failed"]; model "via-brief" "brief";
    collect "outputs" 2 ["direct"; "via-brief"];
  ] "outputs" in
  let run (decision, resolved_answer) =
    let expected : T.judge_synthesis =
      { consensus = [{text = "shared"; supporting_models = ["b"; "a"]}]
      ; contradictions = [
          { topic = "timing"; positions = ["b", "wait"; "a", "now"]
          ; evidence = ["first observation"; "second observation"] }]
      ; partial_coverage = [
          {gap_topic = "cost"; addressed_by = ["a"]; missing = Some "estimate"};
          {gap_topic = "risk"; addressed_by = ["b"]; missing = None};
          {gap_topic = "scope"; addressed_by = []; missing = Some ""}]
      ; unique_insights = [{insight_text = "조건을 확인하세요.\n"; from_model = "b"}]
      ; blind_spots = ["impact"]
      ; resolved_answer
      ; decision
      }
    in
    let compare _ (input:C.t) =
      check bool "the comparison receives both sources in cable order" true
        (List.map C.reference input.replies = [T.Panel_seat "b"; T.Panel_seat "a"]);
      Ok expected
    in
    let read_comparison response =
      let open Yojson.Safe.Util in
      check string "comparison utility id" "check" (member "id" response |> to_string);
      let actual = member "comparison" response |> Yojson.Safe.to_string
        |> Panel_judge_parse.of_string |> ok in
      check bool "the comparison codec recovers every field" true
        (T.equal_judge_synthesis expected actual)
    in
    let run_model id prompt : (string, T.panel_failure) result =
      match id with
      | "a" | "b" -> echo id prompt
      | "failed" -> Error (T.Provider_error "private")
      | "direct" ->
          read_comparison (Yojson.Safe.from_string prompt);
          Ok "direct result"
      | "via-brief" ->
          let open Yojson.Safe.Util in
          let batch = Yojson.Safe.from_string prompt in
          check (list string) "a missing input stays separate from coverage gaps" ["failed"]
            (member "missing" batch |> to_list |> List.map to_string);
          (match member "responses" batch |> to_list with
           | [answer; comparison] ->
               check string "the raw answer stays first" "Q/b" (member "answer" answer |> to_string);
               read_comparison comparison
           | _ -> fail "expected the raw answer followed by the comparison");
          Ok "collected result"
      | _ -> fail ("unexpected model " ^ id)
    in
    let result = evaluate (providers ~compare run_model) graph "Q" in
    check bool "both recipients used the same comparison" true
      (public result = T.Responses {
        responses=["direct", T.Model_text "direct result"; "via-brief", T.Model_text "collected result"];
        missing_count=0})
  in
  List.iter run [
    T.Answer "yes", "agreed";
    T.Recommend {action = "wait"; rationale = "check costs"}, "pause";
    T.Insufficient {missing_for_decision = ["estimate"; "timeline"]}, "";
  ]

let independent_progress () =
  let graph = plan [
    model "slow" "q"; model "fast" "q"; model "follow" "fast";
    collect "join" 2 ["follow";"slow"]
  ] "join" in
  let started, start = Eio.Promise.create () in
  let resumed, resume = Eio.Promise.create () in
  let answer id prompt =
    match id with
    | "slow" ->
        Eio.Promise.resolve start ();
        Eio.Promise.await resumed;
        Ok "late"
    | "fast" -> Ok "early"
    | "follow" ->
        Eio.Promise.await started;
        check string "the follow-up reads only its own input" "early" prompt;
        Eio.Promise.resolve resume ();
        Ok "ready"
    | _ -> fail "unexpected call" in
  let result = evaluate (providers answer) graph "ask" in
  check bool "a follow-up can finish while an unrelated input is still pending" true
    (public result = T.Responses {
      responses=["follow", T.Model_text "ready"; "slow", T.Model_text "late"]; missing_count=0});
  check (list string) "evidence follows graph order independently of completion order"
    ["slow";"fast";"follow"]
    (List.map (fun (row:T.panel_answer) -> row.model) (T.answered_of result.panel))

let concurrent_inputs () =
  let plan = plan [model "a" "q"; model "b" "q"; collect "both" 2 ["b";"a"]] "both" in
  let started = ref [] in
  let run id prompt =
    started := (id, prompt) :: !started;
    Eio.Fiber.yield ();
    echo id prompt in
  let calls = providers run in
  let results = Eio.Fiber.List.map (evaluate calls plan) ["left"; "right"] in
  check int "each connected call ran once for each request" 4 (List.length !started);
  List.iter2 (fun question evidence ->
    check bool "only this request in cable order" true
      (public evidence = T.Responses {
        responses=["b", T.Model_text (question ^ "/b"); "a", T.Model_text (question ^ "/a")];
        missing_count=0}))
    ["left";"right"] results

let wrong_identity () =
  let plan = plan [model "call" "q"] "call" in
  let calls = providers echo in
  let model ~id ~model ~prompt =
    let row = calls.model ~id ~model ~prompt in
    {row with outcome = T.Answered {model="other"; answer="surprise"; usage}} in
  match O.evaluate ~calls:{calls with model} ~plan ~question:"private" with
  | Error (G.Panel_results_mismatch {expected=["call"]; actual=["other"]}) -> ()
  | _ -> fail "a provider cannot answer for another step"

let () =
  let case label test = test_case label `Quick (fun () -> Eio_mock.Backend.run test) in
  run "Patchbay execution" ["wiring", [
    case "single calls and ordinary follow-ups" single_and_chained;
    case "collect and forward in cable order" ordered_collection;
    case "one failure can block two directly connected inputs" skipped_inputs;
    case "each collection enforces its own minimum" local_thresholds;
    case "fallback attempts count as one reply for the same input" attempts_are_not_replies;
    case "a comparison may only cite connected sources" comparisons;
    case "direct and collected comparison prompts use the comparison schema" comparison_prompts;
    case "a follow-up waits only on its own predecessors" independent_progress;
    case "overlapping requests keep independent values" concurrent_inputs;
    case "reject mismatched identities" wrong_identity]]
