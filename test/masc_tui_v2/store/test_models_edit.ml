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
      Yojson.Safe.pretty_print ppf (body (prepare ~expected_revision:"" (Edit changes))))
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
  | Make _ | Ask_first _ | Same_as_now | Nothing_chosen | No_window | No_tools | No_images ->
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

(* "main" calls sol with a medium effort next to opus. *)
let test_steps_that_come_to_be_the_same_are_counted () =
  let gone effort =
    Models_replacing.made_one Fixture.settings
      ~owners:[ In_order "main"; In_order "reviewers" ]
      ~service:"claude-code" ~model:"claude-opus-5-6"
      { service = "codex"; model = "gpt-6.2-sol"; effort; thinking = Keep; drops_request = false }
  in
  Alcotest.(check int) "one with the same effort" 1 (gone (Put Effort_medium));
  Alcotest.(check int) "none with its own" 0 (gone Keep)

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

(* The default names no order, and what one Keeper was given names none either. *)
let on_no_order (settings : Wire_models.t) =
  let is_off (k : keeper) = k.follows_default || String.equal k.name "novelist" in
  let off (k : keeper) =
    if is_off k then
      { k with order = None; next = None; next_after = []; skipped = [] }
    else k
  in
  { settings with default_order = None; keepers = List.map off settings.keepers }

let test_keepers_on_no_order_take_the_default_along () =
  let settings = on_no_order Fixture.settings in
  let all =
    List.map (fun (k : keeper) -> k.name) (Models_rows.without_order settings)
  in
  Alcotest.check changes "one of them is assigned by name"
    [ Assign { keepers = [ "planner" ]; order = Some "main" } ]
    (made settings (Put_keepers { keepers = [ "planner" ]; order = "main" }));
  Alcotest.check changes "all of them go on following the default"
    [
      Setting (Set_default { order = "main" });
      Assign { keepers = [ "novelist" ]; order = None };
    ]
    (made settings (Put_keepers { keepers = all; order = "main" }))

let test_everybody_goes_by_the_first_order () =
  let spec = List.hd (specs Fixture.settings "reviewers") in
  let settings = { (on_no_order Fixture.settings) with orders = [] } in
  let first : Models_choice.chosen = { call = { spec; describe = None }; limit = None } in
  let choice = Models_choice.start settings (New_order { for_everybody = false; chosen = [ first ] }) in
  let edit =
    match Models_decision.decide settings choice with
    | Make { first; next } -> Models_decision.new_order settings ~first ~next ~for_everybody:false
    | Save _ | Ask_first _ | Same_as_now | Nothing_chosen | No_window | No_tools | No_images ->
        Alcotest.fail "finishing the selection should create the first order"
  in
  Alcotest.check changes "it is the default, and whoever was given a name of none follows it"
    [
      Set_order { order = "main"; steps = [ spec ]; max_context = None };
      Setting (Set_default { order = "main" });
      Assign { keepers = set_apart settings; order = None };
    ]
    (made settings edit);
  Alcotest.(check string) "and it is called what a first order always is" "main"
    (Models_decision.new_name settings ~first:spec.model)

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

let test_an_order_a_patch_calls_is_used () =
  let patch ?(orders = []) ?(follows_default = false) name : patch =
    { name; orders; follows_default }
  in
  let settings = Fixture.settings in
  let unused patches =
    List.map
      (fun (o : order) -> o.name)
      (Models_rows.orders { settings with patches }).unused
  in
  let calls_trial = patch "judge" ~orders:[ "trial" ] in
  Alcotest.(check (pair (list string) (list string)))
    "only the one it calls is no longer among those nobody uses"
    ([ "trial"; "old-main" ], [ "old-main" ])
    (unused [], unused [ calls_trial ]);
  let settings =
    { settings with patches = [ calls_trial; patch "panel" ~follows_default:true ] }
  in
  let names order = List.map (fun (p : patch) -> p.name) (Models_rows.patches settings order) in
  Alcotest.(check (pair (list string) (list string))) "one whose order is gone is astray"
    ([], [ "judge" ])
    ( Models_rows.patches_astray settings,
      Models_rows.patches_astray
        { settings with
          orders = List.filter (fun (o : order) -> o.name <> "trial") settings.orders
        } );
  Alcotest.(check (list (list string))) "a patch that names no order calls the default one"
    [ [ "panel" ]; [ "judge" ]; [] ]
    (List.map names [ "main"; "trial"; "old-main" ])

let test_the_orders_nobody_uses_go_together () =
  let settings = Fixture.settings in
  Alcotest.check changes "the last one first, so that taking it back keeps their places"
    [ Remove_order { order = "old-main" }; Remove_order { order = "trial" } ]
    (made settings (Remove_orders [ "trial"; "old-main" ]));
  Alcotest.(check bool) "one that is gone meanwhile stops it" true
    (Models_edit.changes settings (Remove_orders [ "trial"; "gone" ])
     = Error (Models_edit.Order_missing "gone"))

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
let on_glm text settings purpose =
  let typed = Models_choice.start settings purpose |> Models_choice.type_text text in
  let is_glm : Models_items.item -> bool = function
    | Line (Written { service; _ }) -> String.equal service.name "glm-coding"
    | Line (Offered _ | Listed _) | More _ -> false
  in
  let index = List.find_index is_glm (Models_choice.items settings typed) in
  let first =
    match Models_choice.under_cursor settings typed with
    | None -> Models_choice.move settings 1 typed
    | Some _ -> typed
  in
  Models_choice.move settings (Option.get index) first

let unknown settings purpose =
  match Models_decision.decide settings (on_glm "glm-6" settings purpose) with
  | Ask_first asked -> Models_choice.type_text "262k" asked
  | Save _ | Make _ | Same_as_now | Nothing_chosen | No_window | No_tools | No_images ->
      Alcotest.fail "a model nobody knows asks for its window first"

(* {1 What a step says stays until a person changes it} *)

let saying settings name index edit =
  let step place (s : step) = if place = index then { s with spec = edit s.spec } else s in
  on_order settings name (fun o -> { o with steps = List.mapi step o.steps })

(* The order [main] with another step in one place. *)
let with_step settings index spec =
  let steps = List.mapi (fun i own -> if i = index then spec else own) (specs settings "main") in
  [ Set_order { order = "main"; steps; max_context = None } ]

let test_the_account_a_step_names_stays () =
  let own (spec : spec) = { spec with accounts = Some [ "glm-home" ] } in
  let settings = saying Fixture.settings "main" 2 own in
  let at = at settings "main" 2 in
  let choice = Models_choice.start settings (Change at) in
  Alcotest.check changes "also when it is the only one of its service"
    (with_step settings 2 { at.was with thinking = Some false })
    (sent_for settings (Models_choice.turn_manner settings 1 choice));
  Alcotest.check changes "until the person leaves it to the service"
    (with_step settings 2 { at.was with accounts = None })
    (sent_for settings (Models_choice.turn_accounts settings 1 choice))

let test_an_effort_nobody_lists_stays () =
  let says (effort, thinking) =
    let settings =
      saying Fixture.settings "main" 1 (fun spec -> { spec with effort; thinking })
    in
    let at = at settings "main" 1 in
    let choice = Models_choice.start settings (Change at) in
    Alcotest.(check bool) "opening the list changes nothing" true
      (Models_decision.decide settings choice = Same_as_now);
    Alcotest.check changes "and it stays when something else is changed"
      (with_step settings 1 { at.was with accounts = Some [ "claude-home" ] })
      (sent_for settings (Models_choice.turn_accounts settings 1 choice))
  in
  List.iter says [ (Some Effort_ultra, None); (None, Some false) ]

let test_a_model_off_the_list_is_not_replaced_by_another () =
  let settings =
    saying Fixture.settings "main" 0 (fun spec -> { spec with model = "gpt-6.1-sol" })
  in
  let at = at settings "main" 0 in
  let choice = Models_choice.start settings (Change at) in
  Alcotest.(check bool) "opening the list changes nothing" true
    (Models_decision.decide settings choice = Same_as_now);
  Alcotest.check changes "another effort is for the same model"
    (with_step settings 0 { at.was with effort = Some Effort_high })
    (sent_for settings (Models_choice.turn_manner settings 1 choice))

let test_existing_api_step_preserves_unknown_capabilities () =
  let settings =
    saying Fixture.settings "main" 2 (fun spec ->
        { spec with model = "glm-remote"; accounts = Some [ "glm-home" ] })
  in
  let at = at settings "main" 2 in
  let choice = Models_choice.start settings (Change at) in
  Alcotest.check changes "changing only accounts sends no model declaration"
    (with_step settings 2 { at.was with accounts = None })
    (sent_for settings (Models_choice.turn_accounts settings 1 choice))

let test_catalogue_tools_and_listed_window () =
  let model = "x-ai/grok-4.7" in
  let service (s : service) =
    if not (String.equal s.name "openrouter") then s
    else
      let omit (o : offer) = if String.equal o.model model then { o with window = None } else o in
      { s with offers = List.map omit s.offers }
  in
  let settings = { Fixture.settings with services = List.map service Fixture.settings.services } in
  List.iter (fun takes_tools ->
    let listed : Wire_model_listing.model =
      { model; window = Some 128_000; takes_tools; takes_images = None;
        efforts = None; thinking_switch = false }
    in
    let request = Wire_model_listing.prepare ~revision:settings.revision ~account:"openrouter-home" in
    let choice =
      Models_choice.start settings (Add (In_order "main"))
      |> Models_choice.ask_account settings ~request
      |> Models_choice.heard settings ~request (Ok [ listed ])
      |> Models_choice.type_text model
    in
    match sent_for settings choice with
    | Setting (Describe_model { max_context; tools_support; _ }) :: Set_order _ :: [] ->
        Alcotest.(check int) "listed window" 128_000 max_context;
        Alcotest.(check (option bool)) "catalogue owns tool support" (Some true) tools_support
    | _ -> Alcotest.fail "expected the description and the new step together")
    [ None; Some false ]

let test_a_service_that_is_gone_chooses_nothing () =
  let settings =
    saying Fixture.settings "main" 0 (fun spec -> { spec with service = "gone" })
  in
  let choice = Models_choice.start settings (Change (at settings "main" 0)) in
  Alcotest.(check bool) "no other model is chosen in its place" true
    (Models_decision.decide settings choice = Nothing_chosen);
  Alcotest.(check bool) "until the person goes to one" true
    (Option.is_some (Models_choice.current settings (Models_choice.move settings 1 choice)))

(* {1 A number that is written} *)

let test_a_number_is_read_as_it_is_written () =
  Alcotest.(check (list (option int))) "down to the last token"
    [ Some 2_010_000; Some 16_100; Some 262_144; Some 200_000; None; None ]
    (List.map Models_words.read_tokens
       [ "2.01M"; "16.1k"; "262,144"; "200k"; "1.2345k"; "many" ])

let test_a_number_nobody_touched_is_not_saved () =
  let settings =
    on_order Fixture.settings "main" (fun o -> { o with context_limit = Some 262_144 })
  in
  let enter ~opened_with value text = Models_value.read settings value ~opened_with text in
  let same value =
    let now = Models_value.now settings value in
    Alcotest.(check bool) "Enter on what is there changes nothing" true
      (enter ~opened_with:now value now = Same)
  in
  List.iter same Models_value.[ Context_of_order "main"; Calls_of_account "claude-home" ];
  Alcotest.(check bool) "nor on what somebody changed since the window opened" true
    (enter ~opened_with:"200k" (Context_of_order "main") "200k" = Same);
  Alcotest.(check bool) "an empty field takes the number away" true
    (enter ~opened_with:"4" (Calls_of_account "claude-home") " "
    = Change (Set (Limit_account { account = "claude-home"; max_concurrent = None })))

let described ?efforts ~tools () =
  Setting
    (Describe_model
       {
         service = "glm-coding"; model = "glm-6"; max_context = 262_000;
         tools_support = Some tools; efforts; images_support = None;
       })

let glm_6 : spec =
  {
    service = "glm-coding"; model = "glm-6"; effort = None; thinking = None; accounts = None;
    request = [];
  }

let test_a_model_nobody_knows_is_described_with_the_step () =
  let settings = Fixture.settings in
  let choose = unknown settings (Add (In_order "main")) in
  Alcotest.(check bool) "an order does not imply support" true
    (Models_decision.decide settings choose = No_tools);
  let confirmed = Models_choice.turn_tools choose in
  Alcotest.(check bool) "an explicit no stays no" true
    (Models_decision.decide settings (Models_choice.turn_tools confirmed) = No_tools);
  Alcotest.check changes "its window and explicit tool support go along"
    [
      described ~tools:true ();
      Set_order
        { order = "main"; steps = specs settings "main" @ [ glm_6 ]; max_context = None };
    ]
    (sent_for settings confirmed)

let test_a_size_typed_after_the_name_is_not_asked_for () =
  let settings = Fixture.settings and main = Models_choice.Add (In_order "main") in
  (match Models_decision.decide settings (on_glm "glm-6 262k" settings main) with
   | Ask_first asked ->
       Alcotest.check changes "the same is saved after explicit confirmation"
         (sent_for settings (Models_choice.turn_tools (unknown settings main)))
         (sent_for settings (Models_choice.turn_tools asked))
   | Save _ | Make _ | Same_as_now | Nothing_chosen | No_window | No_tools | No_images ->
       Alcotest.fail "the size is not evidence for tools");
  match
    Models_decision.decide settings
      (on_glm "glm-6 262k" settings (Add (In_job "librarian_memory")))
  with
  | Ask_first { question = Some { window; tools = None; _ }; _ } ->
      Alcotest.(check string) "what is left to say is asked, with the size filled in"
        "262000" window
  | Ask_first _ | Save _ | Make _ | Same_as_now | Nothing_chosen | No_window | No_tools | No_images ->
      Alcotest.fail "nobody knows whether the model takes tools"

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
    (sent_for settings without);
  let called =
    on_order settings "main" (fun o ->
        { o with steps = o.steps @ [ { (List.hd o.steps) with spec = glm_6 } ] })
  in
  let shared = unknown called (Add (In_job name)) in
  Alcotest.(check bool) "another order's use cannot supply an answer" true
    (Models_decision.decide called shared = No_tools);
  Alcotest.check changes "the answer is shared after confirmation"
    [
      described ~tools:true ();
      Set_job_steps { job = name; steps = Some (own @ [ glm_6 ]) };
    ]
    (sent_for called (Models_choice.turn_tools shared))

(* On a server of one's own. Its window is known, and nothing else is. *)
let mini : spec = { glm_6 with service = "workshop"; model = "inkling-2-mini" }

let mini_is ?efforts ?images_support () =
  Setting
    (Describe_model
       {
         service = mini.service; model = mini.model; max_context = 262_144;
         tools_support = Some true; efforts; images_support;
       })

let choose_mini settings purpose =
  Models_choice.start settings purpose |> Models_choice.type_text mini.model

(* The menu is a vocabulary. The allowance names the levels actually used. *)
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
    (sent_for settings (to_high (Models_choice.turn_tools (unknown settings (Add (In_order "main"))))));
  let added = choose_mini settings (Add (In_order "main")) in
  Alcotest.check changes "with one whose window is known"
    [ mini_is ~efforts:[ Effort_high ] (); main { mini with effort = Some Effort_high } ]
    (sent_for settings (to_high added));
  Alcotest.check changes "not when the service decides" [ main mini ] (sent_for settings added);
  let service = "claude-code" and model = "claude-opus-5-5" in
  Alcotest.check changes "and what the steps say goes along to the model that takes over"
    [
      mini_is ~efforts:[ Effort_max ] ();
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
    (sent_for settings (choose_mini settings (Everywhere { service; model })));
  let call effort : Models_edit.call =
    { spec = { mini with effort = Some effort }
    ; describe = Some { max_context = 262_144; tools_support = Some true;
                        efforts = Some [ effort ]; images_support = None; listing = Unlisted }
    }
  in
  let first = call Effort_low and second = call Effort_high in
  Alcotest.check changes "two calls in one new order share exactly their two levels"
    [ mini_is ~efforts:[ Effort_low; Effort_high ] ()
    ; Set_order { order = "two"; steps = [ first.spec; second.spec ]; max_context = None } ]
    (made settings (New_order { name = "two"; first; next = [ second ]; limit = None;
                                for_everybody = false }));
  let mixed =
    on_order settings "spare" (fun o ->
        let step = List.hd o.steps in
        { o with steps =
            [ { step with spec = first.spec; refusal = None }
            ; { step with spec = { mini with effort = Some Effort_ultra }; refusal = Some "refused" } ] })
  in
  Alcotest.check changes "existing low is retained while a refused ultra is excluded"
    [ mini_is ~efforts:[ Effort_low; Effort_high ] (); main second.spec ]
    (sent_for mixed (Models_choice.turn_manner mixed 5 (choose_mini mixed (Add (In_order "main")))))

let test_local_allowance_on_reopen () =
  let before = Fixture.settings in
  let only_high local =
    let amend (s : service) =
      if not (String.equal s.name mini.service) then s
      else
        { s with offers =
            List.map (fun (o : offer) ->
              { o with efforts = Some [ Effort_high ]; unverified_efforts = local }) s.offers }
    in
    { before with services = List.map amend before.services }
  in
  let open_list = only_high (Some [ Effort_high ]) in
  let medium = { mini with effort = Some Effort_medium } in
  let adding settings =
    Models_choice.start settings (Add (In_order "main"))
    |> Models_choice.type_text (mini.model ^ " medium")
  in
  Alcotest.check changes "a re-opened declaration retains high and adds medium"
    [ mini_is ~efforts:[ Effort_medium; Effort_high ] ()
    ; Set_order { order = "main"; steps = specs open_list "main" @ [medium]; max_context = None } ]
    (sent_for open_list (adding open_list));
  let closed = only_high None in
  let can_choose settings =
    let choice = choose_mini settings (Add (In_order "main")) in
    Models_choice.current settings choice
    |> Option.exists (fun line -> Models_choice.takes_effort choice line Effort_medium)
  in
  Alcotest.(check bool) "an authoritative list stays closed" false (can_choose closed);
  let service = "workshop" and model = "replace-this" in
  let shared =
    saying open_list "main" 0 (fun spec -> { spec with service; model; effort = Some Effort_medium })
  in
  let replace = choose_mini shared (Everywhere { service; model }) in
  Alcotest.check changes "a replacement retaining medium also preserves high"
    [ mini_is ~efforts:[ Effort_medium; Effort_high ] ()
    ; Replace_model
        { service; model
        ; with_ = { service; model = mini.model; effort = Keep; thinking = Keep; drops_request = false }
        } ]
    (sent_for shared replace)

(* The server goes past it until somebody writes down which efforts it takes. *)
let test_a_refused_step_is_corrected_as_it_stands () =
  let last refusal =
    let spec = { mini with effort = Some Effort_high } in
    on_order Fixture.settings "main" (fun o ->
        { o with steps = o.steps @ [ { (List.hd o.steps) with spec; calls = []; refusal } ] })
  in
  let opened settings =
    let index = List.length (specs settings "main") - 1 in
    Models_choice.start settings (Change (at settings "main" index))
  in
  let called = last None in
  Alcotest.(check bool) "one that is called has nothing to add" true
    (Models_decision.decide called (opened called) = Same_as_now);
  let refused = last (Some "nothing says that it takes this effort") in
  Alcotest.check changes "saving it as it is writes them down"
    [
      mini_is ~efforts:[ Effort_high ] ();
      Set_order { order = "main"; steps = specs refused "main"; max_context = None };
    ]
    (sent_for refused (opened refused))

(* Of a name that no list has, only its service can say something. *)
let test_a_service_says_what_an_unknown_model_takes () =
  let takes unknown_model_efforts =
    let of_service (service : service) =
      if String.equal service.name glm_6.service then { service with unknown_model_efforts }
      else service
    in
    let settings = Fixture.settings in
    { settings with services = List.map of_service settings.services }
  in
  let is_saved settings last =
    [
      described ~tools:true ();
      Set_order
        { order = "main"; steps = specs settings "main" @ [ last ]; max_context = None };
    ]
  in
  let turned by settings =
    sent_for settings
      (Models_choice.turn_manner settings by
         (Models_choice.turn_tools (unknown settings (Add (In_order "main")))))
  in
  let none = takes (Some []) and two = takes (Some [ Effort_low; Effort_high ]) in
  Alcotest.check changes "none, so there is nothing to choose" (is_saved none glm_6)
    (turned 1 none);
  Alcotest.check changes "or only these, which need not be written down"
    (is_saved two { glm_6 with effort = Some Effort_high })
    (turned 2 two)

(* The server passes over a model for images while nobody says that it reads
   them. *)
let test_whether_a_model_reads_images () =
  let settings = Fixture.settings in
  let reader = choose_mini settings (Add (In_seat Reads_images)) in
  let asked =
    match Models_decision.decide settings reader with
    | Ask_first asked -> asked
    | Save _ | Make _ | Same_as_now | Nothing_chosen | No_window | No_tools | No_images ->
        Alcotest.fail "the seat cannot imply support"
  in
  Alcotest.(check bool) "an image reader cannot save an unknown capability" true
    (Models_decision.decide settings asked = No_images);
  Alcotest.(check bool) "a negative answer is not promoted" true
    (Models_decision.decide settings (Models_choice.turn_images settings (-1) asked) = No_images);
  Alcotest.check changes "confirmed image reader"
    [
      mini_is ~images_support:true ();
      Set_media { seat = Reads_images; step = Some mini };
    ]
    (sent_for settings (Models_choice.turn_images settings 1 asked));
  let corrected settings =
    Models_choice.start settings
      (Describe { service = mini.service; model = mini.model })
  in
  let turned by settings =
    sent_for settings (Models_choice.turn_images settings by (corrected settings))
  in
  Alcotest.check changes "elsewhere nobody has to know it" [ mini_is () ]
    (sent_for settings (corrected settings));
  Alcotest.check changes "and whoever does can say so" [ mini_is ~images_support:true () ]
    (turned 1 settings);
  let said =
    let does_not (offer : offer) = { offer with takes_images = Some false } in
    let of_service (service : service) =
      if String.equal service.name mini.service then
        { service with offers = List.map does_not service.offers }
      else service
    in
    { settings with services = List.map of_service settings.services }
  in
  Alcotest.check changes "what was said stays" [ mini_is ~images_support:false () ]
    (sent_for said (corrected said));
  Alcotest.check changes "until somebody says the other" [ mini_is ~images_support:true () ]
    (turned 1 said);
  Alcotest.check changes "whichever way it is turned" (turned 1 said) (turned (-1) said)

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
  let warm = ("temperature", `Float 0.2) in
  let routes = ("provider-only", `List [ `String "z-ai" ]) in
  let send request (s : step) = { s with spec = { s.spec with request } } in
  let main (o : order) = String.equal o.name "main" in
  let steps = (List.find main Fixture.settings.orders).steps in
  let leaves job ~of_a_router says =
    let follows (j : job) =
      if String.equal j.name job then
        { j with steps = Followed (List.map (send [ warm; routes ]) steps) }
      else j
    in
    let settings = { Fixture.settings with jobs = List.map follows Fixture.settings.jobs } in
    let own (s : step) =
      let is_routed = String.equal s.spec.service "glm-coding" in
      (send (if is_routed then of_a_router else []) s).spec
    in
    Alcotest.check changes says
      [ Set_job_steps { job; steps = Some (List.map own steps) } ]
      (made settings (Leave_default { job; without = [] }))
  in
  leaves "workspace_memory_curator" ~of_a_router:[ routes ]
    "which providers a router may go to, and nothing of a client's";
  leaves "verifier_exact" ~of_a_router:[ warm; routes ]
    "all that an API step says, when it checks finished work"

(* A Keeper whose own order has nobody goes on to the spare one. *)
let test_an_order_that_answers_for_another () =
  let settings = Fixture.settings in
  let spare = order_named settings "spare" in
  let at_the_spare : keeper_position =
    { order = "spare"; step = 0; account = "workshop"; runtime_id = "workshop.model" }
  in
  let goes_on (k : keeper) =
    if String.equal k.name "planner" then
      { k with next = Some at_the_spare; next_after = [] }
    else k
  in
  let passed_on = { settings with keepers = List.map goes_on settings.keepers } in
  Alcotest.(check (list bool)) "a turn comes to it only then" [ false; true ]
    (List.map (fun settings -> Models_rows.is_awaited settings "spare") [ settings; passed_on ]);
  Alcotest.(check (option string)) "and the account of that turn answers in it" (Some "workshop")
    (Option.map
       (fun (p : position) -> p.account)
       (Models_rows.answers_in passed_on spare));
  let planner = List.find (fun (k : keeper) -> String.equal k.name "planner") in
  let comes_to outlook settings (keeper : keeper) =
    Models_walk.outlook settings keeper = outlook
  in
  let last = planner passed_on.keepers in
  Alcotest.(check bool) "somebody is ready" true
    (comes_to Answers settings (planner settings.keepers));
  Alcotest.(check bool) "its last call failed and nobody is left after it" true
    (comes_to Retried passed_on last);
  Alcotest.(check bool) "it calls nobody" true
    (comes_to Stuck passed_on { last with next = None })

(* Of the line on top, about an order nobody is on, which is neither the default nor the
   spare one, and which gets the turns of the others all the same. *)
let test_an_order_that_only_others_come_to_is_told () =
  let settings = Fixture.settings in
  let main = order_named settings "main" in
  match main.answers_now with
  | None -> Alcotest.fail "a later model answers in the fixture's order"
  | Some { step; account; runtime_id } ->
      let comes (k : keeper) =
        let next : keeper_position option =
          Some { order = "main"; step; account; runtime_id }
        in
        { k with order = Some "spare"; follows_default = false; next; next_after = [] }
      in
      let keepers = List.map comes settings.keepers in
      let direct = { main with name = "spare" } in
      (* Named, and before any other one. *)
      let named (o : order) view =
        let prefix = (Models_words.quoted (Masc_tui_core.Say.literal o.name)).ko in
        Models_headline.everybody view
        |> List.exists (fun (line : Models_sentence.t) ->
               String.starts_with ~prefix line.says.ko)
      in
      let by_the_first = { main with answers_now = Some { step = 0; account; runtime_id } } in
      let view =
        { settings with orders = [ main; direct ]; keepers; default_order = None; spare_order = None }
      in
      Alcotest.(check bool) "a turn arriving from another order is named" true
        (named main { view with orders = [ main; order_named settings "spare" ] });
      Alcotest.(check bool) "the first step can answer again" false
        (named main { view with orders = [ by_the_first; direct ] });
      let check_first label view (first : order) (last : order) =
        Alcotest.(check (list string)) label [ first.name; last.name ]
          (List.map (fun (o : order) -> o.name) (Models_rows.in_shown_order view));
        Alcotest.(check bool) label true (named first view);
        Alcotest.(check bool) label false (named last view)
      in
      check_first "file order wins over direct assignment" view main direct;
      check_first "reversing the file changes the headline"
        { view with orders = [ direct; main ] } direct main;
      check_first "default first" { view with default_order = Some direct.name } direct main;
      check_first "spare last" { view with spare_order = Some main.name } direct main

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
          Alcotest.test_case "steps made one" `Quick
            test_steps_that_come_to_be_the_same_are_counted;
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
            test_everybody_goes_by_the_first_order;
          Alcotest.test_case "all of them" `Quick test_an_order_everybody_uses;
          Alcotest.test_case "of a removed order" `Quick
            test_the_users_of_a_removed_order_move_first;
          Alcotest.test_case "that are patches" `Quick test_an_order_a_patch_calls_is_used;
          Alcotest.test_case "that are none" `Quick test_the_orders_nobody_uses_go_together;
          Alcotest.test_case "on the spare order" `Quick
            test_an_order_that_answers_for_another;
          Alcotest.test_case "that only others come to" `Quick
            test_an_order_that_only_others_come_to_is_told;
        ] );
      ( "what a step says",
        [
          Alcotest.test_case "its account" `Quick test_the_account_a_step_names_stays;
          Alcotest.test_case "an effort nobody lists" `Quick
            test_an_effort_nobody_lists_stays;
          Alcotest.test_case "a model off the list" `Quick
            test_a_model_off_the_list_is_not_replaced_by_another;
          Alcotest.test_case "current API step keeps its model" `Quick
            test_existing_api_step_preserves_unknown_capabilities;
          Alcotest.test_case "catalogue tools and listed window" `Quick
            test_catalogue_tools_and_listed_window;
          Alcotest.test_case "a service that is gone" `Quick
            test_a_service_that_is_gone_chooses_nothing;
        ] );
      ( "a number",
        [
          Alcotest.test_case "as it is written" `Quick
            test_a_number_is_read_as_it_is_written;
          Alcotest.test_case "nobody touched" `Quick
            test_a_number_nobody_touched_is_not_saved;
        ] );
      ( "in one request",
        [
          Alcotest.test_case "the order of a service" `Quick
            test_a_service_without_an_order_gets_one;
          Alcotest.test_case "a model nobody knows" `Quick
            test_a_model_nobody_knows_is_described_with_the_step;
          Alcotest.test_case "its size, typed after the name" `Quick
            test_a_size_typed_after_the_name_is_not_asked_for;
          Alcotest.test_case "the tools of one for a job" `Quick
            test_a_job_asks_whether_the_model_takes_tools;
          Alcotest.test_case "an effort nobody knows of" `Quick
            test_an_effort_nobody_knows_of_is_written_down;
          Alcotest.test_case "local declarations remain editable" `Quick test_local_allowance_on_reopen;
          Alcotest.test_case "a refused step as it stands" `Quick
            test_a_refused_step_is_corrected_as_it_stands;
          Alcotest.test_case "the efforts of an unknown model" `Quick
            test_a_service_says_what_an_unknown_model_takes;
          Alcotest.test_case "whether it reads images" `Quick
            test_whether_a_model_reads_images;
        ] );
      ( "an internal job",
        [
          Alcotest.test_case "of its own and back" `Quick
            test_a_job_leaves_the_default_order_with_its_steps;
          Alcotest.test_case "of what is sent along" `Quick
            test_a_job_takes_over_only_what_it_can_send;
        ] );
    ]
