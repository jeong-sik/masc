open Alcotest
module G = Fusion_seat_graph
module T = Fusion_types
module P = Fusion_policy
module R = Patchbay_fusion_receipt
module O = Masc.Fusion_orchestrator

let ok = function Ok v -> v | Error message -> fail message
let graph_ok v = v |> Result.map_error G.error_to_string |> ok
let panel id = G.Seat (T.Panel_seat id)
let judge role = G.Seat (T.Judge_seat role)
let first = T.First "A"
let wire source target : G.cable = {source;target}
let seat_profile ?(firsts=true) ?(min_answered=1) () =
  let group : P.panel_group = {models=["A";"B"];label="";system_prompt="panel prompt";
    web_tools=false;max_output_tokens=Some 17;timeout_s=Some 2.} in
  let first_judge : P.judge_spec = {jmodel="A";jlabel="";jsystem_prompt="first lens";
    jweb_tools=true;jmax_output_tokens=Some 23;jtimeout_s=Some 3.} in
  let profile : P.preset = {name="review";panels=[group];judge="final";judge_system_prompt="final lens";
    judge_max_output_tokens=Some 31;judge_timeout_s=Some 4.;min_answered;
    judges=(if firsts then [first_judge] else [])} in
  let validated = P.Validated_preset.of_preset profile |> Result.map_error P.Validated_preset.invalid_to_string |> ok in
  validated,{P.enabled=true;default_preset=profile.name;staged_judge_group_size=P.default_staged_judge_group_size;presets=[validated]}

let invocation question =
  let request_id = R.make_request_id ~patch_id:"p" ~cable_id:"review" ~preset_slug:"review" ~subject_key:question
      ~input_revision_digest:question |> ok in
  R.build_invocation ~request_id ~patch_id:"p" ~cable_id:"review" ~preset_slug:"review" ~prompt:question |> ok

let answered text : T.judge_synthesis =
  {consensus=[];contradictions=[];partial_coverage=[];unique_insights=[];blind_spots=[];resolved_answer=text;decision=Answer text}
let usage : T.usage = {input_tokens=3;output_tokens=2}
let panel_text : T.panel_outcome -> string = function Answered row -> row.answer | Failed row -> "failed:" ^ row.failed_model
let computed = function O.Computed evidence -> evidence | O.Compute_denied why -> fail (T.deny_reason_label why)
let reloaded graph = G.to_yojson graph |> Yojson.Safe.to_string |> Yojson.Safe.from_string |> G.of_yojson |> ok

let only from graph = List.filter (fun (c:G.cable) ->
  not (G.equal_node c.target (judge first)) || G.equal_node c.source (panel from)) graph

let strict_graph () =
  let preset, policy = seat_profile () in
  let graph = G.default preset in
  check bool "default includes the distinct panel and judge called A" true
    (List.mem (panel "A") (G.nodes preset) && List.mem (judge first) (G.nodes preset));
  let refused want graph = match G.validate ~policy ~preset:"review" graph with
    | Error actual -> check bool (G.error_to_string actual) true (want actual)
    | Ok _ -> fail "invalid wiring was accepted" in
  let dead = wire (judge T.Single) (judge first) in
  refused (fun error ->
    error = G.Cycle (judge first) || error = G.Cycle (judge T.Single)) (dead::graph);
  refused (fun e -> e=G.Unknown_seat (T.Panel_seat "gone")) (wire G.Input (panel "gone")::graph);
  let invalid = wire G.Input (judge first) in
  refused (fun e -> e=G.Invalid_cable invalid) (invalid::graph);
  refused (fun e -> e=G.Duplicate_cable (List.hd graph)) (List.hd graph::graph);
  refused (fun e -> e=G.Multiple_outputs) (wire (judge first) G.Output::graph);
  refused (fun e -> e=G.Unreachable_output) [wire (judge T.Single) G.Output];
  refused (fun e -> e=G.Missing_output) [];
  check bool "disabled before effects" true
    (G.validate ~policy:{policy with enabled=false} ~preset:"review" graph = Error (G.Policy_denied T.Disabled));
  check bool "unknown preset is explicit" true
    (G.validate ~policy ~preset:"missing" graph = Error (G.Policy_denied (T.Preset_unknown "missing")));
  check bool "empty and missing are distinct" true (Result.is_error (G.of_yojson (`Assoc [])));
  check bool "ambiguous saved source is refused" true
    (Result.is_error (G.of_yojson (`Assoc ["cables",`List [`Assoc ["source",G.node_to_yojson G.Input;
      "source",G.node_to_yojson (panel "A");"target",G.node_to_yojson G.Output]]])));
  check bool "wire round trip" true (reloaded graph=graph)

type judge_call = {question:string;route:string;panels:string list;priors:(string*string) list}

let with_provider ?(meet=ignore) run =
  let calls = ref [] in
  let module Panel = struct
    let run ~base_dir:_ ~sw:_ ~net:_ ~groups ~prompt ?on_tool_trace:_ ?on_seat_routes:_ () =
      meet prompt;
      List.concat_map (fun (g:P.panel_group) ->
        check string "real group prompt" "panel prompt" g.system_prompt;
        check (option int) "real group budget" (Some 17) g.max_output_tokens;
        check (option (float 0.)) "real group deadline" (Some 2.) g.timeout_s;
        List.map (fun model ->
          let id = P.panelist_id ~label:g.label ~model in
          if prompt="partial" && id="A" then T.Failed {failed_model=id;reason=T.Timeout;usage}
          else T.Answered {model=id;answer=prompt ^ "/" ^ id;usage}) g.models) groups
  end in
  let module Judge = struct
    let record ~model ~prompt ~web_tools ~max_tokens ~timeout_s ~question ~panel ~priors =
      let first = model="A" in
      check string "real judge prompt" (if first then "first lens" else "final lens") prompt;
      check (option int) "real judge budget" (Some (if first then 23 else 31)) max_tokens;
      check (option (float 0.)) "real judge deadline" (Some (if first then 3. else 4.)) timeout_s;
      check bool "real judge tools" first web_tools;
      let panels = List.map panel_text panel in
      let priors = List.map (fun (k,(s:T.judge_synthesis)) -> k,s.resolved_answer) priors in
      calls := {question;route=model;panels;priors} :: !calls;
      if question="judge-fails" && first then Error (T.Timeout,usage)
      else Ok (answered (question ^ "/" ^ model ^ "[" ^ String.concat "," (panels @ List.map snd priors) ^ "]"),usage)
    let run ~base_dir:_ ~sw:_ ~net:_ ?max_tokens ?timeout_s ~judge_system_prompt ~judge_model
        ~question ~panel ~web_tools ?tool_trace:_ ?seat_route:_ () =
      record ~model:judge_model ~prompt:judge_system_prompt ~web_tools ~max_tokens ~timeout_s ~question ~panel ~priors:[]
    let run_meta ~base_dir:_ ~sw:_ ~net:_ ?max_tokens ?timeout_s ~judge_system_prompt ~judge_model
        ~question ~panel ~priors ~web_tools ?tool_trace:_ ?seat_route:_ () =
      record ~model:judge_model ~prompt:judge_system_prompt ~web_tools ~max_tokens ~timeout_s ~question ~panel ~priors
    let run_refine ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
        ~question:_ ~panel:_ ~prior:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () = fail "unexpected refine call"
  end in
  let module Compute = O.For_testing.Make(Panel)(Judge) in
  Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
    let net = Eio.Stdenv.net env in
    let graph policy graph question =
      Compute.compute_graph_for_patch ~base_dir:"." ~sw ~net ~policy ~graph:(reloaded graph)
        ~invocation:(invocation question) |> graph_ok |> computed in
    let flat policy question = Compute.compute_for_patch ~base_dir:"." ~sw ~net ~policy ~invocation:(invocation question) |> computed in
    run ~graph ~flat ~calls))

let run_rewired () =
  let awaiting_left,release_left = Eio.Promise.create () in
  let awaiting_right,release_right = Eio.Promise.create () in
  let meet = function
    | "left" -> Eio.Promise.resolve release_left (); Eio.Promise.await awaiting_right
    | "right" -> Eio.Promise.resolve release_right (); Eio.Promise.await awaiting_left
    | _ -> () in
  with_provider ~meet (fun ~graph ~flat:_ ~calls ->
    let preset,policy = seat_profile () in
    let wiring = G.default preset in
    let results = Eio.Fiber.List.map (fun (question,id) ->
        graph policy (only id wiring) question) ["left","A"; "right","B"] in
    let check_input question id (e:T.deliberation_evidence) =
      let answer=question ^ "/" ^ id in
      check (list string) "isolated seat does not allocate a call" [answer] (List.map panel_text e.panel);
      let prior = question ^ "/A[" ^ answer ^ "]" in
      let called route = List.find (fun x -> x.route=route && x.question=question) !calls in
      check (list string) "first judge sees the panel selected by the saved cable" [answer] (called "A").panels;
      check (list string) "final has no implicit raw panel" [] (called "final").panels;
      check (list (pair string string)) "final gets its own request's wired synthesis" ["A",prior] (called "final").priors;
      check string "terminal from the selected final" (question ^ "/final[" ^ prior ^ "]") (Result.get_ok e.judge).resolved_answer in
    List.iter2 (fun (question,id) result -> check_input question id result)
      ["left","A"; "right","B"] results;
    check int "two judges per invocation" 4 (List.length !calls))

let distinct_judge_inputs () = with_provider (fun ~graph ~flat:_ ~calls ->
  let preset,policy = seat_profile ~min_answered:2 () in
  let wiring = [wire G.Input (panel "A"); wire G.Input (panel "B");
    wire (panel "A") (judge first); wire (panel "B") (judge T.Single);
    wire (judge first) (judge T.Single); wire (judge T.Single) G.Output] in
  let evidence = graph policy wiring "split" in
  check (list string) "both live panels ran" ["split/A";"split/B"] (List.map panel_text evidence.panel);
  let first_call = List.find (fun call -> call.route="A") !calls in
  let final_call = List.find (fun call -> call.route="final") !calls in
  check (list string) "first judge selected its wired panel" ["split/A"] first_call.panels;
  check (list string) "terminal selected its separate raw panel" ["split/B"] final_call.panels;
  check (list (pair string string)) "terminal also received the connected synthesis"
    ["A","split/A[split/A]"] final_call.priors;
  let too_few = graph policy (only "A" (G.default preset)) "one" in
  check bool "removing the other active panel can break the preset's quorum" true
    (too_few.judge = Error (T.Panels_unavailable (T.Quorum_shortfall {answered=1;required=2})));
  check bool "no judge was allocated below quorum" false
    (List.exists (fun call -> call.question="one") !calls))

let failures_and_flat () = with_provider (fun ~graph ~flat ~calls ->
  let preset,policy = seat_profile () in
  let e = graph policy (G.default preset) "partial" in
  check (list string) "typed panel failure and healthy input are both retained" ["failed:A";"partial/B"] (List.map panel_text e.panel);
  let failed = graph policy (G.default preset) "judge-fails" in
  check bool "failed predecessor reaches terminal with its original reason" true (failed.judge=Error T.Timeout);
  check bool "failed judge's own usage is counted once" true (failed.judge_usage=usage);
  check bool "downstream model did not run on missing synthesis" false
    (List.exists (fun x -> x.question="judge-fails" && x.route="final") !calls);
  let mixed = [wire G.Input (panel "A"); wire G.Input (panel "B");
    wire (panel "B") (judge first); wire (panel "A") (judge T.Single);
    wire (judge first) (judge T.Single); wire (judge T.Single) G.Output] in
  let survived = graph policy mixed "partial" in
  check string "a healthy wired prior remains usable alongside a failed raw panel"
    "partial/final[failed:A,partial/A[partial/B]]" (Result.get_ok survived.judge).resolved_answer;
  let raw = graph policy mixed "judge-fails" in
  check string "a healthy wired raw panel remains usable after one judge fails"
    "judge-fails/final[judge-fails/A]" (Result.get_ok raw.judge).resolved_answer;
  let flat_preset,flat_policy = seat_profile ~firsts:false () in
  check bool "a flat preset's default has the native evidence" true
    (T.equal_deliberation_evidence (flat flat_policy "flat") (graph flat_policy (G.default flat_preset) "flat")))

let () = run "Fusion seat graph" ["wiring", [
  test_case "typed saved cables and policy admission" `Quick strict_graph;
  test_case "rewired panels and judge syntheses stay with concurrent inputs" `Quick run_rewired;
  test_case "two active judges receive their own raw and synthesized inputs" `Quick distinct_judge_inputs;
  test_case "panel and judge failures, usage, and flat evidence" `Quick failures_and_flat]]
