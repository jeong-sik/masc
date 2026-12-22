(* Removing a sign-in the operator no longer wants: the provider and its
   binding tables go, everything that routed to its runtimes stops naming
   them, and every other line stays as the operator wrote it. *)

module R = Runtime_account_removal
module S = Runtime_schema

let fixture =
  {|# operator note kept verbatim
[runtime]
default = "codex_subscription.gpt-5.6"

[runtime.media]
vision_reader = "codex_acct1.gpt-5.6"
image_generator = "codex_subscription.gpt-5.6"

[runtime.lanes.coding]
candidates = ["codex_acct1.gpt-5.6", "codex_subscription.gpt-5.6"]

[runtime.exact_output_lanes.verifier_exact]
slots = ["codex_subscription.gpt-5.6", "codex_acct1.gpt-5.6"]

[runtime.assignments]
tester = "codex_acct1.gpt-5.6"
other = "codex_subscription.gpt-5.6"
by_lane = "coding"

[providers.codex_subscription]
display-name = "Codex"
protocol = "codex-app-server"
command = "codex"

# the account the review team signs in with
[providers.codex_acct1]
display-name = "Codex · account1"
protocol = "codex-app-server"
command = "codex"
account-home = "/home/op/.codex-account1"

[providers.ollama]
display-name = "Local Ollama"
protocol = "ollama-http"
endpoint = "http://localhost:11434"

[models."gpt-5.6"]
api-name = "gpt-5.6"
max-context = 272000
tools-support = true

[models.flash]
api-name = "gemini-3.7-flash-high"
max-context = 1000000
tools-support = true

[models.local-model]
api-name = "local"
max-context = 32000
tools-support = true

[codex_subscription."gpt-5.6"]
max-concurrent = 2

[codex_acct1."gpt-5.6"]
max-concurrent = 1

[ollama.local-model]
|}

let replace ~sub ~by text =
  match Str.search_forward (Str.regexp_string sub) text 0 with
  | exception Not_found -> Alcotest.failf "the fixture has no %S" sub
  | at -> String.sub text 0 at ^ by ^ String.sub text (at + String.length sub) (String.length text - at - String.length sub)

let contains ~sub text =
  match Str.search_forward (Str.regexp_string sub) text 0 with
  | exception Not_found -> false
  | _ -> true

let shared_model_declarations =
  {|[models."gpt-5.6-high"]
api-name = "gpt-5.6"
max-context = 272000
tools-support = true
reasoning-effort = "high"

[model_sets.codex]
models = ["gpt-5.6", "gpt-5.6-high"]
|}

let shared_fixture =
  fixture
  |> replace ~sub:"[providers.codex_subscription]\n"
       ~by:"[providers.codex_subscription]\nmodel-set = \"codex\"\n"
  |> replace ~sub:"[providers.codex_acct1]\n"
       ~by:"[providers.codex_acct1]\nmodel-set = \"codex\"\n"
  |> replace ~sub:"[codex_subscription.\"gpt-5.6\"]\nmax-concurrent = 2\n" ~by:""
  |> replace ~sub:"[codex_acct1.\"gpt-5.6\"]\nmax-concurrent = 1\n" ~by:""
  |> fun text ->
  text ^ "\n" ^ shared_model_declarations
  ^ {|
[runtime.lanes.high]
candidates = ["codex_acct1.gpt-5.6-high", "codex_subscription.gpt-5.6-high"]
|}

let show_change = function
  | R.Table path -> "table " ^ path
  | R.Lane_candidate { lane; runtime } -> Printf.sprintf "lane %s: %s" lane runtime
  | R.Exact_lane_slot { lane; runtime } -> Printf.sprintf "exact lane %s: %s" lane runtime
  | R.Media_override { key; runtime } -> Printf.sprintf "media %s: %s" key runtime
  | R.Assignment { keeper; runtime } -> Printf.sprintf "keeper %s: %s" keeper runtime

let removed ?(text = fixture) id =
  match R.remove text ~id with
  | Ok removed -> removed
  | Error e -> Alcotest.failf "%s was not removed: %s" id (R.error_message e)

let refused ?(text = fixture) id =
  match R.remove text ~id with
  | Ok { R.changes; _ } ->
    Alcotest.failf "%s was removed: %s" id (String.concat ", " (List.map show_change changes))
  | Error e -> e

let loaded text =
  match Runtime_toml.parse_string text with
  | Ok config -> config
  | Error _ -> Alcotest.fail "the text without the account does not load"

let lane config id =
  match List.find_opt (fun (lane : S.lane_decl) -> lane.id = id) config.S.lane_decls with
  | Some lane -> S.lane_runtime_ids lane
  | None -> Alcotest.failf "lane %s is gone" id

let test_the_account_and_what_routes_to_it_go () =
  let { R.text; changes; login_store } = removed "codex_acct1" in
  Alcotest.(check (list string)) "what changed, in order"
    [ "table providers.codex_acct1"
    ; "table codex_acct1.\"gpt-5.6\""
    ; "lane coding: codex_acct1.gpt-5.6"
    ; "exact lane verifier_exact: codex_acct1.gpt-5.6"
    ; "media vision_reader: codex_acct1.gpt-5.6"
    ; "keeper tester: codex_acct1.gpt-5.6"
    ]
    (List.map show_change changes);
  Alcotest.(check (option string)) "the login store is reported, not removed"
    (Some "/home/op/.codex-account1") login_store;
  let config = loaded text in
  Alcotest.(check bool) "the provider is gone" false
    (List.exists (fun (p : S.provider) -> p.id = "codex_acct1") config.providers);
  Alcotest.(check bool) "its binding is gone" false
    (List.exists (fun (b : S.binding) -> b.provider_id = "codex_acct1") config.bindings);
  Alcotest.(check (list string)) "the lane keeps its other candidate"
    [ "codex_subscription.gpt-5.6" ] (lane config "coding");
  (match config.exact_output_lane_decls with
   | [ verifier ] ->
     Alcotest.(check (list string)) "the exact lane keeps its other slot"
       [ "codex_subscription.gpt-5.6" ] verifier.slot_ids
   | lanes -> Alcotest.failf "%d exact lanes" (List.length lanes));
  Alcotest.(check (option string)) "the vision_reader override was cleared"
    None config.media.vision_reader;
  Alcotest.(check (option string)) "the other media override stays"
    (Some "codex_subscription.gpt-5.6") config.media.image_generator;
  Alcotest.(check (list (pair string string))) "the other assignments stay"
    [ "other", "codex_subscription.gpt-5.6"; "by_lane", "coding" ]
    config.keeper_assignments;
  List.iter
    (fun line ->
      Alcotest.(check bool) ("kept verbatim: " ^ line) true (contains ~sub:line text))
    [ "# operator note kept verbatim"
    ; "[providers.codex_subscription]\ndisplay-name = \"Codex\""
    ; "[codex_subscription.\"gpt-5.6\"]\nmax-concurrent = 2"
    ; "by_lane = \"coding\""
    ]

let test_accounts_using_a_shared_model_set_are_removed () =
  List.iter
    (fun (layout, source, expected_tables) ->
      let before = loaded source in
      let { R.text; changes; _ } = removed ~text:source "codex_acct1" in
      let after = loaded text in
      Alcotest.(check (list string)) (layout ^ ": only source tables removed")
        expected_tables
        (List.filter_map
           (function R.Table path -> Some path | _ -> None)
           changes);
      Alcotest.(check bool) (layout ^ ": account bindings gone") false
        (List.exists (fun (b : S.binding) -> b.provider_id = "codex_acct1") after.bindings);
      Alcotest.(check (list string)) (layout ^ ": generated routes removed")
        [ "codex_subscription.gpt-5.6-high" ] (lane after "high");
      Alcotest.(check bool) (layout ^ ": shared model specifications unchanged") true
        (before.models = after.models);
      Alcotest.(check bool) (layout ^ ": shared model declarations kept verbatim") true
        (contains ~sub:shared_model_declarations text);
      Alcotest.(check bool) (layout ^ ": other provider bindings unchanged") true
        (List.filter (fun (b : S.binding) -> b.provider_id <> "codex_acct1") before.bindings
         = after.bindings))
    [ "generated bindings", shared_fixture, [ "providers.codex_acct1" ]
    ; ( "generated bindings with an explicit override"
      , shared_fixture ^ "\n[codex_acct1.\"gpt-5.6\"]\nmax-concurrent = 1\n"
      , [ "providers.codex_acct1"; "codex_acct1.\"gpt-5.6\"" ] )
    ]

(* The wizard writes each account a model table keyed by its provider, so
   such a table goes with the account. A table another provider binds or a
   model set lists stays; one table with efforts declares an id per effort. *)
let own_models_fixture =
  fixture
  ^ {|
[providers.codex_acct2]
display-name = "Codex · account2"
protocol = "codex-app-server"
command = "codex"
account-home = "/home/op/.codex-account2"

[models."gpt-6_acct2"]
api-name = "gpt-6"
max-context = 272000
tools-support = true

[models."gpt-6_acct2".capabilities]
reasoning-streaming-format = "none"

[models.tiered]
api-name = "gpt-6"
max-context = 272000
tools-support = true
efforts = ["low", "high"]

[models.listed]
api-name = "gpt-6"
max-context = 272000
tools-support = true

[model_sets.spare]
models = ["listed"]

[codex_acct2."gpt-6_acct2"]
wizard-default = true

[codex_acct2.tiered-high]

[codex_acct2."gpt-5.6"]

[codex_acct2.listed]
|}

let test_the_models_only_the_account_names_go_with_it () =
  let before = loaded own_models_fixture in
  let { R.text; changes; _ } = removed ~text:own_models_fixture "codex_acct2" in
  Alcotest.(check (list string)) "the tables removed, in order"
    [ "table providers.codex_acct2"
    ; "table codex_acct2.gpt-6_acct2"
    ; "table codex_acct2.tiered-high"
    ; "table codex_acct2.\"gpt-5.6\""
    ; "table codex_acct2.listed"
    ; "table models.gpt-6_acct2"
    ; "table models.tiered"
    ]
    (List.map show_change changes);
  let model_ids (config : S.config) =
    List.sort compare (List.map (fun (spec : S.model_spec) -> spec.id) config.models)
  in
  Alcotest.(check (list string)) "the models others name stay"
    (List.filter
       (fun id -> not (List.mem id [ "gpt-6_acct2"; "tiered-low"; "tiered-high" ]))
       (model_ids before))
    (model_ids (loaded text));
  Alcotest.(check bool) "the capabilities went with their model" false
    (contains ~sub:"gpt-6_acct2\".capabilities" text);
  Alcotest.(check bool) "the model set still lists its model" true
    (contains ~sub:"[model_sets.spare]\nmodels = [\"listed\"]" text)

let test_remove_an_account_sharing_an_api_name_with_acp () =
  let before =
    fixture ^ {|
[models.private]
api-name = "shared-api"
max-context = 32000
[codex_acct1.private]
[providers.agy]
protocol = "acp"
driver = "antigravity"
command = "agy"
[models.alternate]
api-name = "shared-api"
max-context = 64000
[agy.alternate]
antigravity-quota-pool = "3p"
|}
  in
  let { R.text; _ } = removed ~text:before "codex_acct1" in
  let after = loaded text in
  Alcotest.(check bool) "retired the private model" true (S.model_of_id after "private" = None);
  let kept = List.find (fun (b : S.binding) -> b.provider_id = "agy") after.bindings in
  Alcotest.(check bool) "preserved the same-name ACP pool" true
    (kept.antigravity_quota_pool = Some Third_party)

let test_disabled_exact_lane_can_lose_last_account () =
    let source = fixture
      ^ "\n[runtime.exact_output_lanes.librarian_exact]\nenabled = false\nslots = [\"codex_acct1.gpt-5.6\"]\n" in
    let result = removed ~text:source "codex_acct1" in
    let config = loaded result.text in
    Alcotest.(check bool) "account provider removed" false
      (List.exists (fun (p : S.provider) -> p.id="codex_acct1") config.providers);
    let lane = List.find (fun (lane : S.exact_output_lane_decl) -> (Runtime_schema.exact_lane_key lane.owner)="librarian_exact") config.exact_output_lane_decls in
    Alcotest.(check bool) "optional lane remains explicitly off" false lane.enabled;
    Alcotest.(check (list string)) "every slot removed" [] lane.slot_ids

(* RFC operator-quiz §4.3 K1: an add-on lane is an exact-output lane like any
   other, so removing an account takes its slots out of the add-on table. *)
let test_an_addon_exact_lane_loses_the_account () =
  let source = fixture
    ^ "\n[runtime.addon_exact_lanes.operator-quiz.author]\n\
       slots = [\"codex_acct1.gpt-5.6\", \"codex_subscription.gpt-5.6\"]\n" in
  let result = removed ~text:source "codex_acct1" in
  let config = loaded result.text in
  let author = List.find (fun (lane : S.exact_output_lane_decl) ->
      S.exact_lane_key lane.owner = "operator-quiz/author") config.exact_output_lane_decls in
  Alcotest.(check (list string)) "the account's slot left the add-on table"
    [ "codex_subscription.gpt-5.6" ] author.slot_ids;
  Alcotest.(check bool) "the change names the add-on lane" true
    (List.exists (function
       | R.Exact_lane_slot { lane = "operator-quiz/author"; runtime = "codex_acct1.gpt-5.6" } -> true
       | _ -> false) result.changes)

let test_what_has_no_replacement_is_refused () =
  let cases =
    [ ( "the default"
      , replace ~sub:{|default = "codex_subscription.gpt-5.6"|}
          ~by:{|default = "codex_acct1.gpt-5.6"|} fixture
      , R.Default_runtime "codex_acct1.gpt-5.6" )
    ; ( "a lane with no other candidate"
      , fixture ^ "\n[runtime.lanes.solo]\ncandidates = [\"codex_acct1.gpt-5.6\"]\n"
      , R.Lane_emptied "solo" )
    ; ( "an exact lane with no other slot"
      , fixture
        ^ "\n[runtime.exact_output_lanes.hitl_auto_judge]\nslots = [\"codex_acct1.gpt-5.6\"]\n"
      , R.Exact_lane_emptied "hitl_auto_judge" )
    ; ( "an add-on exact lane with no other slot"
      , fixture
        ^ "\n[runtime.addon_exact_lanes.operator-quiz.author]\nslots = [\"codex_acct1.gpt-5.6\"]\n"
      , R.Exact_lane_emptied "operator-quiz/author" )
    ]
  in
  List.iter
    (fun (what, text, expected) ->
      let e = refused ~text "codex_acct1" in
      Alcotest.(check string) what (R.error_message expected) (R.error_message e))
    cases

let sol = {|service = "codex", model = "gpt-6.2-sol"|}
let opus = {|service = "claude-code", model = "claude-opus-5-6"|}

let clients ~each =
  Printf.sprintf
    "[providers.claude]\nprotocol = \"claude-code\"\ncommand = \"claude\"\n%s\n\
     [providers.codex]\nprotocol = \"codex-app-server\"\ncommand = \"codex\"\n%s"
    each each

let two_clients = clients ~each:""

let listing table steps =
  Printf.sprintf "\n[%s]\nsteps = [%s]\n" table
    (String.concat ", " (List.map (Printf.sprintf "{ %s }") steps))

(* An order calls the accounts of a service without naming their runtimes, so
   an account goes unless a list of the orders still names it. *)
let test_an_order_keeps_the_accounts_it_lists () =
  let order = listing "runtime.orders.main" in
  let listed lists text =
    Alcotest.(check string) "the refusal names the lists to edit"
      (R.error_message (R.Listed_in lists))
      (R.error_message (refused ~text "codex_acct1"))
  in
  listed [ "runtime.services.codex.accounts" ]
    (fixture ^ "\n[runtime.services.codex]\naccounts = [\"codex_acct1\", \"codex_subscription\"]\n"
     ^ order [ sol ]);
  listed [ "runtime.orders.main.steps.1.accounts" ]
    (fixture ^ order [ sol ^ {|, accounts = ["codex_acct1"]|} ]);
  let config = loaded (removed ~text:(two_clients ^ order [ opus; sol ]) "claude").text in
  Alcotest.(check (list string)) "the step stays, and the next one answers"
    [ "codex.gpt-6.2-sol" ] (lane config "main");
  (match refused ~text:(two_clients ^ order [ opus ]) "claude" with
   | R.Rejected [ { path = "runtime.orders.main"; _ } ] -> ()
   | other -> Alcotest.failf "not refused at the order: %s" (R.error_message other));
  let seated = clients ~each:"max-concurrent = 1\n" ^ "\n[runtime]\ndefault = \"main\"\n" in
  let config = loaded (removed ~text:(seated ^ order [ opus; sol ]) "claude").text in
  Alcotest.(check (list (list string))) "and the jobs that follow it go on with it"
    [ [ "codex.gpt-6.2-sol" ] ]
    (List.sort_uniq compare
       (List.map (fun (lane : S.exact_output_lane_decl) -> lane.slot_ids)
          config.exact_output_lane_decls));
  let off =
    seated ^ order [ opus; sol ]
    ^ "\n[runtime.exact_output_lanes.librarian_exact]\nenabled = false\nslots = [\"codex.gpt-6.2-sol\"]\n"
  in
  let librarian =
    List.find
      (fun (lane : S.exact_output_lane_decl) -> S.exact_lane_key lane.owner = "librarian_exact")
      (loaded (removed ~text:off "codex").text).exact_output_lane_decls
  in
  Alcotest.(check bool) "one that is off loses its last runtime and stays off" false librarian.enabled

let test_a_job_and_a_seat_keep_the_accounts_they_list () =
  let librarian = "runtime.exact_output_lanes.librarian_exact" in
  let reads_images = Printf.sprintf "\n[runtime.media]\nvision_reader = { %s }\n" in
  let by_name = sol ^ {|, accounts = ["codex"]|} in
  Alcotest.(check string) "the refusal names every step to edit"
    (R.error_message
       (R.Listed_in [ librarian ^ ".steps.2.accounts"; "runtime.media.vision_reader.accounts" ]))
    (R.error_message
       (refused ~text:(two_clients ^ listing librarian [ opus; by_name ] ^ reads_images by_name)
          "codex"));
  let config = loaded (removed ~text:(two_clients ^ listing librarian [ opus; sol ]) "claude").text in
  Alcotest.(check (list (list string))) "the job goes on with its next step"
    [ [ "codex.gpt-6.2-sol" ] ]
    (List.map (fun (lane : S.exact_output_lane_decl) -> lane.slot_ids) config.exact_output_lane_decls);
  (match refused ~text:(two_clients ^ listing librarian [ opus ]) "claude" with
   | R.Exact_lane_emptied "librarian_exact" -> ()
   | other -> Alcotest.failf "not refused at the job: %s" (R.error_message other));
  let waiting = listing librarian [ {|service = "kimi", model = "k3"|} ] in
  let config = loaded (removed ~text:(two_clients ^ waiting) "claude").text in
  Alcotest.(check (list string)) "a job nobody answered already keeps no account"
    [ "codex" ]
    (List.map (fun (account : S.provider) -> account.id) config.providers);
  match refused ~text:(two_clients ^ reads_images opus) "claude" with
  | R.Rejected [ { path = "runtime.media.vision_reader"; _ } ] -> ()
  | other -> Alcotest.failf "not refused at the seat: %s" (R.error_message other)

(* A default or an assignment names a lane before a runtime, so a lane
   spelled like one of the account's runtimes is not the account's. *)
let test_a_lane_named_like_its_runtime_keeps_its_routes () =
  let text =
    replace ~sub:"by_lane = \"coding\"" ~by:"by_lane = \"coding\"\npinned = \"codex_acct1.gpt-5.6\"" fixture
    ^ "\n[runtime.lanes.\"codex_acct1.gpt-5.6\"]\ncandidates = [\"codex_subscription.gpt-5.6\"]\n"
  in
  let { R.text; changes; _ } = removed ~text "codex_acct1" in
  Alcotest.(check bool) "the assignment to the lane is not listed" false
    (List.mem "keeper pinned: codex_acct1.gpt-5.6" (List.map show_change changes));
  Alcotest.(check (option string)) "and stays" (Some "codex_acct1.gpt-5.6")
    (List.assoc_opt "pinned" (loaded text).keeper_assignments)

let test_account_removal_clears_dotted_and_inline_assignments () =
  List.iter
    (fun declaration ->
      let text =
        replace
          ~sub:{|[runtime.assignments]
tester = "codex_acct1.gpt-5.6"
other = "codex_subscription.gpt-5.6"
by_lane = "coding"
|}
          ~by:""
          (replace ~sub:"[runtime]\n" ~by:("[runtime]\n" ^ declaration) fixture)
      in
      let { R.text; _ } = removed ~text "codex_acct1" in
      let assignments = (loaded text).keeper_assignments in
      Alcotest.(check (list (pair string string))) "only the removed account's route is cleared"
        [ "by_lane", "coding"; "other", "codex_subscription.gpt-5.6" ]
        (List.sort compare assignments))
    [ {|assignments.tester = "codex_acct1.gpt-5.6"
assignments.other = "codex_subscription.gpt-5.6"
assignments.by_lane = "coding"
|}
    ; {|assignments = { tester = "codex_acct1.gpt-5.6", other = "codex_subscription.gpt-5.6", by_lane = "coding" }
|} ]
;;

let test_a_layout_the_line_editor_cannot_reach_is_refused () =
  let cases =
    [ ( "a lane written inline"
      , replace
          ~sub:{|[runtime.lanes.coding]
candidates = ["codex_acct1.gpt-5.6", "codex_subscription.gpt-5.6"]|}
          ~by:{|[runtime.lanes]
coding = { candidates = ["codex_acct1.gpt-5.6", "codex_subscription.gpt-5.6"] }|}
          fixture )
    ; ( "a provider written inline"
      , replace
          ~sub:{|[providers.codex_acct1]
display-name = "Codex · account1"
protocol = "codex-app-server"
command = "codex"
account-home = "/home/op/.codex-account1"|}
          ~by:{|[providers]
codex_acct1 = { display-name = "Codex · account1", protocol = "codex-app-server", command = "codex", account-home = "/home/op/.codex-account1" }|}
          fixture )
    ; ( "an explicit binding written inline beside generated bindings"
      , shared_fixture ^ "\n[codex_acct1]\n\"gpt-5.6\" = { max-concurrent = 1 }\n" )
    ; ( "an explicit binding written as a dotted key beside generated bindings"
      , shared_fixture ^ "\n[codex_acct1]\n\"gpt-5.6\".max-concurrent = 1\n" )
    ]
  in
  List.iter
    (fun (what, text) ->
      (match Runtime_toml.parse_string text with
       | Ok _ -> ()
       | Error _ -> Alcotest.failf "the %s fixture does not load" what);
      match refused ~text "codex_acct1" with
      | R.Unsupported_layout _ -> ()
      | e -> Alcotest.failf "%s: %s" what (R.error_message e))
    cases

let test_only_an_official_client_account_is_removed () =
  List.iter
    (fun id ->
      match refused id with
      | R.Unknown_account found -> Alcotest.(check string) "the id" id found
      | e -> Alcotest.failf "%s: %s" id (R.error_message e))
    [ "ollama"; "nobody" ]

let () =
  Alcotest.run "runtime_account_removal"
    [ ( "remove"
      , [ Alcotest.test_case "disabled exact lane can lose last account" `Quick
            test_disabled_exact_lane_can_lose_last_account
        ; Alcotest.test_case "the account and what routes to it go" `Quick
            test_the_account_and_what_routes_to_it_go
        ; Alcotest.test_case "accounts using a shared model set are removed" `Quick
            test_accounts_using_a_shared_model_set_are_removed
        ; Alcotest.test_case "the models only the account names go with it" `Quick
            test_the_models_only_the_account_names_go_with_it
        ; Alcotest.test_case "removal preserves an ACP binding with the same API name" `Quick
            test_remove_an_account_sharing_an_api_name_with_acp
        ; Alcotest.test_case "an add-on exact lane loses the account" `Quick
            test_an_addon_exact_lane_loses_the_account
        ; Alcotest.test_case "an order keeps the accounts it lists" `Quick
            test_an_order_keeps_the_accounts_it_lists
        ; Alcotest.test_case "a job and a seat keep the accounts they list" `Quick
            test_a_job_and_a_seat_keep_the_accounts_they_list
        ; Alcotest.test_case "what has no replacement is refused" `Quick
            test_what_has_no_replacement_is_refused
        ; Alcotest.test_case "a lane named like its runtime keeps its routes" `Quick
            test_a_lane_named_like_its_runtime_keeps_its_routes
        ; Alcotest.test_case "a layout the line editor cannot reach is refused" `Quick
            test_a_layout_the_line_editor_cannot_reach_is_refused
        ; Alcotest.test_case "account removal clears dotted and inline assignments" `Quick
            test_account_removal_clears_dotted_and_inline_assignments
        ; Alcotest.test_case "only an official-client account is removed" `Quick
            test_only_an_official_client_account_is_removed
        ] )
    ]
