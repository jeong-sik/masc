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
let all_connected =
  [ wire G.Input (panel "A"); wire G.Input (panel "B");
    wire (panel "A") (judge first); wire (panel "B") (judge first);
    wire (judge first) (judge T.Single); wire (judge T.Single) G.Output ]

let seat_profile ?(min_answered=1) () =
  let group : P.panel_group = {models=["A";"B"];label="";system_prompt="panel prompt";
    web_tools=false;max_output_tokens=Some 17;timeout_s=Some 2.} in
  let first_judge : P.judge_spec = {jmodel="A";jlabel="";jsystem_prompt="first lens";
    jweb_tools=true;jmax_output_tokens=Some 23;jtimeout_s=Some 3.} in
  let judge : P.judge_spec = {jmodel="final";jlabel="single";jsystem_prompt="final lens";
    jmax_output_tokens=Some 31;jtimeout_s=Some 4.;jweb_tools=false} in
  let profile : P.preset = {name="review";panels=[group];judge;min_answered;judges=[first_judge]} in
  P.Validated_preset.of_preset profile |> Result.map_error P.Validated_preset.invalid_to_string |> ok

let invocation question =
  let request_id = R.make_request_id ~patch_id:"p" ~cable_id:"review" ~preset_slug:"review" ~subject_key:question
      ~event_id:question |> ok in
  R.build_invocation ~request_id ~preset_slug:"review" ~prompt:question |> ok

let answered text : T.judge_synthesis =
  {consensus=[];contradictions=[];partial_coverage=[];unique_insights=[];blind_spots=[];resolved_answer=text;decision=Answer text}
let usage : T.usage = T.reported_usage ~input:3 ~output:2
let panel_text : T.panel_outcome -> string = function Answered row -> row.answer | Failed row -> "failed:" ^ row.failed_model

let only from graph = List.filter (fun (c:G.cable) ->
  not (G.equal_node c.target (judge first)) || G.equal_node c.source (panel from)) graph

let strict_graph () =
  let preset = seat_profile () in
  let graph = all_connected in
  check bool "default includes the distinct panel and judge called A" true
    (List.mem (panel "A") (G.nodes preset) && List.mem (judge first) (G.nodes preset));
  let refused want graph = match G.validate_preset preset graph with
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
  refused (fun e -> e=G.Missing_output) []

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
      let scope = Fusion_attribution.scope ~panel ~priors in
      let priors = List.map (fun (k,(s:Fusion_attribution.checked)) -> k,s.synthesis.resolved_answer) priors in
      calls := {question;route=model;panels;priors} :: !calls;
      if question="judge-fails" && first then Error (T.Timeout,usage)
      else
        let synthesis = answered (question ^ "/" ^ model ^ "[" ^ String.concat "," (panels @ List.map snd priors) ^ "]") in
        let synthesis =
          match question, first with
          | "unwired", true ->
              { synthesis with consensus = [{text="unsupported";supporting_models=["B"]}] }
          | "inherited", _ ->
              { synthesis with consensus = [{text="supported";supporting_models=["A"]}] }
          | "unmentioned", false ->
              { synthesis with consensus = [{text="unsupported";supporting_models=["A"]}] }
          | _ -> synthesis
        in
        match Fusion_attribution.check scope synthesis with
        | Ok checked -> Ok (checked,usage)
        | Error reason -> Error (T.Parse_error reason,usage)
    let run ~base_dir:_ ~sw:_ ~net:_ ?max_tokens ?timeout_s ~judge_system_prompt ~judge_model
        ~question ~panel ~web_tools ?tool_trace:_ ?seat_route:_ () =
      record ~model:judge_model ~prompt:judge_system_prompt ~web_tools ~max_tokens ~timeout_s ~question ~panel ~priors:[]
    let run_meta ~base_dir:_ ~sw:_ ~net:_ ?max_tokens ?timeout_s ~judge_system_prompt ~judge_model
        ~question ~panel ~priors ~web_tools ?tool_trace:_ ?seat_route:_ () =
      record ~model:judge_model ~prompt:judge_system_prompt ~web_tools ~max_tokens ~timeout_s ~question ~panel ~priors
  end in
  let module Compute = O.For_testing.Make(Panel)(Judge) in
  Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
    let net = Eio.Stdenv.net env in
    let graph preset graph question =
      let plan = G.validate_preset preset graph |> graph_ok in
      Compute.compute_for_patch ~base_dir:"." ~sw ~net ~plan
        ~invocation:(invocation question) |> graph_ok in
    run ~graph ~calls))

let run_rewired () =
  let awaiting_left,release_left = Eio.Promise.create () in
  let awaiting_right,release_right = Eio.Promise.create () in
  let meet = function
    | "left" -> Eio.Promise.resolve release_left (); Eio.Promise.await awaiting_right
    | "right" -> Eio.Promise.resolve release_right (); Eio.Promise.await awaiting_left
    | _ -> () in
  with_provider ~meet (fun ~graph ~calls ->
    let preset = seat_profile () in
    let wiring = all_connected in
    let results = Eio.Fiber.List.map (fun (question,id) ->
        graph preset (only id wiring) question) ["left","A"; "right","B"] in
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

let distinct_judge_inputs () = with_provider (fun ~graph ~calls ->
  let preset = seat_profile ~min_answered:2 () in
  let wiring = [wire G.Input (panel "A"); wire G.Input (panel "B");
    wire (panel "A") (judge first); wire (panel "B") (judge T.Single);
    wire (judge first) (judge T.Single); wire (judge T.Single) G.Output] in
  let evidence = graph preset wiring "split" in
  check (list string) "both live panels ran" ["split/A";"split/B"] (List.map panel_text evidence.panel);
  let first_call = List.find (fun call -> call.route="A") !calls in
  let final_call = List.find (fun call -> call.route="final") !calls in
  check (list string) "first judge selected its wired panel" ["split/A"] first_call.panels;
  check (list string) "terminal selected its separate raw panel" ["split/B"] final_call.panels;
  check (list (pair string string)) "terminal also received the connected synthesis"
    ["A","split/A[split/A]"] final_call.priors;
  let too_few = graph preset (only "A" all_connected) "one" in
  check bool "removing the other active panel can break the preset's quorum" true
    (too_few.judge = Error (T.Panels_unavailable (T.Quorum_shortfall {answered=1;required=2})));
  check bool "no judge was allocated below quorum" false
    (List.exists (fun call -> call.question="one") !calls))

let panel_and_judge_failures () = with_provider (fun ~graph ~calls ->
  let preset = seat_profile () in
  let e = graph preset all_connected "partial" in
  check (list string) "typed panel failure and healthy input are both retained" ["failed:A";"partial/B"] (List.map panel_text e.panel);
  let failed = graph preset all_connected "judge-fails" in
  check bool "failed predecessor reaches terminal with its original reason" true (failed.judge=Error T.Timeout);
  check bool "failed judge's own usage is counted once" true (failed.judge_usage=usage);
  check bool "downstream model did not run on missing synthesis" false
    (List.exists (fun x -> x.question="judge-fails" && x.route="final") !calls);
  let mixed = [wire G.Input (panel "A"); wire G.Input (panel "B");
    wire (panel "B") (judge first); wire (panel "A") (judge T.Single);
    wire (judge first) (judge T.Single); wire (judge T.Single) G.Output] in
  let survived = graph preset mixed "partial" in
  check string "a healthy wired prior remains usable alongside a failed raw panel"
    "partial/final[failed:A,partial/A[partial/B]]" (Result.get_ok survived.judge).resolved_answer;
  let raw = graph preset mixed "judge-fails" in
  check string "a healthy wired raw panel remains usable after one judge fails"
    "judge-fails/final[judge-fails/A]" (Result.get_ok raw.judge).resolved_answer)

let attributed_sources_follow_the_wires () = with_provider (fun ~graph ~calls ->
  let preset = seat_profile () in
  let refused result = match result with
    | Error (T.Parse_error _) -> true
    | Error _ | Ok _ -> false in
  let absent = graph preset (only "A" all_connected) "unwired" in
  check bool "a disconnected answer cannot be credited" true (refused absent.judge);
  check bool "an unsupported synthesis never reaches the final judge" false
    (List.exists (fun call -> call.question="unwired" && call.route="final") !calls);
  let inherited = graph preset all_connected "inherited" in
  check bool "cited attribution reaches a judge without raw panels" true (Result.is_ok inherited.judge);
  let unused = graph preset all_connected "unmentioned" in
  check bool "an unseen and uncited original cannot be added downstream" true (refused unused.judge))

let () = run "Fusion seat graph" ["wiring", [
  test_case "only valid wiring can run" `Quick strict_graph;
  test_case "rewired panels and judge syntheses stay with concurrent inputs" `Quick run_rewired;
  test_case "two active judges receive their own raw and synthesized inputs" `Quick distinct_judge_inputs;
  test_case "only credited, connected sources reach the final judge" `Quick attributed_sources_follow_the_wires;
  test_case "panel and judge failures and usage" `Quick panel_and_judge_failures]]
