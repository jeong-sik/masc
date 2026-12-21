(* Adding an account the operator signed in to: the rows declare the account
   home with the models chosen, read back as one provider with a runtime for
   each model, and leave every line the operator wrote as it was. *)

module A = Runtime_account_addition
module M = Runtime_client_models

let existing =
  {|# operator note kept verbatim
[providers.codex_acct1]
display-name = "Codex · account1"
protocol = "codex-app-server"
command = "codex"
account-home = "/srv/accounts/codex-1"

[models."gpt-5.6"]
api-name = "gpt-5.6"
max-context = 272000
tools-support = true

[codex_acct1."gpt-5.6"]
wizard-default = true
|}

let catalog =
  [ { M.id = "claude-opus-5-5"
    ; api_name = "claude-opus-5-5"
    ; reasoning_effort = None
    ; max_context = 1_000_000
    ; supports_image_input = Some true
    }
  ; { M.id = "claude-sonnet-5-5"
    ; api_name = "claude-sonnet-5-5"
    ; reasoning_effort = None
    ; max_context = 1_000_000
    ; supports_image_input = None
    }
  ]

let new_home = "/srv/accounts/claude-new"

let addition ?(account_home = new_home) ?(client = M.Claude_code) models =
  A.make ~client ~account_home ~catalog models

let parsed text =
  match Runtime_toml.parse_string text with
  | Ok config -> config
  | Error errors ->
    Alcotest.failf "the text does not parse: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))

let added_text addition text =
  match A.append addition text with
  | Ok text -> text
  | Error error -> Alcotest.fail (A.error_message error)

let test_the_account_runs_the_models_chosen () =
  let addition = match addition [ "claude-sonnet-5-5"; "claude-opus-5-5" ] with
    | Ok addition -> addition
    | Error error -> Alcotest.fail (A.error_message error) in
  let text = added_text addition existing in
  Alcotest.(check bool) "the operator's lines stay first, as written" true
    (String.starts_with ~prefix:existing text);
  let config = parsed text in
  let provider_id = A.provider_id addition in
  let provider = List.find (fun (p : Runtime_schema.provider) -> String.equal p.id provider_id)
      config.providers in
  Alcotest.(check (option string)) "the provider signs in at the new home" (Some new_home)
    provider.account_home;
  let bindings = List.filter (fun (b : Runtime_schema.binding) -> String.equal b.provider_id provider_id)
      config.bindings in
  Alcotest.(check (list string)) "one runtime for each model, in the order chosen"
    (A.runtime_ids addition)
    (List.map (fun (b : Runtime_schema.binding) -> b.provider_id ^ "." ^ b.model_id) bindings);
  Alcotest.(check (list bool)) "the first model is the provider's wizard default"
    [ true; false ] (List.map (fun (b : Runtime_schema.binding) -> b.wizard_default) bindings);
  Alcotest.(check (option string)) "the default runtime is not changed"
    (parsed existing).default_runtime_id config.default_runtime_id;
  Alcotest.(check int) "the other provider's runtimes are still there" 1
    (List.length (List.filter (fun (b : Runtime_schema.binding) -> String.equal b.provider_id "codex_acct1")
       config.bindings))

let test_a_declared_home_is_refused () =
  let first = match addition [ "claude-opus-5-5" ] with
    | Ok addition -> addition
    | Error error -> Alcotest.fail (A.error_message error) in
  let once = added_text first existing in
  let refused = function
    | Error (A.Already_declared id) -> "already " ^ id
    | Error error -> "other: " ^ A.error_message error
    | Ok (_ : string) -> "appended" in
  Alcotest.(check string) "the same account twice" ("already " ^ A.provider_id first)
    (refused (A.append first once));
  let codex = match addition ~client:M.Codex ~account_home:"/srv/accounts/codex-1"
                      [ "claude-opus-5-5" ] with
    | Ok addition -> addition
    | Error error -> Alcotest.fail (A.error_message error) in
  Alcotest.(check string) "a home another provider declares" "already codex_acct1"
    (refused (A.append codex existing))

(* Removing an account takes the model tables only it names, while its home
   stays on disk, so the same home can be added again. *)
let test_a_removed_account_is_added_again () =
  let addition = match addition [ "claude-opus-5-5" ] with
    | Ok addition -> addition
    | Error error -> Alcotest.fail (A.error_message error) in
  let removed = match Runtime_account_removal.remove (added_text addition existing)
                        ~id:(A.provider_id addition) with
    | Ok removed -> removed.text
    | Error error -> Alcotest.fail (Runtime_account_removal.error_message error) in
  let again = added_text addition removed in
  Alcotest.(check (list string)) "the account runs its model again" (A.runtime_ids addition)
    (List.filter_map
       (fun (b : Runtime_schema.binding) ->
          if String.equal b.provider_id (A.provider_id addition)
          then Some (b.provider_id ^ "." ^ b.model_id)
          else None)
       (parsed again).bindings)

(* A model table the operator wrote by hand under the account's model key is
   named rather than written twice. *)
let test_a_model_table_written_by_hand_is_named () =
  let addition = match addition [ "claude-opus-5-5" ] with
    | Ok addition -> addition
    | Error error -> Alcotest.fail (A.error_message error) in
  let provider_id = A.provider_id addition in
  let model_key = match A.runtime_ids addition with
    | [ runtime_id ] ->
      let skip = String.length provider_id + 1 in
      String.sub runtime_id skip (String.length runtime_id - skip)
    | runtime_ids -> Alcotest.failf "%d runtimes for one model" (List.length runtime_ids) in
  let by_hand =
    existing ^ "\n[models.\"" ^ model_key
    ^ "\"]\napi-name = \"claude-opus-5-5\"\nmax-context = 1000000\ntools-support = true\n" in
  let outcome = match A.append addition by_hand with
    | Error (A.Model_declared key) -> "model declared " ^ key
    | Error error -> "other: " ^ A.error_message error
    | Ok (_ : string) -> "appended" in
  Alcotest.(check string) "the model table refuses, and nothing is written"
    ("model declared " ^ model_key) outcome

let test_a_selection_outside_the_catalog_is_refused () =
  let refusal = function
    | Ok (_ : A.t) -> "made"
    | Error A.No_models -> "no models"
    | Error (A.Repeated_model id) -> "repeated " ^ id
    | Error (A.Unknown_model id) -> "unknown " ^ id
    | Error (A.Invalid_selection _) -> "invalid"
    | Error (A.Unparsable_configuration _) -> "unparsable"
    | Error (A.Already_declared _) -> "declared"
    | Error (A.Model_declared _) -> "model declared" in
  Alcotest.(check string) "no model" "no models" (refusal (addition []));
  Alcotest.(check string) "a model twice" "repeated claude-opus-5-5"
    (refusal (addition [ "claude-opus-5-5"; "claude-opus-5-5" ]));
  Alcotest.(check string) "a model the catalog does not suggest" "unknown gpt-5.6"
    (refusal (addition [ "gpt-5.6" ]));
  Alcotest.(check string) "a home that is not absolute" "invalid"
    (refusal (addition ~account_home:"accounts/claude" [ "claude-opus-5-5" ]))

let test_codex_catalog_offers_only_6_2_sol_and_6_3_astra_low_medium_high () =
  let codex_catalog =
    match Llm_provider.Model_catalog.load_default () with
    | Ok catalog -> M.models M.Codex catalog
    | Error detail -> Alcotest.fail detail
  in
  Alcotest.(check (list string)) "codex offers only 6.2-sol and 6.3-astra low/medium/high"
    [ "gpt-6.2-sol"; "gpt-6.3-astra-low"; "gpt-6.3-astra-medium"; "gpt-6.3-astra-high" ]
    (List.map (fun (model : M.model) -> model.id) codex_catalog);
  let addition =
    match
      A.make ~client:M.Codex ~account_home:"/srv/accounts/codex-new" ~catalog:codex_catalog
        [ "gpt-6.2-sol"; "gpt-6.3-astra-low"; "gpt-6.3-astra-medium"; "gpt-6.3-astra-high" ]
    with
    | Ok addition -> addition
    | Error error -> Alcotest.fail (A.error_message error)
  in
  let config = parsed (added_text addition existing) in
  let provider_id = A.provider_id addition in
  let bindings =
    List.filter (fun (b : Runtime_schema.binding) -> String.equal b.provider_id provider_id)
      config.bindings
  in
  let resolved =
    List.map (fun (b : Runtime_schema.binding) ->
      let model =
        List.find (fun (m : Runtime_schema.model_spec) -> String.equal m.id b.model_id)
          config.models
      in
      model.api_name, model.reasoning_effort)
      bindings
  in
  Alcotest.(check (list (pair string (option string))))
    "each profile keeps the raw api-name and requested effort"
    [ "gpt-6.2-sol", None
    ; "gpt-6.3-astra", Some "low"
    ; "gpt-6.3-astra", Some "medium"
    ; "gpt-6.3-astra", Some "high"
    ]
    (List.map (fun (api_name, effort) ->
       api_name, Option.map Llm_provider.Reasoning_effort.to_string effort) resolved)

let test_conflicting_suggested_client_efforts_drop_the_row () =
  let raw =
    {|[[models]]
model_id = "claude-opus-5-5"
provider_name = "p1"
suggested_clients = ["claude_code"]
max_context_tokens = 200000

[[models]]
model_id = "claude-sonnet-5-5"
provider_name = "p1"
suggested_clients = ["claude_code"]
suggested_client_efforts = ["low"]
max_context_tokens = 200000

[[models]]
model_id = "claude-sonnet-5-5"
provider_name = "p2"
suggested_clients = ["claude_code"]
suggested_client_efforts = ["high"]
max_context_tokens = 200000
|}
  in
  let catalog =
    match Llm_provider.Model_catalog.of_toml_string ~source:"conflicting client efforts" raw with
    | Ok catalog -> M.models M.Claude_code catalog
    | Error detail -> Alcotest.fail detail
  in
  Alcotest.(check (list string))
    "a model whose rows disagree on suggested_client_efforts is omitted"
    [ "claude-opus-5-5" ]
    (List.map (fun (model : M.model) -> model.id) catalog)

let test_ambiguous_selection_id_is_refused () =
  let choice = List.hd catalog in
  let variant = {choice with api_name="different"; reasoning_effort=Some High} in
  List.iter (fun rows ->
    match A.make ~client:M.Claude_code ~account_home:new_home ~catalog:rows [choice.id] with
    | Error (A.Invalid_selection _) -> ()
    | Ok _ | Error _ -> Alcotest.fail "two model identities cannot share a selection ID")
    [[choice; variant]; [variant; choice]]
;;

let test_exact_aliases_and_direct_surface () =
  let catalog = Llm_provider.Model_catalog.of_toml_string ~source:"client declarations" {|
[[providers]]
id = "direct"
kind = "openai_compat"
base_url = "https://direct.invalid/v1"
request_path = "/responses"
auth = "api-key"
capabilities_base = "openai_chat"

[[models]]
model_id = "alpha"
suggested_clients = ["codex"]
max_context_tokens = 8192
supports_image_input = true

[[models]]
model_id = "beta"
suggested_clients = ["codex"]
supported_models = ["ALPHA", "gamma"]
max_context_tokens = 8192
supports_image_input = false

[[models]]
model_id = "gamma"
suggested_clients = ["codex"]
max_context_tokens = 16384

[[models]]
model_id = "direct-only"
provider_name = "direct"
suggested_clients = ["codex"]
max_context_tokens = 65536
|} |> Result.get_ok in
  let declarations =
    Llm_provider.Catalog_snapshot.of_catalogs ~models:(Some catalog) ~providers:None
    |> Result.get_ok
  in
  let rows = M.models_for_snapshot M.Codex declarations |> Result.get_ok in
  Alcotest.(check (list (pair string (option bool))))
    "aliases count as evidence, conflicting contexts are omitted, conflicting image support is unknown"
    [ "alpha", None; "beta", Some false ]
    (List.map (fun (row : M.model) -> row.api_name, row.supports_image_input) rows);
  let context ?provider id = M.context_in_snapshot ~client:M.Codex ?provider declarations id in
  Alcotest.(check (option int)) "exact alias agreement" (Some 8192) (context "ALPHA");
  Alcotest.(check (option int)) "conflicting alias" None (context "gamma");
  Alcotest.(check (option int)) "direct-only model is unavailable to native Codex"
    None (context "direct-only");
  Alcotest.(check (option int)) "explicit direct surface retains its declaration"
    (Some 65536) (context ~provider:"direct" "direct-only");
  Alcotest.(check (option int)) "direct surface cannot claim an undeclared bare model"
    None (context ~provider:"direct" "alpha")
;;

let test_two_accounts_share_one_model_table () =
  let first = match addition ~account_home:"/srv/accounts/claude-a" [ "claude-opus-5-5" ] with
    | Ok addition -> addition
    | Error error -> Alcotest.fail (A.error_message error) in
  let second = match addition ~account_home:"/srv/accounts/claude-b" [ "claude-opus-5-5" ] with
    | Ok addition -> addition
    | Error error -> Alcotest.fail (A.error_message error) in
  let after_first = added_text first existing in
  let after_second = added_text second after_first in
  let config = parsed after_second in
  let opus_models =
    List.filter (fun (m : Runtime_schema.model_spec) -> String.equal m.api_name "claude-opus-5-5")
      config.models
  in
  Alcotest.(check int) "two accounts share exactly one model table" 1 (List.length opus_models);
  let opus_id = (List.hd opus_models).id in
  let opus_bindings =
    List.filter (fun (b : Runtime_schema.binding) -> String.equal b.model_id opus_id)
      config.bindings
  in
  Alcotest.(check int) "both accounts bind the shared model" 2 (List.length opus_bindings);
  (* Removing the first account preserves the shared model for the second account. *)
  let removed =
    match Runtime_account_removal.remove after_second ~id:(A.provider_id first) with
    | Ok removed -> removed.text
    | Error error -> Alcotest.fail (Runtime_account_removal.error_message error)
  in
  let after_remove = parsed removed in
  Alcotest.(check bool) "shared model survives removing one account" true
    (List.exists (fun (m : Runtime_schema.model_spec) -> String.equal m.id opus_id)
       after_remove.models)
;;

let () =
  Alcotest.run "runtime_account_addition"
    [ ( "add"
      , [ Alcotest.test_case "a selection id cannot choose between two model identities" `Quick
            test_ambiguous_selection_id_is_refused
        ; Alcotest.test_case "exact model aliases and direct provider permissions" `Quick
            test_exact_aliases_and_direct_surface
        ; Alcotest.test_case "the account runs the models chosen" `Quick
            test_the_account_runs_the_models_chosen
        ; Alcotest.test_case "two accounts share one model table" `Quick
            test_two_accounts_share_one_model_table
        ; Alcotest.test_case "a declared home is refused" `Quick test_a_declared_home_is_refused
        ; Alcotest.test_case "a removed account is added again" `Quick
            test_a_removed_account_is_added_again
        ; Alcotest.test_case "a model table written by hand is named" `Quick
            test_a_model_table_written_by_hand_is_named
        ; Alcotest.test_case "a selection outside the catalog is refused" `Quick
            test_a_selection_outside_the_catalog_is_refused
        ; Alcotest.test_case "codex catalog offers only 6.2-sol and 6.3-astra low/medium/high" `Quick
            test_codex_catalog_offers_only_6_2_sol_and_6_3_astra_low_medium_high
        ; Alcotest.test_case "conflicting suggested_client_efforts drop the row" `Quick
            test_conflicting_suggested_client_efforts_drop_the_row
        ] )
    ]
