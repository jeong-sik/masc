(* What a person changes on the Models screen becomes the request that asks
   for exactly that, and nothing a step already said is lost on the way. *)

open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Wire_models_write
module Fixture = Tui_models_fixture

let changes =
  Alcotest.testable
    (fun ppf changes ->
      Yojson.Safe.pretty_print ppf (body ~expected_revision:"" (Edit changes)))
    ( = )

let made settings edit =
  match Models_edit.changes settings edit with
  | Ok made -> made
  | Error _ -> Alcotest.fail "the change cannot be made on these settings"

let order_named (settings : Wire_models.t) name =
  List.find (fun (o : order) -> String.equal o.name name) settings.orders

let specs settings name =
  List.map (fun (s : step) -> s.spec) (order_named settings name).steps

let at settings order step : Models_edit.at =
  { owner = In_order order; step; was = List.nth (specs settings order) step }

(* What is sent for a choice nothing more has to be said about. *)
let sent_for settings choice =
  match Models_decision.decide settings choice with
  | Save edit -> made settings edit
  | Ask_first _ | Same_as_now | Nothing_chosen | No_window | No_tools ->
      Alcotest.fail "the choice can be saved as it is"

let on_order (settings : Wire_models.t) name edit =
  let orders =
    List.map
      (fun (o : order) -> if String.equal o.name name then edit o else o)
      settings.orders
  in
  { settings with orders }

let test_a_moved_step_keeps_what_it_says () =
  let settings = Fixture.settings in
  let own = List.nth (specs settings "quick-answers") 0 in
  let next = List.nth (specs settings "quick-answers") 1 in
  Alcotest.(check bool) "the step names its account and sends a value" true
    (own.accounts <> None && own.request <> []);
  Alcotest.check changes "both steps and the window of the order go back whole"
    [
      Set_order
        { order = "quick-answers"; steps = [ next; own ]; max_context = Some 200_000 };
    ]
    (made settings (Move_step { at = at settings "quick-answers" 0; by = Later }))

let test_a_step_at_the_end_does_not_move () =
  let settings = Fixture.settings in
  Alcotest.check changes "the first step cannot be earlier" []
    (made settings (Move_step { at = at settings "main" 0; by = Earlier }));
  Alcotest.check changes "the last step cannot be later" []
    (made settings (Move_step { at = at settings "main" 2; by = Later }))

(* Through the picker, as a person does it. *)
let test_another_effort_keeps_the_rest () =
  let settings = Fixture.settings in
  let at = at settings "quick-answers" 0 in
  let choice = Models_choice.start settings (Change at) in
  let next = List.nth (specs settings "quick-answers") 1 in
  Alcotest.check changes "only the effort is another one"
    [
      Set_order
        {
          order = "quick-answers";
          steps = [ { at.was with effort = Some Effort_medium }; next ];
          max_context = Some 200_000;
        };
    ]
    (sent_for settings (Models_choice.turn_manner settings 1 choice))

let test_only_models_that_can_do_it_are_offered () =
  let settings = Fixture.settings in
  let is_offered model purpose =
    List.exists
      (fun (item : Models_items.item) ->
        match item with
        | Line (Offered { offer; _ }) -> String.equal offer.model model
        | Line (Listed _ | Written _) | More _ -> false)
      (Models_choice.items settings (Models_choice.start settings purpose))
  in
  let everywhere model = Models_choice.Everywhere { service = "claude-code"; model } in
  let draws = "x-ai/grok-image-2" and cannot_see = "glm-5.3" in
  Alcotest.(check bool) "an order needs tools" false
    (is_offered draws (Add (In_order "main")));
  Alcotest.(check bool) "and so does whatever takes the place of its model" false
    (is_offered draws (everywhere "claude-opus-5-6"));
  Alcotest.(check bool) "the seat that makes images does not" true
    (is_offered draws (Add (In_seat Makes_images)));
  Alcotest.(check bool) "a job takes any model" true
    (is_offered cannot_see (Add (In_job "librarian_exact")));
  Alcotest.(check bool) "but not in place of one that also reads images" false
    (is_offered cannot_see (everywhere "claude-haiku-5-5"))

(* A value a step sends along was written for its service. *)
let test_no_value_goes_to_another_service () =
  let settings = Fixture.settings in
  let at = at settings "quick-answers" 0 in
  let next = List.nth (specs settings "quick-answers") 1 in
  let sol : spec =
    {
      service = "codex"; model = "gpt-6.2-sol"; effort = Some Effort_low; thinking = None;
      accounts = None; request = [];
    }
  in
  let changed_to model =
    Models_choice.start settings (Change at) |> Models_choice.type_text model |> sent_for settings
  in
  let quick step =
    [
      Set_order
        { order = "quick-answers"; steps = [ step; next ]; max_context = Some 200_000 };
    ]
  in
  Alcotest.check changes "neither the value nor the account goes along" (quick sol)
    (changed_to sol.model);
  Alcotest.check changes "both stay with the service"
    (quick { at.was with model = "claude-haiku-5-5" })
    (changed_to "claude-haiku-5-5")

let test_a_model_replaced_everywhere_drops_values_when_asked () =
  let settings = Fixture.settings in
  let sonnet : Models_choice.purpose =
    Everywhere { service = "claude-code"; model = "claude-sonnet-5-6" }
  in
  let choice =
    Models_choice.start settings sonnet |> Models_choice.type_text "claude-haiku-5-5"
  in
  let replaced drops_request =
    [
      Replace_model
        {
          service = "claude-code";
          model = "claude-sonnet-5-6";
          with_ =
            {
              service = "claude-code"; model = "claude-haiku-5-5"; effort = Keep;
              thinking = Clear; drops_request;
            };
        };
    ]
  in
  Alcotest.check changes "each step keeps what it sends" (replaced false)
    (sent_for settings choice);
  Alcotest.check changes "until the person says otherwise" (replaced true)
    (sent_for settings (Models_choice.turn_values choice))

let test_a_step_is_found_where_it_went () =
  let before = Fixture.settings in
  let at = at before "main" 1 in
  let after =
    on_order before "main" (fun o -> { o with steps = List.rev o.steps @ [ List.hd o.steps ] })
  in
  let kept = List.filter (fun spec -> not (equal_spec spec at.was)) (specs after "main") in
  Alcotest.check changes "the same step is removed from its new place"
    [ Set_order { order = "main"; steps = kept; max_context = None } ]
    (made after (Remove_step at));
  let gone =
    on_order before "main" (fun o -> { o with steps = [ List.hd o.steps ] })
  in
  Alcotest.(check bool) "a step that is gone is not replaced by its neighbour" true
    (Models_edit.changes gone (Remove_step at) = Error (Step_missing at))

let test_keepers_on_the_default_follow_it () =
  let settings = Fixture.settings in
  Alcotest.check changes "another order is assigned by name"
    [ Assign { keepers = [ "planner" ]; order = Some "reviewers" } ]
    (made settings (Put_keepers { keepers = [ "planner" ]; order = "reviewers" }));
  Alcotest.check changes "the default is followed"
    [ Assign { keepers = [ "novelist" ]; order = None } ]
    (made settings (Put_keepers { keepers = [ "novelist" ]; order = "main" }))

let set_apart (settings : Wire_models.t) =
  List.filter_map
    (fun (k : keeper) -> if k.follows_default then None else Some k.name)
    settings.keepers

(* The default is not an order, and one Keeper was given something else too. *)
let on_no_order (settings : Wire_models.t) =
  let is_off (k : keeper) = k.follows_default || String.equal k.name "novelist" in
  let off (k : keeper) =
    if is_off k then { k with order = None; next = None; skipped = [] } else k
  in
  { settings with default_order = None; keepers = List.map off settings.keepers }

let test_keepers_on_no_order_take_the_default_along () =
  let settings = on_no_order Fixture.settings in
  let all = List.map (fun (k : keeper) -> k.name) (Models_rows.without_order settings) in
  Alcotest.check changes "one of them is assigned by name"
    [ Assign { keepers = [ "planner" ]; order = Some "main" } ]
    (made settings (Put_keepers { keepers = [ "planner" ]; order = "main" }));
  Alcotest.check changes "all of them go on following the default"
    [
      Setting (Set_default { order = "main" });
      Assign { keepers = [ "novelist" ]; order = None };
    ]
    (made settings (Put_keepers { keepers = all; order = "main" }))

let test_the_first_order_answers_everybody () =
  let spec = List.hd (specs Fixture.settings "reviewers") in
  let settings = { (on_no_order Fixture.settings) with orders = [] } in
  Alcotest.check changes "it is the default, and nobody keeps something else"
    [
      Set_order { order = "main"; steps = [ spec ]; max_context = None };
      Setting (Set_default { order = "main" });
      Assign { keepers = set_apart settings; order = None };
    ]
    (made settings (New_order { name = "main"; call = { spec; describe = None } }))

let test_an_order_everybody_uses () =
  let settings = Fixture.settings in
  Alcotest.check changes "it becomes the default and nobody keeps another"
    [
      Setting (Set_default { order = "reviewers" });
      Assign { keepers = set_apart settings; order = None };
    ]
    (made settings (For_everybody "reviewers"))

let test_the_users_of_a_removed_order_move_first () =
  let settings = Fixture.settings in
  Alcotest.check changes "the default moves on with those who follow it"
    [ Setting (Set_default { order = "reviewers" }); Remove_order { order = "main" } ]
    (made settings (Remove_order { order = "main"; keepers_to = Some "reviewers" }));
  Alcotest.check changes "assigned Keepers are named"
    [
      Assign { keepers = [ "novelist" ]; order = None }; Remove_order { order = "긴 글" };
    ]
    (made settings (Remove_order { order = "긴 글"; keepers_to = Some "main" }))

let test_a_service_without_an_order_gets_one () =
  let settings = Fixture.undecided in
  let spec =
    {
      service = "kimi_code"; model = "kimi-for-coding"; effort = None; thinking = None;
      accounts = None; request = [];
    }
  in
  Alcotest.check changes "the accounts are put in order in the same request"
    [
      Set_service
        { service = "kimi_code"; accounts = [ "kimi-home"; "kimi-team-a" ]; start = First };
      Set_order
        { order = "main"; steps = specs settings "main" @ [ spec ]; max_context = None };
    ]
    (made settings
       (Add_step { owner = In_order "main"; call = { spec; describe = None } }))

(* A model the catalog does not know, through a service with a key, and its
   context. *)
let unknown settings purpose =
  let typed = Models_choice.start settings purpose |> Models_choice.type_text "glm-6" in
  let is_glm : Models_items.item -> bool = function
    | Line (Written { service; _ }) -> String.equal service.name "glm-coding"
    | Line (Offered _ | Listed _) | More _ -> false
  in
  let index = List.find_index is_glm (Models_choice.items settings typed) in
  match
    Models_decision.decide settings (Models_choice.move settings (Option.get index) typed)
  with
  | Ask_first asked -> Models_choice.type_text "262k" asked
  | Save _ | Same_as_now | Nothing_chosen | No_window | No_tools ->
      Alcotest.fail "a model nobody knows asks for its window first"

let described ?efforts ~tools () =
  Setting
    (Describe_model
       {
         service = "glm-coding"; model = "glm-6"; max_context = 262_000;
         tools_support = Some tools; efforts;
       })

let glm_6 : spec =
  {
    service = "glm-coding"; model = "glm-6"; effort = None; thinking = None; accounts = None;
    request = [];
  }

let test_a_model_nobody_knows_is_described_with_the_step () =
  let settings = Fixture.settings in
  Alcotest.check changes "its window goes along, and tools are not a question for an order"
    [
      described ~tools:true ();
      Set_order
        { order = "main"; steps = specs settings "main" @ [ glm_6 ]; max_context = None };
    ]
    (sent_for settings (unknown settings (Add (In_order "main"))))

let test_a_job_asks_whether_the_model_takes_tools () =
  let settings = Fixture.settings in
  let name = "board_attention_exact" in
  let own =
    List.map
      (fun (s : step) -> s.spec)
      (Models_edit.own_steps
         (List.find (fun (j : job) -> String.equal j.name name) settings.jobs))
  in
  let choice = unknown settings (Add (In_job name)) in
  Alcotest.(check bool) "nobody said it yet" true
    (Models_decision.decide settings choice = No_tools);
  let without = choice |> Models_choice.turn_tools |> Models_choice.turn_tools in
  Alcotest.check changes "a job can do without them"
    [
      described ~tools:false ();
      Set_job_steps { job = name; steps = Some (own @ [ glm_6 ]) };
    ]
    (sent_for settings without)

(* Its server takes only what somebody said that the model takes. *)
let test_an_effort_nobody_knows_of_is_written_down () =
  let settings = Fixture.settings in
  let main last =
    Set_order
      { order = "main"; steps = specs settings "main" @ [ last ]; max_context = None }
  in
  let to_high = Models_choice.turn_manner settings 5 in
  Alcotest.check changes "with a model nobody knows"
    [
      described ~tools:true ~efforts:[ Effort_high ] ();
      main { glm_6 with effort = Some Effort_high };
    ]
    (sent_for settings (to_high (unknown settings (Add (In_order "main")))));
  let mini = { glm_6 with service = "workshop"; model = "inkling-2-mini" } in
  let takes effort =
    Setting
      (Describe_model
         {
           service = mini.service; model = mini.model; max_context = 262_144;
           tools_support = Some true; efforts = Some [ effort ];
         })
  in
  let chosen purpose =
    Models_choice.start settings purpose |> Models_choice.type_text mini.model
  in
  let added = chosen (Add (In_order "main")) in
  Alcotest.check changes "with one whose window is known"
    [ takes Effort_high; main { mini with effort = Some Effort_high } ]
    (sent_for settings (to_high added));
  Alcotest.check changes "not when the service decides" [ main mini ] (sent_for settings added);
  let service = "claude-code" and model = "claude-opus-5-5" in
  Alcotest.check changes "and what the steps say goes along to the model that takes over"
    [
      takes Effort_max;
      Replace_model
        {
          service; model;
          with_ =
            {
              service = mini.service; model = mini.model; effort = Keep; thinking = Keep;
              drops_request = false;
            };
        };
    ]
    (sent_for settings (chosen (Everywhere { service; model })))

(* A file can say so of a model that has no efforts, only the switch. *)
let test_an_effort_of_none_turns_thinking_off () =
  let off (s : step) =
    if String.equal s.spec.model "glm-5.4" then
      { s with spec = { s.spec with effort = Some Effort_none; thinking = None } }
    else s
  in
  let settings =
    on_order Fixture.settings "main" (fun o -> { o with steps = List.map off o.steps })
  in
  let at = at settings "main" 2 in
  let choice = Models_choice.start settings (Change at) in
  Alcotest.(check bool) "the switch is off" true
    (Option.bind (Models_choice.current settings choice) (Models_choice.manner choice)
     = Some (Thinks false));
  Alcotest.(check bool) "and the step stays as it is" true
    (Models_decision.decide settings choice = Same_as_now);
  let on = { at.was with effort = None; thinking = Some true } in
  let before = [ List.nth (specs settings "main") 0; List.nth (specs settings "main") 1 ] in
  Alcotest.check changes "until it is turned on"
    [ Set_order { order = "main"; steps = before @ [ on ]; max_context = None } ]
    (sent_for settings (Models_choice.turn_manner settings (-1) choice))

let test_a_job_leaves_the_default_order_with_its_steps () =
  let settings = Fixture.settings in
  let follows = "workspace_memory_curator" and has_its_own = "board_attention_exact" in
  Alcotest.check changes "the steps of the order become its own"
    [ Set_job_steps { job = follows; steps = Some (specs settings "main") } ]
    (made settings (Leave_default { job = follows; without = [] }));
  Alcotest.check changes "one with its own has nothing to leave" []
    (made settings (Leave_default { job = has_its_own; without = [] }));
  Alcotest.check changes "without any it follows the order again"
    [ Set_job_steps { job = has_its_own; steps = None } ]
    (made settings (Follow_default has_its_own));
  Alcotest.check changes "one that follows it has none to give up" []
    (made settings (Follow_default follows));
  Alcotest.(check bool) "and the steps it goes by are the order's alone" true
    (Models_edit.steps_calling settings ~service:"codex" ~model:"gpt-6.2-sol"
     = [ at settings "main" 0 ])

let test_a_job_takes_over_only_what_it_can_send () =
  let job = "workspace_memory_curator" in
  let routes = ("provider-only", `List [ `String "z-ai" ]) in
  let send request (s : step) = { s with spec = { s.spec with request } } in
  let main (o : order) = String.equal o.name "main" in
  let steps = (List.find main Fixture.settings.orders).steps in
  let follows (j : job) =
    if String.equal j.name job then
      { j with steps = Followed (List.map (send [ ("temperature", `Float 0.2); routes ]) steps) }
    else j
  in
  let settings = { Fixture.settings with jobs = List.map follows Fixture.settings.jobs } in
  let of_service (s : step) =
    (send (if String.equal s.spec.service "glm-coding" then [ routes ] else []) s).spec
  in
  Alcotest.check changes "which providers a router may go to, and nothing of a client's"
    [ Set_job_steps { job; steps = Some (List.map of_service steps) } ]
    (made settings (Leave_default { job; without = [] }))

let () =
  Alcotest.run "models edit"
    [
      ( "a step",
        [
          Alcotest.test_case "moved" `Quick test_a_moved_step_keeps_what_it_says;
          Alcotest.test_case "at the end" `Quick test_a_step_at_the_end_does_not_move;
          Alcotest.test_case "another effort" `Quick test_another_effort_keeps_the_rest;
          Alcotest.test_case "thinking turned off" `Quick
            test_an_effort_of_none_turns_thinking_off;
          Alcotest.test_case "models that cannot do it" `Quick
            test_only_models_that_can_do_it_are_offered;
          Alcotest.test_case "to another service" `Quick
            test_no_value_goes_to_another_service;
          Alcotest.test_case "values sent along" `Quick
            test_a_model_replaced_everywhere_drops_values_when_asked;
          Alcotest.test_case "moved by somebody else" `Quick
            test_a_step_is_found_where_it_went;
        ] );
      ( "Keepers",
        [
          Alcotest.test_case "moved" `Quick test_keepers_on_the_default_follow_it;
          Alcotest.test_case "on no order" `Quick
            test_keepers_on_no_order_take_the_default_along;
          Alcotest.test_case "the first order" `Quick
            test_the_first_order_answers_everybody;
          Alcotest.test_case "all of them" `Quick test_an_order_everybody_uses;
          Alcotest.test_case "of a removed order" `Quick
            test_the_users_of_a_removed_order_move_first;
        ] );
      ( "in one request",
        [
          Alcotest.test_case "the order of a service" `Quick
            test_a_service_without_an_order_gets_one;
          Alcotest.test_case "a model nobody knows" `Quick
            test_a_model_nobody_knows_is_described_with_the_step;
          Alcotest.test_case "the tools of one for a job" `Quick
            test_a_job_asks_whether_the_model_takes_tools;
          Alcotest.test_case "an effort nobody knows of" `Quick
            test_an_effort_nobody_knows_of_is_written_down;
        ] );
      ( "an internal job",
        [
          Alcotest.test_case "of its own and back" `Quick
            test_a_job_leaves_the_default_order_with_its_steps;
          Alcotest.test_case "of what is sent along" `Quick
            test_a_job_takes_over_only_what_it_can_send;
        ] );
    ]
