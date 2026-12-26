(* What the Models screen tells of beside a choice is worked out from the settings
   before it is put in words. *)

open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Wire_models_write
module Fixture = Tui_models_fixture

let grok = "x-ai/grok-9"
let home = "openrouter-home"
let team = "openrouter-team"

(* The service has a second account, and one step calls only that. *)
let settings =
  let with_the_team (service : service) =
    match service.accounts with
    | first :: _ when String.equal service.name "openrouter" ->
        { service with accounts = service.accounts @ [ { first with name = team } ] }
    | _ :: _ | [] -> service
  in
  let only_the_team (step : step) =
    if String.equal step.spec.service "openrouter" then
      { step with spec = { step.spec with accounts = Some [ team ] } }
    else step
  in
  let settings = Fixture.settings in
  {
    settings with
    services = List.map with_the_team settings.services;
    orders =
      List.map
        (fun (o : order) -> { o with steps = List.map only_the_team o.steps })
        settings.orders;
  }

let listed ?efforts ?(thinking_switch = false) () : Wire_model_listing.model =
  {
    model = grok;
    window = Some 256_000;
    takes_tools = Some true;
    takes_images = None;
    efforts;
    thinking_switch;
  }

(* The list of models, once these accounts said what they know of it. *)
let heard purpose said =
  List.fold_left
    (fun choice (account, model) ->
      Models_choice.ask_account settings ~account choice
      |> Models_choice.heard settings ~account (Ok [ model ]))
    (Models_choice.start settings purpose)
    said
  |> Models_choice.type_text grok

let line ?(settings = settings) choice =
  match Models_choice.current settings choice with
  | Some line -> line
  | None -> Alcotest.fail "a model is chosen"

let add = Models_choice.Add (In_order "main")

(* {1 Where a model was found} *)

let missed ?(settings = settings) choice =
  match Models_found.missed settings choice (line ~settings choice) with
  | None -> "nothing"
  | Some (Not_called { found; can_choose }) ->
      Printf.sprintf "not called: %s, %b" (String.concat " " found) can_choose
  | Some (Turned_off accounts) -> "off: " ^ String.concat " " accounts
  | Some (Not_called_by { found; steps }) ->
      let place ({ owner; step; _ } : Models_edit.at) =
        match owner with
        | In_order name -> Printf.sprintf "%s %d" name step
        | In_job _ | In_seat _ -> "elsewhere"
      in
      Printf.sprintf "%s not called by: %s" (String.concat " " found)
        (String.concat " " (List.map place steps))

let test_where_a_model_was_found () =
  let choice = heard add [ (home, listed ()) ] in
  let tells says expected told = Alcotest.(check string) says expected told in
  tells "a step for every account calls the one that has it" "nothing" (missed choice);
  let others choice = Models_found.beside_others settings choice (line choice) in
  Alcotest.(check (list string)) "and one that may not have it" [ home ] (others choice);
  (* After every account, and after the first one. *)
  let for_the_team = Models_choice.turn_accounts settings 2 choice in
  tells "a step for another account does not" ("not called: " ^ home ^ ", true")
    (missed for_the_team);
  Alcotest.(check (list string)) "and then no other is gone past" [] (others for_the_team);
  let off =
    let turned_off (account : account) =
      if String.equal account.name home then { account with enabled = false } else account
    in
    {
      settings with
      services =
        List.map
          (fun (s : service) -> { s with accounts = List.map turned_off s.accounts })
          settings.services;
    }
  in
  tells "an account that is off is told of as that" ("off: " ^ home)
    (missed ~settings:off choice);
  let everywhere =
    Models_choice.Everywhere
      { service = "openrouter"; model = "deepseek/deepseek-v4.1-flash" }
  in
  tells "the steps that call others are named"
    (home ^ " not called by: quick-answers 1")
    (missed (heard everywhere [ (home, listed ()) ]))

(* {1 How hard a model reasons} *)

(* The server goes by the same rule. *)
let test_what_two_accounts_say_of_efforts () =
  let both says one other expected is_open =
    let holds what said =
      let choice = heard add said in
      let line = line choice in
      (match line with
      | Listed { model = { efforts; thinking_switch; _ }; _ } ->
          Alcotest.(check bool) (says ^ what) true ((efforts, thinking_switch) = expected)
      | Offered _ | Written _ -> Alcotest.fail "nobody but the accounts knows it");
      Alcotest.(check bool) (says ^ what ^ ", for a reason") true
        (Models_choice.leaves_efforts_open line = is_open)
    in
    holds "" [ (home, one); (team, other) ];
    holds ", in any order" [ (home, other); (team, one) ]
  in
  let nothing = listed () in
  let open_ = (None, false) in
  both "efforts only one of them says are open"
    (listed ~efforts:[ Effort_low; Effort_high ] ())
    nothing open_ true;
  let takes_none = (Some [], false) in
  both "one that takes none leaves none to ask for" (listed ~efforts:[] ()) nothing
    takes_none false;
  both "so does one that is only turned on and off"
    (listed ~efforts:[] ~thinking_switch:true ())
    nothing takes_none false;
  both "and what neither says" nothing nothing open_ true;
  both "what both say is what a step can ask for"
    (listed ~efforts:[ Effort_low ] ~thinking_switch:true ())
    (listed ~efforts:[ Effort_low; Effort_high ] ())
    (Some [ Effort_low ], false)
    false

(* {1 When every step of an order fails} *)

let test_where_a_turn_goes_last () =
  let settings = Fixture.settings in
  let planner =
    List.find (fun (k : keeper) -> String.equal k.name "planner") settings.keepers
  in
  let resort says expected ?next (keeper : keeper) =
    match Option.fold ~none:keeper.next ~some:Option.some next with
    | None -> Alcotest.fail "the Keeper is answered"
    | Some next ->
        Alcotest.(check (option (pair string bool))) says expected
          (Models_walk.last_resort settings ~own:"main" keeper next
          |> Option.map (fun ({ spare; answers } : Models_walk.last_resort) ->
                 (spare, answers)))
  in
  let is_spare ({ order; _ } : keeper_position) = String.equal order "spare" in
  let in_the_spare, before = List.partition is_spare planner.next_after in
  resort "it goes on to the spare order" (Some ("spare", true)) planner;
  resort "where nobody can be called" (Some ("spare", false))
    { planner with next_after = before };
  resort "the next step is told of as that" None
    { planner with next_after = in_the_spare };
  resort "nor when it is there already" None ~next:(List.hd in_the_spare) planner

let test_a_replacement_that_clears_thinking () =
  let service = "glm-coding" and model = "glm-5.4" in
  let purpose = Models_choice.Everywhere { service; model } in
  let check thinking target change expected =
    let set_switch (step : step) =
      if String.equal step.spec.service service && String.equal step.spec.model model then
        { step with spec = { step.spec with thinking } }
      else step
    in
    let orders =
      List.map (fun (o : order) -> { o with steps = List.map set_switch o.steps }) settings.orders
    in
    let settings = { settings with orders; jobs = []; media = [] } in
    let choice = Models_choice.start settings purpose |> Models_choice.type_text target in
    let chosen = line ~settings choice in
    let replacement = Models_decision.replacement_of settings choice chosen in
    Alcotest.(check bool) "the selected model keeps effort" true
      (replacement.effort = Keep && String.equal replacement.model target);
    Alcotest.(check bool) "the request handles the switch independently" true
      (replacement.thinking = change);
    Alcotest.(check bool) "warn only when a configured switch goes away" expected
      (Models_reach.loses settings choice chosen <> [])
  in
  let client = "gpt-6.2-sol" in
  check (Some false) client Clear true;
  check (Some true) client Clear true;
  check None client Clear false;
  check (Some false) "glm-5.3" Keep false

let test_an_account_warning_stays_in_the_decision () =
  let purpose = Models_choice.Everywhere { service = "claude-code"; model = "claude-sonnet-5-6" } in
  let smaller = { (listed ~efforts:[] ()) with window = Some 16_000 } in
  let choice = heard purpose [ home, smaller ] in
  (* Only the disabled account reported the model. The other account still
     takes calls, and the previous service's options and account are lost. *)
  let chosen =
    match line choice with
    | Listed { service; model } ->
        let off (a : account) = if String.equal a.name home then { a with enabled = false } else a in
        let service = { service with accounts = List.map off service.accounts } in
        Models_items.Listed { service; model }
    | Offered _ | Written _ -> Alcotest.fail "expected an account listing"
  in
  Alcotest.(check bool) "the order shrinks" true
    (Models_beyond.narrowed settings choice chosen <> []);
  Alcotest.(check bool) "the step loses settings" true (Models_reach.loses settings choice chosen <> []);
  let missed = Models_found.not_called settings choice chosen in
  Alcotest.(check bool) "the only account with this model is not called" true (missed <> []);
  let split room = Models_reach.warnings settings choice chosen ~room ~height:(fun _ -> 2) in
  let all, rest = split max_int in
  Alcotest.(check bool) "the full decision includes the account warning" true
    (rest = [] && List.for_all (fun warning -> List.mem warning all) missed);
  List.iter
    (fun room ->
      let visible, hidden = split room in
      Alcotest.(check bool) "every warning is shown or reported as pending" true
        (visible @ hidden = all && List.for_all (fun warning -> List.mem warning hidden) missed))
    [ 0; 1; 4 ]

(* {1 What goes with an account} *)

let test_what_goes_with_an_account () =
  let gone steps =
    Models_disconnected.by_list Fixture.settings steps
    |> List.map (fun (owner, specs) ->
           (owner, List.map (fun (spec : spec) -> spec.model) specs))
  in
  let at order step = In_an_order { order; step } in
  Alcotest.(check bool) "each step is told of with its own model and list" true
    (gone [ at "main" 2; at "긴 글" 0; at "긴 글" 1 ]
    = [
        (In_order "main", [ "glm-5.4" ]);
        (In_order "긴 글", [ "muse-ember-1.1"; "claude-opus-5-5" ]);
      ]);
  let goes_with account =
    let steps = Models_disconnected.only_of Fixture.settings account in
    (steps, Models_disconnected.emptied Fixture.settings steps)
  in
  Alcotest.(check bool) "a step that names one account goes with it" true
    (goes_with "claude-talk" = ([ at "quick-answers" 0 ], []));
  Alcotest.(check bool) "none goes while another account can be called" true
    (goes_with "claude-home" = ([], []));
  Alcotest.(check (list string)) "an order whose only step goes is named" [ "spare" ]
    (snd (goes_with "workshop"));
  let without_a_name =
    let nobody_known (account : account) = { account with login = None } in
    {
      Fixture.settings with
      services =
        List.map
          (fun (s : service) -> { s with accounts = List.map nobody_known s.accounts })
          Fixture.settings.services;
    }
  in
  let stays = Models_disconnected.leaves_login without_a_name in
  Alcotest.(check (pair bool bool)) "a login stays though nobody knows whose, and a key is none"
    (true, false)
    (stays "claude-home", stays "glm-home")

let test_what_masc_finds_for_images () =
  let said ?(file = Running) (media : media) =
    Models_about.picked { settings with file } media
    |> Option.map (Masc_tui_core.Say.resolve Masc_tui_core.Say.Lang_en)
  in
  let reads = { seat = Reads_images; step = None; answers_now = None; picked = None } in
  let pick = { model = grok; effort = Some Effort_high; account = home } in
  let is_named what now media =
    Alcotest.(check bool) what now
      (Option.fold ~none:false
         ~some:(Astring.String.is_infix ~affix:(grok ^ " high"))
         (said media))
  in
  is_named "the model MASC picked" true { reads with picked = Some pick };
  let chosen = List.hd (List.hd settings.orders).steps in
  is_named "not of a seat that has its own" false
    { reads with step = Some chosen; picked = Some pick };
  let makes = { reads with seat = Makes_images; step = Some chosen } in
  let answered : position option = Some { step = 0; account = home; runtime_id = "r" } in
  is_named "what makes them while the chosen one is away" true { makes with picked = Some pick };
  Alcotest.(check (pair bool bool)) "or that nobody does, and nothing while that one answers"
    (true, false)
    (Option.is_some (said makes), Option.is_some (said { makes with answers_now = answered }));
  Alcotest.(check bool) "that nobody can" true (Option.is_some (said reads));
  Alcotest.(check bool) "which nobody knows while no settings run" true
    (Option.is_none (said ~file:(Rejected "no such effort") reads))

let () =
  let case name test = Alcotest.test_case name `Quick test in
  Alcotest.run "models_told"
    [
      ( "beside a choice",
        [
          case "where a model was found" test_where_a_model_was_found;
          case "how hard it reasons" test_what_two_accounts_say_of_efforts;
          case "when thinking will be cleared" test_a_replacement_that_clears_thinking;
          case "account warnings survive a short window" test_an_account_warning_stays_in_the_decision;
        ] );
      ("of a turn", [ case "where it goes last" test_where_a_turn_goes_last ]);
      ("of an account", [ case "what goes with it" test_what_goes_with_an_account ]);
      ("of a seat for images", [ case "what fills it unasked" test_what_masc_finds_for_images ]);
    ]
