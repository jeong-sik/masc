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
  [ { M.id = "claude-opus-5-5"; max_context = 1_000_000; supports_image_input = Some true }
  ; { M.id = "claude-sonnet-5-5"; max_context = 1_000_000; supports_image_input = None }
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

let () =
  Alcotest.run "runtime_account_addition"
    [ ( "add"
      , [ Alcotest.test_case "the account runs the models chosen" `Quick
            test_the_account_runs_the_models_chosen
        ; Alcotest.test_case "a declared home is refused" `Quick test_a_declared_home_is_refused
        ; Alcotest.test_case "a removed account is added again" `Quick
            test_a_removed_account_is_added_again
        ; Alcotest.test_case "a model table written by hand is named" `Quick
            test_a_model_table_written_by_hand_is_named
        ; Alcotest.test_case "a selection outside the catalog is refused" `Quick
            test_a_selection_outside_the_catalog_is_refused
        ] )
    ]
