(* What a person presses on the Models screen becomes the request that asks for
   it, and a key that is not the screen's stays the app's. *)

open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Wire_models_write
module Fixture = Tui_models_fixture

let read settings store =
  let observed_at = Masc_tui_core.Clock.Mono.of_ns 1_000_000_000L in
  fst (Models_store.arrived ~now:Fixture.now ~observed_at settings store)

let opened settings = read settings Models_store.empty

let plain key : Keymap.Input.key_event =
  { key; mods = { ctrl = false; alt = false; shift = false } }

let letters text =
  List.init (String.length text) (fun i ->
      plain (Keymap.Input.Char (String.make 1 text.[i])))

let press keys store =
  List.fold_left
    (fun (store, sent) key ->
      match Models_keys.press ~page:10 key store with
      | Some (store, requests) -> (store, sent @ requests)
      | None -> Alcotest.fail "the screen has a use for each of these keys")
    (store, []) keys

let enter = plain Enter
let tab = plain Tab
let down = plain Down
let up = plain Up
let on spot settings = Models_store.stand_on spot (opened settings)
let on_order name = on (Line (Order name))
let on_step order step = on (Number { owner = In_order order; step })

let open_now (store : Models_store.t) =
  match store.panel with
  | Some panel -> panel
  | None -> Alcotest.fail "something is open over the screen"

let sent =
  Alcotest.list
    (Alcotest.testable
       (fun ppf (request : Models_request.t) ->
         match request with
         | Settings Read -> Format.pp_print_string ppf "read the settings"
         | Settings (Write { expected_revision; changes }) ->
             Yojson.Safe.pretty_print ppf (body (prepare ~expected_revision changes))
         | _ -> Format.pp_print_string ppf "something that is not about the settings")
       ( = ))

let writes changes : Models_request.t list =
  [ Settings (Write { expected_revision = "r1"; changes = Edit changes }) ]

let specs (settings : Wire_models.t) name =
  let order = List.find (fun (o : order) -> String.equal o.name name) settings.orders in
  List.map (fun (s : step) -> s.spec) order.steps

let plain_spec ?effort service model : spec =
  { service; model; effort; thinking = None; accounts = None; request = [] }

let test_a_new_order_takes_the_name_of_its_model () =
  let keys = letters "nx-ai/grok-4.7" @ [ enter ] in
  let _, requests = press keys (opened Fixture.settings) in
  Alcotest.check sent "nobody typed a name"
    (writes
       [
         Set_order
           {
             order = "grok-4.7";
             steps = [ plain_spec "openrouter" "x-ai/grok-4.7" ];
             max_context = None;
           };
       ])
    requests

let test_one_model_after_another () =
  let settings = Fixture.settings in
  let keys = letters "+" @ letters "x-ai/grok-4.7" @ letters "+" in
  let store, requests = press keys (on_order "main" settings) in
  let steps = specs settings "main" @ [ plain_spec "openrouter" "x-ai/grok-4.7" ] in
  Alcotest.check sent "the first one is saved at once"
    (writes [ Set_order { order = "main"; steps; max_context = None } ])
    requests;
  Alcotest.(check bool) "and the list is open for the next one" true
    (open_now store = Model (Models_choice.start settings (Add (In_order "main"))))

let test_a_new_order_is_saved_whole () =
  let settings = Fixture.settings in
  let sol = plain_spec ~effort:Effort_high "codex" "gpt-6.2-sol" in
  let grok = plain_spec "openrouter" "x-ai/grok-4.7" in
  let order steps =
    Set_order { order = "gpt-6.2-sol"; steps; max_context = Some 180_000 }
  in
  let models = letters "gpt-6.2-sol high 180k+x-ai/grok-4.7+" in
  let _, requests = press (letters "n" @ models) (opened settings) in
  Alcotest.check sent "no model is saved before the order is" [] requests;
  let made ?(key = "n") keys = snd (press (letters key @ models @ keys) (opened settings)) in
  Alcotest.check sent "Enter makes it of those that were chosen, and of no other"
    (writes [ order [ sol; grok ] ])
    (made [ enter ]);
  Alcotest.check sent "opened with another key, it is made for everybody"
    (writes
       [
         order [ sol; grok ];
         Setting (Set_default { order = "gpt-6.2-sol" });
         Assign { keepers = Models_edit.set_apart settings; order = None };
       ])
    (made ~key:"*" [ enter ]);
  let back = plain Backspace in
  Alcotest.check sent "the last one can be taken out again"
    (writes [ order [ sol ] ])
    (made [ back; enter ]);
  Alcotest.check sent "with the context that was typed after it"
    (writes
       [
         Set_order { order = "grok-4.7"; steps = [ grok ]; max_context = None };
       ])
    (made (back :: back :: letters "x-ai/grok-4.7" @ [ enter ]))

let test_the_context_of_every_order_is_one_key_away () =
  let settings = Fixture.settings in
  let opened_by keys store = open_now (fst (press keys store)) in
  Alcotest.(check bool) "it opens what the line on top opens" true
    (opened_by (letters "c") (on_order "reviewers" settings)
     = opened_by [ enter ] (on (Line Context_cap) settings))

let test_a_model_is_replaced_from_wherever_a_person_is () =
  let settings = Fixture.settings in
  let ({ service; model; _ } : spec) = List.hd (specs settings "main") in
  let new_model = letters "x-ai/grok-4.7" @ [ enter ] in
  let _, at_the_step = press (letters "e" @ new_model) (on_step "main" 0 settings) in
  Alcotest.(check bool) "it is saved" true (at_the_step <> []);
  let store, _ = press (letters ("e" ^ model)) (on_order "reviewers" settings) in
  Alcotest.(check bool) "a model is found once, however many steps call it" true
    (match open_now store with
     | Find finder ->
         List.length
           (List.filter
              (fun (line : Models_find.line) -> line.leads = Replaces { service; model })
              (Models_find.lines settings finder))
         = 1
     | _ -> false);
  Alcotest.check sent "and becomes the other one everywhere, as from one of its steps"
    at_the_step
    (snd (press (enter :: new_model) store))

(* The screen reads the name of a model, how hard it reasons and its context from one
   line. *)
let test_a_model_with_its_effort_and_context () =
  let settings = Fixture.settings in
  let new_order text = snd (press (letters ("n" ^ text) @ [ enter ]) (opened settings)) in
  let order name spec max_context = writes [ Set_order { order = name; steps = [ spec ]; max_context } ] in
  let sol = plain_spec ~effort:Effort_xhigh "codex" "gpt-6.2-sol" in
  Alcotest.check sent "both are saved with the model"
    (order "gpt-6.2-sol" sol (Some 180_000))
    (new_order "gpt-6.2-sol xhigh 180k");
  Alcotest.check sent "in either order" (new_order "gpt-6.2-sol xhigh 180k") (new_order "gpt-6.2-sol 180K XHIGH");
  Alcotest.check sent "an arrow chooses another effort"
    (order "gpt-6.2-sol" { sol with effort = Some Effort_max } (Some 180_000))
    (snd
       (press
          (letters "ngpt-6.2-sol xhigh 180k" @ [ plain Right; enter ])
          (opened settings)));
  let added = letters "+x-ai/grok-4.7 high" @ [ enter ] in
  let steps =
    specs settings "main" @ [ plain_spec ~effort:Effort_high "openrouter" "x-ai/grok-4.7" ]
  in
  Alcotest.check sent "an order that stands keeps its limit"
    (writes [ Set_order { order = "main"; steps; max_context = None } ])
    (snd (press added (on_order "main" settings)))

let test_a_model_nobody_lists_and_its_service () =
  let settings = Fixture.settings in
  let model = "gpt-nova-7" in
  let steps = specs settings "main" @ [ plain_spec ~effort:Effort_high "codex" model ] in
  let put_in text =
    let _, requests = press (letters ("+" ^ text) @ [ enter ]) (on_order "main" settings) in
    Alcotest.check sent "it is described and put in at once"
      (writes
         [
           Setting
             (Describe_model
                {
                  service = "codex"; model; max_context = 300_000; tools_support = None;
                  efforts = None; images_support = None;
                });
           Set_order { order = "main"; steps; max_context = None };
         ])
      requests
  in
  put_in "codex gpt-nova-7 high 300k"

let test_an_unlisted_model_waits_for_its_service () =
  let settings = Fixture.settings in
  let opened = on_order "main" settings in
  let choose text = fst (press (letters ("+" ^ text)) opened) in
  let unchosen store =
    Alcotest.check sent "neither a write nor a guess at an account" [] (snd (press [ enter ] store))
  in
  List.iter
    (fun text ->
       let typed = choose text in
       unchosen typed;
       unchosen (read settings typed))
    [ "gpt-nova-7 high 300k"; "claude-opus-6 300k"; "nova-7 300k"; "claude claude-opus-6 300k" ];
  unchosen (choose "");
  unchosen (fst (press (letters "n") opened));
  unchosen (choose "sol high 180k");
  unchosen (choose "gpt-6.2");
  let selected = fst (press [ down ] (choose "claude-opus-6 300k")) in
  let changed = read { settings with revision = "r2" } selected in
  unchosen changed;
  unchosen (read settings changed);
  let model = "claude-opus-6" in
  let steps = specs settings "main" @ [ plain_spec "codex" model ] in
  Alcotest.check sent "a person can name a service other than the one with similar models"
    (writes
       [ Setting
           (Describe_model
              { service = "codex"; model; max_context = 300_000; tools_support = None;
                efforts = None; images_support = None });
         Set_order { order = "main"; steps; max_context = None } ])
    (snd (press [ enter ] selected));
  unchosen (fst (press ([ plain Backspace ] @ letters "k") selected));
  let through = snd (press [ enter ] (choose "claude-code claude-opus-6 300k")) in
  Alcotest.(check bool) "an exact service id can be entered on the same line" true
    (match through with
     | [ Settings (Write { changes = Edit (Setting (Describe_model { service = "claude-code"; _ }) :: _); _ }) ] ->
         true
     | _ -> false)

let test_a_search_hit_is_not_the_name () =
  let settings = Fixture.settings in
  let add (service : service) =
    match service.offers with
    | first :: _ when List.mem service.name [ "codex"; "claude-code" ] ->
        { service with offers = { first with model = "nova" } :: service.offers }
    | _ :: _ | [] -> service
  in
  let both = { settings with revision = "r2"; services = List.map add settings.services } in
  let one =
    { settings with revision = "r3";
      services = List.map (fun (s : service) -> if s.name = "codex" then add s else s) settings.services }
  in
  let named settings = fst (press (letters "+nova") (on_order "main" settings)) in
  let unchosen label store = Alcotest.check sent label [] (snd (press [ enter ] store)) in
  unchosen "a refresh does not choose for an ambiguous name" (read one (named both));
  unchosen "another offer now matches the full name" (read both (named one));
  unchosen "a lost choice stays lost when the file returns" (read one (read both (named one)));
  let settings = { both with revision = settings.revision } in
  let choose name = press (letters ("+" ^ name) @ [ enter ]) (on_order "main" settings) in
  List.iter
    (fun name -> Alcotest.check sent "an incomplete or shared name needs a choice" [] (snd (choose name)))
    [ "nov"; "nova" ];
  let steps = specs settings "main" @ [ plain_spec "codex" "nova" ] in
  Alcotest.check sent "the service and name identify one offer"
    (writes [ Set_order { order = "main"; steps; max_context = None } ])
    (snd (choose "codex nova"))

let test_a_new_order_does_not_guess_the_service () =
  let keys = letters "ngpt-nova-7 high 300k" @ [ enter ] in
  let _, requests = press keys (opened Fixture.settings) in
  let is_write : Models_request.t -> bool = function
    | Settings (Write _) -> true
    | _ -> false
  in
  Alcotest.(check bool) "nothing is saved" false (List.exists is_write requests)

let test_a_name_can_end_like_an_effort () =
  let max : offer =
    match Fixture.settings.services with
    | { offers = opus :: _; _ } :: _ -> { opus with model = "claude-max" }
    | _ -> Alcotest.fail "the fixture's first service has models"
  in
  let with_max (s : service) =
    if String.equal s.name "claude-code" then { s with offers = s.offers @ [ max ] } else s
  in
  let settings =
    { Fixture.settings with services = List.map with_max Fixture.settings.services }
  in
  let _, requests = press (letters "+claude max" @ [ down; enter ]) (on_order "main" settings) in
  Alcotest.check sent "then it is the name"
    (writes
       [
         Set_order
           {
             order = "main";
             steps = specs settings "main" @ [ plain_spec "claude-code" "claude-max" ];
             max_context = None;
           };
       ])
    requests

(* Two services whose own names hold the letters of an effort. *)
let with_efforts_in_their_names =
  let glm =
    List.find (fun (s : service) -> String.equal s.name "glm-coding") Fixture.settings.services
  in
  let service name label model efforts : service =
    let account (a : account) = { a with name = name ^ "-home" } in
    let offer (o : offer) =
      { o with model; efforts = Some efforts; thinking_switch = false }
    in
    {
      glm with
      name;
      label;
      accounts = List.map account glm.accounts;
      offers = List.map offer (List.take 1 glm.offers);
    }
  in
  let services =
    Fixture.settings.services
    @ [
        service "minimax" "MiniMax" "minimax-m3.1-flash" [ Effort_high; Effort_max ];
        service "siliconflow" "SiliconFlow" "zai-org/glm-5.4" [ Effort_low; Effort_high ];
      ]
  in
  { Fixture.settings with services }

let test_the_name_of_a_service_is_no_effort () =
  let settings = with_efforts_in_their_names in
  let added text = snd (press (letters ("+" ^ text) @ [ enter ]) (on_order "main" settings)) in
  let put_in spec =
    Set_order { order = "main"; steps = specs settings "main" @ [ spec ]; max_context = None }
  in
  Alcotest.check sent "the max of MiniMax"
    (writes [ put_in (plain_spec ~effort:Effort_max "minimax" "minimax-m3.1-flash") ])
    (added "minimax-m3.1-flash max");
  Alcotest.check sent "the low of SiliconFlow"
    (writes [ put_in (plain_spec ~effort:Effort_low "siliconflow" "zai-org/glm-5.4") ])
    (added "zai-org/glm-5.4 low");
  Alcotest.check sent "an unlisted model needs a tool answer" []
    (added "minimax minimax-m9 max 300k");
  Alcotest.check sent "a model nobody lists after explicit confirmation"
    (writes
       [
         Setting
           (Describe_model
              {
                service = "minimax"; model = "minimax-m9"; max_context = 300_000;
                tools_support = Some true; efforts = Some [ Effort_max ]; images_support = None;
              });
         put_in (plain_spec ~effort:Effort_max "minimax" "minimax-m9");
       ])
    (snd (press (letters "+minimax minimax-m9 max 300k" @ [ enter; tab; enter ])
            (on_order "main" settings)))

let test_a_version_is_no_size () =
  let _, requests =
    press (letters "ngpt-6.2-sol 2507" @ [ enter ]) (opened Fixture.settings)
  in
  let saves : Models_request.t -> bool = function Settings (Write _) -> true | _ -> false in
  Alcotest.(check bool) "nothing is saved with a limit of 2507" false
    (List.exists saves requests)

let test_what_a_model_does_not_take_is_not_left_out () =
  let refused text =
    let store, requests =
      press (letters ("+" ^ text) @ [ enter ]) (on_order "main" Fixture.settings)
    in
    Alcotest.check sent (text ^ " is not saved without it") [] requests;
    Alcotest.(check bool) "and the list stays open" true (Option.is_some store.panel)
  in
  refused "gpt-6.3-astra xhigh";
  refused "gpt-6.3-astra 100k";
  (* glm-5.4-preview would take it. *)
  refused "glm-5.4 high"

let test_a_job_leaves_the_default_order () =
  let settings = Fixture.settings and job = "workspace_memory_curator" in
  let follows = on (Line (Follows_default job)) settings in
  let _, requests = press [ enter ] follows in
  Alcotest.check sent "with the models of the order"
    (writes [ Set_job_steps { job; steps = Some (specs settings "main") } ])
    requests;
  let with_one from =
    let _, requests = press (letters "+x-ai/grok-4.7" @ [ enter ]) from in
    Alcotest.check sent "or with one that somebody chose"
      (writes
         [ Set_job_steps { job; steps = Some [ plain_spec "openrouter" "x-ai/grok-4.7" ] } ])
      requests
  in
  with_one follows;
  with_one (on (Line (Job job)) settings);
  (* A person sees whom it would call, and can choose, before turning it on. *)
  let turned_off (j : job) = if String.equal j.name job then { j with enabled = false } else j in
  let off = { settings with jobs = List.map turned_off settings.jobs } in
  with_one (on (Line (Follows_default job)) off);
  with_one (on (Line (Job job)) off)

let test_a_job_is_first_told_how_long_its_answers_may_be () =
  let name = "librarian_memory" in
  let waits (j : job) =
    if String.equal j.name name then
      { j with steps = No_steps; lacks = Some Output_limit; max_output_tokens = None }
    else j
  in
  let settings = { Fixture.settings with jobs = List.map waits Fixture.settings.jobs } in
  let store = on (Line (Job name)) settings in
  let _, requests = press ((enter :: letters "8k") @ [ enter ]) store in
  Alcotest.check sent "one number is all it waits for"
    (writes [ Setting (Limit_job { job = name; max_output_tokens = Some 8_000 }) ])
    requests;
  Alcotest.(check bool) "before that no model is added to it" true
    (Models_keys.press ~page:10 (plain (Char "+")) store = None)

let test_the_values_of_a_step_go_with_one_key () =
  let settings = Fixture.settings in
  let _, requests = press (letters "x") (on_step "quick-answers" 0 settings) in
  let steps =
    match specs settings "quick-answers" with
    | own :: rest -> { own with request = [] } :: rest
    | [] -> Alcotest.fail "the fixture's order has two steps"
  in
  Alcotest.check sent "its account and its effort stay"
    (writes [ Set_order { order = "quick-answers"; steps; max_context = Some 200_000 } ])
    requests

let test_a_keeper_goes_to_another_order () =
  let keys = letters "wwriter" @ [ enter ] @ letters "rev" @ [ enter ] in
  let _, requests = press keys (opened Fixture.settings) in
  Alcotest.check sent "both were found by a few letters"
    (writes [ Assign { keepers = [ "writer" ]; order = Some "reviewers" } ])
    requests

let test_a_keeper_is_not_offered_the_order_it_is_on () =
  let store, _ = press (letters "w" @ [ enter ]) (on_order "main" Fixture.settings) in
  match open_now store with
  | Orders { chosen; _ } as picker ->
      Alcotest.(check bool) "Enter goes somewhere else" true
        (Option.is_some chosen && chosen <> Some "main");
      let store, _ = press [ plain (Char "x"); plain Backspace ] store in
      Alcotest.(check bool) "also after a letter was taken back" true
        (open_now store = picker)
  | _ -> Alcotest.fail "the list of orders is not open"

let test_a_keeper_of_another_order_comes_here () =
  (* [writer] is on [main]. *)
  let keys = letters "wwriter" @ [ enter; enter ] in
  let _, requests = press keys (on_order "reviewers" Fixture.settings) in
  Alcotest.check sent "it goes to the order the person stands on"
    (writes [ Assign { keepers = [ "writer" ]; order = Some "reviewers" } ])
    requests

let test_several_keepers_go_together () =
  let settings = Fixture.settings in
  let keys = letters "w" @ [ tab; tab; enter ] @ letters "long" in
  let store, _ = press keys (on_order "quick-answers" settings) in
  let subject = Models_panel.Keepers_go [ "discord-host"; "radio-host" ] in
  Alcotest.(check bool) "the Keepers of the order the person stood on are marked" true
    (open_now store = Orders { subject; query = "long"; chosen = None })

let test_an_account_moves_in_its_service () =
  let settings = Fixture.settings in
  let row = Models_rows.Account { service = "claude-code"; account = "claude-home" } in
  let _, requests = press (letters ">") (on (Line row) settings) in
  Alcotest.check sent "the account kept aside stays aside"
    (writes
       [
         Set_service
           {
             service = "claude-code";
             accounts = [ "claude-team-a"; "claude-home"; "claude-team-b" ];
             start = First;
           };
       ])
    requests

let test_an_order_somebody_uses_is_not_just_removed () =
  let settings = Fixture.settings in
  let store, requests = press (letters "d") (on_order "긴 글" settings) in
  Alcotest.check sent "nothing is removed yet" [] requests;
  let _, requests = press (letters "main" @ [ enter ]) store in
  Alcotest.check sent "its Keeper goes first"
    (writes [ Assign { keepers = [ "novelist" ]; order = None }; Remove_order { order = "긴 글" } ])
    requests;
  let _, requests = press (letters "d") (on_order "spare" settings) in
  Alcotest.check sent "the spare assignment is cleared before the order goes"
    (writes [ Setting (Set_spare { order = None }); Remove_order { order = "spare" } ])
    requests;
  let _, requests = press (letters "d") (on (Line Unused_orders) settings) in
  Alcotest.check sent "one key removes all that nobody uses, folded away or not"
    (writes [ Remove_order { order = "old-main" }; Remove_order { order = "trial" } ])
    requests

let test_the_last_model_stays () =
  let settings = Fixture.settings in
  let store, requests = press (letters "d") (on_step "spare" 0 settings) in
  Alcotest.check sent "an order without a model is not a thing" [] requests;
  Alcotest.(check bool) "and the reason is said" true (Option.is_some store.told)

let test_a_letter_is_text_where_text_is_written () =
  let store, requests = press (letters "wnud+<") (opened Fixture.settings) in
  Alcotest.check sent "nothing is saved" [] requests;
  let subject : Models_panel.keepers_of = { order = Some "main"; marked = [] } in
  Alcotest.(check bool) "every letter is in the search" true
    (open_now store = Keepers { subject; query = "nud+<"; chosen = None })

let test_a_whole_name_stands_first () =
  let named name (k : keeper) = { k with name } in
  let settings =
    match Fixture.settings.keepers with
    | first :: second :: _ ->
        { Fixture.settings with
          keepers = [ named "triage-night" first; named "triage" second ] }
    | [] | [ _ ] -> Alcotest.fail "the fixture has Keepers"
  in
  let found query =
    match Models_panel.find_keeper query with
    | Keepers finder ->
        List.map (fun (k : keeper) -> k.name) (Models_panel.keepers settings finder)
    | _ -> Alcotest.fail "a list of Keepers"
  in
  Alcotest.(check (list string)) "part of a name keeps the order of the list"
    [ "triage-night"; "triage" ] (found "tria");
  Alcotest.(check (list string)) "the whole name comes first"
    [ "triage"; "triage-night" ] (found "triage")

let test_the_other_keys_stay_the_apps () =
  let store = on_order "main" Fixture.settings in
  List.iter
    (fun key ->
      Alcotest.(check bool) "the screen leaves it" true
        (Models_keys.press ~page:10 key store = None))
    (letters "[]b?" @ [ { key = Char "s"; mods = { ctrl = true; alt = false; shift = false } } ])

let test_a_change_that_was_not_saved_waits_for_one_key () =
  let settings = Fixture.settings in
  let store, _ = press (letters "d") (on_step "main" 2 settings) in
  let reason = Masc_tui_core.Say.literal "connection refused" in
  let store, _ = Models_store.answered (Error { reason; may_be_saved = false }) store in
  let steps =
    match specs settings "main" with
    | [ first; second; _ ] -> [ first; second ]
    | _ -> Alcotest.fail "the fixture's order has three steps"
  in
  let _, requests = press (letters "s") store in
  Alcotest.check sent "it is sent again, without a second question"
    (writes [ Set_order { order = "main"; steps; max_context = None } ])
    requests;
  let store, _ = press [ plain Escape ] store in
  Alcotest.(check bool) "or let go" true (store.save.progress = Quiet)

let test_a_job_waits_for_an_order () =
  let exact = "librarian_exact" and memory = "librarian_memory" in
  let unset (j : job) =
    let lacks = if String.equal j.name memory then Output_limit else Model in
    { j with steps = No_steps; lacks = Some lacks; max_output_tokens = None }
  in
  let settings =
    {
      Fixture.settings with
      default_order = None;
      jobs = List.map unset Fixture.settings.jobs;
    }
  in
  let lines settings = Models_store.rows (opened settings) in
  Alcotest.(check (list bool)) "nobody can stand on one that the first order brings a model"
    [ false; false ]
    (List.map
       (fun name ->
         List.mem (Models_rows.Job name) (lines { settings with orders = []; keepers = [] }))
       [ exact; memory ]);
  let opens_something name =
    Option.is_some (Models_keys.press ~page:10 enter (on (Line (Job name)) settings))
  in
  Alcotest.(check bool) "with an order that is not the default it takes its own" true
    (opens_something exact);
  Alcotest.(check bool) "a limit is not asked for while the server would refuse it" false
    (opens_something memory)

let test_an_add_on_speaks_for_its_job () =
  let own = "Grades the answer" in
  let said description =
    { (List.hd Fixture.settings.jobs) with name = "quiz/grade"; description }
    |> Models_words.about_job
    |> List.map (Masc_tui_core.Say.resolve Masc_tui_core.Say.Lang_en)
  in
  Alcotest.(check string) "it goes by its whole id" "quiz/grade"
    (Masc_tui_core.Say.resolve Masc_tui_core.Say.Lang_en (Models_words.job "quiz/grade").name);
  let without = said None in
  Alcotest.(check bool) "it is said to be an Add-on's" true (without <> []);
  Alcotest.(check (list string)) "after its own words, when it has them" (own :: without)
    (said (Some own))

let test_an_add_on_waits_for_a_model () =
  let name = "quiz/author" in
  let author =
    {
      (List.hd Fixture.settings.jobs) with
      name;
      required = false;
      max_output_tokens = None;
      steps = No_steps;
      lacks = Some Table;
      answers_now = None;
    }
  in
  let settings = { Fixture.settings with jobs = author :: Fixture.settings.jobs } in
  let row = on (Line (Job name)) settings in
  let _, requests = press [ enter; enter ] row in
  Alcotest.check sent "a person has it follow the default order"
    (writes [ Set_job_steps { job = name; steps = None } ])
    requests;
  let _, requests = press (letters "+x-ai/grok-4.7" @ [ enter ]) row in
  Alcotest.check sent "or gives it a model of its own"
    (writes
       [ Set_job_steps { job = name; steps = Some [ plain_spec "openrouter" "x-ai/grok-4.7" ] } ])
    requests;
  Alcotest.(check bool) "before that a change of the default order does not reach it" false
    (List.exists
       (fun (j : job) -> String.equal j.name name)
       (Models_rows.followers settings "main"));
  let before_an_order = { settings with orders = []; default_order = None; keepers = [] } in
  Alcotest.(check bool) "and the first order brings it no model, so it does not wait for one" true
    (List.mem (Models_rows.Job name) (Models_store.rows (opened before_an_order)))

let test_a_job_somebody_does_is_folded () =
  let stuck = "librarian_exact" and passed_over = "verifier_exact" in
  let change (j : job) =
    match j.steps with
    | Own _ when String.equal j.name stuck -> { j with answers_now = None }
    | Own (first :: rest) when String.equal j.name passed_over ->
        { j with steps = Own ({ first with refusal = Some "it takes no such effort" } :: rest) }
    | Own _ | Followed _ | No_steps -> j
  in
  let settings =
    { Fixture.settings with jobs = List.map change Fixture.settings.jobs }
  in
  let in_sight settings =
    let job_of (row : Models_rows.t) = match row with Job name -> Some name | _ -> None in
    List.filter_map job_of (Models_store.rows (opened settings))
  in
  Alcotest.(check (list string)) "a person sees those that ask for one" [ stuck; passed_over ]
    (in_sight settings);
  let well = read { Fixture.settings with revision = "r2" } (on (Line (Job stuck)) settings) in
  Alcotest.(check bool) "one that is put right stays under the cursor" true
    (well.place.row = Some (Job stuck));
  let follows = "workspace_memory_curator" in
  let led = on (Number { owner = In_job follows; step = 0 }) Fixture.settings in
  Alcotest.(check bool) "and a refusal still leads to one that is folded" true
    (led.place.row = Some (Follows_default follows));
  let nobody_does (j : job) = { j with answers_now = None } in
  let jobs = List.map nobody_does Fixture.settings.jobs in
  let on_now =
    List.filter_map (fun (j : job) -> if j.enabled then Some j.name else None) jobs
  in
  Alcotest.(check (list string)) "one is in sight when its order answers and it does not" on_now
    (in_sight { Fixture.settings with jobs });
  let orders = List.map (fun (o : order) -> { o with answers_now = None }) Fixture.settings.orders in
  let silent = { Fixture.settings with jobs; orders } in
  let waiting = List.map (fun (j : job) -> j.name) (Models_rows.with_the_default silent) in
  Alcotest.(check bool) "those that go by the default order wait with it" true (waiting <> []);
  Alcotest.(check (list string)) "and there is nothing to do about them"
    (List.filter (fun name -> not (List.mem name waiting)) on_now)
    (in_sight silent);
  let with_seat seat ~answered =
    let of_reader (m : media) =
      { m with seat; answers_now = (if answered then m.answers_now else None) }
    in
    let chosen = List.filter (fun (m : media) -> Option.is_some m.step) Fixture.settings.media in
    { Fixture.settings with media = List.map of_reader chosen }
  in
  let seat_in_sight seat ~answered =
    let is_seat (row : Models_rows.t) =
      match row with Step { owner = In_seat _; _ } -> true | _ -> false
    in
    List.exists is_seat (Models_store.rows (opened (with_seat seat ~answered)))
  in
  Alcotest.(check (list bool)) "nor a seat for images whose own model is away"
    [ true; true; false; false ]
    [
      seat_in_sight Reads_images ~answered:false; seat_in_sight Makes_images ~answered:false;
      seat_in_sight Reads_images ~answered:true; seat_in_sight Makes_images ~answered:true;
    ];
  let unasked picked =
    let media = [ { seat = Reads_images; step = None; answers_now = None; picked } ] in
    List.mem (Models_rows.Empty_seat Reads_images)
      (Models_store.rows (opened { Fixture.settings with media }))
  in
  Alcotest.(check (list bool)) "nor the one that reads them when MASC finds no model for it"
    [ true; false ]
    [
      unasked None; unasked (Some { model = "glm-5.4"; effort = None; account = "z-ai" });
    ];
  let said ?picked seat =
    let settings = with_seat seat ~answered:false in
    let media = List.map (fun (m : media) -> { m with picked }) settings.media in
    List.length (Models_headline.everybody { settings with media })
  in
  let glm : pick = { model = "glm-5.4"; effort = None; account = "z-ai" } in
  Alcotest.(check (list int)) "a seat is not filled while its model is away, unless MASC finds another"
    [ 0; 1; 1 ]
    (let least = said ~picked:glm Makes_images in
     List.map (fun count -> count - least)
       [ least; said Makes_images; said Reads_images ])

let test_down_reaches_every_line () =
  let store = opened Fixture.settings in
  let rows = List.length (Models_store.rows store) in
  let store, _ = press (List.init (rows - 1) (fun _ -> down)) store in
  Alcotest.(check int) "the last line" (rows - 1) store.place.index;
  let middle, _ = press [ up; up ] store in
  let last, _ = press [ plain End ] middle in
  Alcotest.(check int) "End goes there from any line" (rows - 1) last.place.index;
  let first, _ = press [ plain Home ] middle in
  Alcotest.(check int) "and Home to the first" 0 first.place.index

let test_a_line_is_found_by_its_name () =
  let found words =
    let store, _ = press (letters ("/" ^ words) @ [ enter ]) (opened Fixture.settings) in
    store.place
  in
  let stands says expected (place : Models_place.t) =
    Alcotest.(check bool) says true (place.row = Some expected)
  in
  let job = found "tool approval" in
  stands "a job that is folded away" (Job "hitl_auto_judge") job;
  Alcotest.(check bool) "which opens the fold" true job.folds.quiet;
  stands "an account goes before the models of its service"
    (Account { service = "claude-code"; account = "claude-team-b" })
    (found "claude b");
  stands "an order before the models in it" (Order "reviewers") (found "reviewers");
  stands "a model by where it stands, as the line says it"
    (Step { owner = In_order "main"; step = 1; was = List.nth (specs Fixture.settings "main") 1 })
    (found "main 2")

let test_one_key_goes_to_what_needs_a_person () =
  let settings = Fixture.settings in
  let asking (row : Models_rows.t option) =
    match row with
    | Some (Account { service; account }) ->
        let of_name name (s : service) = String.equal s.name name in
        let service = List.find (of_name service) settings.services in
        let is_it (a : account) = String.equal a.name account in
        Option.is_some (Models_standing.wants service (List.find is_it service.accounts))
    | Some _ | None -> false
  in
  let store, requests = press (letters "f") (opened settings) in
  Alcotest.(check bool) "to the account that has to sign in again" true
    (asking store.place.row);
  Alcotest.check sent "and nothing is changed by it" [] requests;
  let around, _ = press (letters "f") store in
  Alcotest.(check bool) "around to the same one, as there is no other" true
    (around.place.row = store.place.row);
  let folded =
    let off (s : service) = List.for_all (fun (a : account) -> not a.enabled) s.accounts in
    List.find off settings.services
  in
  let away = List.hd folded.accounts in
  let place : Models_rows.t = Account { service = folded.name; account = away.name } in
  Alcotest.(check bool) "one that is folded away is unfolded" true
    ((Models_store.next [ Line place ] store).place.row = Some place);
  let both = Models_headline.places settings @ [ Line place ] in
  let passed (store : Models_store.t) = Models_place.passed settings both store.place in
  let first = Models_store.next both (opened settings) in
  Alcotest.(check (list (pair (option int) int))) "it knows which of them it is on"
    [ (None, 2); (Some 1, 2); (Some 2, 2); (Some 1, 2) ]
    (List.map passed
       [
         opened settings; first; Models_store.next both first;
         Models_store.next both (Models_store.next both first);
       ])

(* The settings after the step was taken out of the order. *)
let without_step (settings : Wire_models.t) name step =
  let orders =
    List.map
      (fun (o : order) ->
        if String.equal o.name name then
          { o with steps = List.filteri (fun i _ -> not (Int.equal i step)) o.steps }
        else o)
      settings.orders
  in
  { settings with revision = "r2"; orders }

let is_on order step (settings : Wire_models.t) (store : Models_store.t) =
  let was = List.nth (specs settings order) step in
  store.place.row = Some (Step { owner = In_order order; step; was })

let test_the_last_step_taken_out_twice () =
  let settings = Fixture.settings in
  let store, _ = press (letters "d") (on_step "긴 글" 1 settings) in
  let store, _ =
    Models_store.answered
      (Ok (Saved { revision = "r2"; undo = None; keys_left = []; warnings = []; connected = None }))
      store
  in
  let left = without_step settings "긴 글" 1 in
  let store = read left store in
  Alcotest.(check bool) "the person is on the last step that is left" true
    (is_on "긴 글" 0 left store);
  let store, requests = press (letters "d") store in
  Alcotest.check sent "and the order below it stays" [] requests;
  Alcotest.(check bool) "with the reason" true (Option.is_some store.told)

let test_a_step_somebody_else_took_out () =
  let settings = Fixture.settings in
  let left = without_step settings "main" 1 in
  Alcotest.(check bool) "the same step is found at its new place" true
    (is_on "main" 1 left (read left (on_step "main" 2 settings)));
  let store = read left (on_step "main" 1 settings) in
  Alcotest.(check bool) "nothing is chosen in the place of the one that is gone" true
    (store.place.row = None);
  let store, requests = press (enter :: letters "d+") store in
  Alcotest.check sent "so no key changes the step that is there now" [] requests;
  Alcotest.(check bool) "and none opens a window over it" true
    (store.panel = None && Option.is_some store.told);
  Alcotest.(check bool) "until the person goes to it" true
    (is_on "main" 1 left (fst (press [ down ] store)))

let with_steps order change (settings : Wire_models.t) =
  let changed (o : order) =
    if String.equal o.name order then { o with steps = change o.steps } else o
  in
  { settings with revision = "r2"; orders = List.map changed settings.orders }

let test_a_line_that_is_looked_for_while_the_settings_change () =
  let settings = Fixture.settings in
  let to_reviewers = letters "/reviewers" @ [ enter ] in
  let store, _ =
    press ((letters "+x-ai/grok-4.7" @ [ enter ]) @ to_reviewers) (on_order "main" settings)
  in
  let store, _ =
    Models_store.answered
      (Ok (Saved { revision = "r2"; undo = None; keys_left = []; warnings = []; connected = None }))
      store
  in
  let one_more = function
    | (first : step) :: _ as steps ->
        steps @ [ { first with spec = plain_spec "openrouter" "x-ai/grok-4.7" } ]
    | [] -> Alcotest.fail "the fixture's order has steps"
  in
  let store = read (with_steps "main" one_more settings) store in
  Alcotest.(check bool) "the save does not take the person back to its line" true
    (store.place.row = Some (Order "reviewers"));
  let warmer index (s : step) =
    if index = 1 then { s with spec = { s.spec with request = [ ("top_p", `Float 0.9) ] } }
    else s
  in
  let changed = with_steps "main" (List.mapi warmer) settings in
  let looking, _ = press (letters "/main 2") (opened settings) in
  let store, _ = press [ enter ] (read changed looking) in
  Alcotest.(check bool) "a step somebody else gave a value is still chosen" true
    (is_on "main" 1 changed store)

let test_the_other_step_with_the_same_model () =
  let steps (o : order) =
    match o.steps with
    | [ sol; opus; glm ] ->
        let less = { opus with spec = { opus.spec with effort = Some Effort_low } } in
        [ opus; glm; less; sol ]
    | _ -> Alcotest.fail "the fixture's order has three steps"
  in
  let both (o : order) = if String.equal o.name "main" then { o with steps = steps o } else o in
  let settings =
    { Fixture.settings with orders = List.map both Fixture.settings.orders }
  in
  let left = without_step settings "main" 2 in
  Alcotest.(check bool) "it is not the one somebody else took out" true
    ((read left (on_step "main" 2 settings)).place.row = None);
  let store, _ = press (letters "d") (on_step "main" 2 settings) in
  let store, _ =
    Models_store.answered
      (Ok (Saved { revision = "r2"; undo = None; keys_left = []; warnings = []; connected = None }))
      store
  in
  Alcotest.(check bool) "nor the next to go when the person takes one out" true
    (is_on "main" 2 left (read left store))

let test_a_question_is_about_the_line_it_was_asked_of () =
  let settings = with_efforts_in_their_names in
  let service = "minimax" and model = "minimax-m9" in
  let started, requests =
    press (letters "+minimax minimax-m9 max" @ [ enter ]) (on_order "main" settings)
  in
  Alcotest.check sent "entering the question did not query another service" [] requests;
  (match open_now started with
   | Model { question = Some _; _ } -> ()
   | _ -> Alcotest.fail "the model question did not open");
  let steps = specs settings "main" @ [ plain_spec ~effort:Effort_max service model ] in
  let expected =
    writes
      [ Setting
          (Describe_model
             { service; model; max_context = 262_000; tools_support = Some true;
               efforts = Some [ Effort_max ]; images_support = None });
        Set_order { order = "main"; steps; max_context = None } ]
  in
  let written = letters "262k" @ [ tab; enter ] in
  List.iter
    (fun between ->
      Alcotest.check sent "the original model receives the size and tool declaration"
        expected (snd (press (between @ written) started)))
    [ []; [ down; down; plain End; up ] ]

let test_a_menu_item_that_is_gone () =
  let settings = Fixture.settings in
  let store, _ = press [ enter; down; down ] (on_order "reviewers" settings) in
  Alcotest.(check bool) "the person is about to make it the default" true
    (open_now store
    = Menu
        {
          row = Order "reviewers";
          chosen = Some (Save (Set (Set_default { order = "reviewers" })));
        });
  let theirs = { settings with revision = "r2"; default_order = Some "reviewers" } in
  let store, requests = press [ enter ] (read theirs store) in
  Alcotest.check sent "somebody did, and the item that took its place is not chosen" []
    requests;
  Alcotest.(check bool) "the menu waits for another choice" true
    (Option.is_some store.panel)

let () =
  let case name test = Alcotest.test_case name `Quick test in
  Alcotest.run "models keys"
    [
      ( "a change",
        [
          case "a new order" test_a_new_order_takes_the_name_of_its_model;
          case "one model after another" test_one_model_after_another;
          case "a new order is saved whole" test_a_new_order_is_saved_whole;
          case "a model with its effort and context" test_a_model_with_its_effort_and_context;
          case "the context of every order, from any line"
            test_the_context_of_every_order_is_one_key_away;
          case "a model replaced from any line"
            test_a_model_is_replaced_from_wherever_a_person_is;
          case "a model nobody lists" test_a_model_nobody_lists_and_its_service;
          case "the highlighted model must be uniquely named" test_a_search_hit_is_not_the_name;
          case "a name cannot select a service" test_an_unlisted_model_waits_for_its_service;
          case "a model nobody lists, in a new order"
            test_a_new_order_does_not_guess_the_service;
          case "a name that ends like an effort" test_a_name_can_end_like_an_effort;
          case "a service named like an effort" test_the_name_of_a_service_is_no_effort;
          case "a version after the name" test_a_version_is_no_size;
          case "what a model does not take" test_what_a_model_does_not_take_is_not_left_out;
          case "a job" test_a_job_leaves_the_default_order;
          case "a job without a limit" test_a_job_is_first_told_how_long_its_answers_may_be;
          case "the values of a step" test_the_values_of_a_step_go_with_one_key;
          case "a Keeper" test_a_keeper_goes_to_another_order;
          case "another order" test_a_keeper_is_not_offered_the_order_it_is_on;
          case "a Keeper of another order" test_a_keeper_of_another_order_comes_here;
          case "several Keepers" test_several_keepers_go_together;
          case "an account" test_an_account_moves_in_its_service;
        ] );
      ( "nothing by accident",
        [
          case "an order somebody uses" test_an_order_somebody_uses_is_not_just_removed;
          case "the last model" test_the_last_model_stays;
          case "text" test_a_letter_is_text_where_text_is_written;
          case "a whole name" test_a_whole_name_stands_first;
          case "keys of the app" test_the_other_keys_stay_the_apps;
        ] );
      ( "the screen",
        [
          case "a change that was not saved" test_a_change_that_was_not_saved_waits_for_one_key;
          case "every line" test_down_reaches_every_line;
          case "a line by its name" test_a_line_is_found_by_its_name;
          case "what needs a person" test_one_key_goes_to_what_needs_a_person;
          case "the last step, taken out twice" test_the_last_step_taken_out_twice;
          case "a step somebody else took out" test_a_step_somebody_else_took_out;
          case "a line that is looked for meanwhile"
            test_a_line_that_is_looked_for_while_the_settings_change;
          case "two steps with one model" test_the_other_step_with_the_same_model;
          case "a question over the list" test_a_question_is_about_the_line_it_was_asked_of;
          case "a menu item that is gone" test_a_menu_item_that_is_gone;
          case "a job before its order" test_a_job_waits_for_an_order;
          case "a job of an Add-on" test_an_add_on_speaks_for_its_job;
          case "a job of an Add-on without a table" test_an_add_on_waits_for_a_model;
          case "a job somebody does" test_a_job_somebody_does_is_folded;
        ] );
    ]
