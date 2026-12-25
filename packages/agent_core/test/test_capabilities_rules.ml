open Agent_core_test_deps
open Llm_provider
open Capabilities

let catalog contents =
  match Model_catalog.of_toml_string ~source:"capabilities fixture" contents with
  | Ok catalog -> catalog
  | Error _ -> failwith "the fixture catalog was refused"
;;

(* [f] sees only these rows; the shipped list is back afterwards. *)
let with_rows contents f =
  Catalog_snapshot.publish (admit_catalogs ~models:(Some (catalog contents)));
  Fun.protect ~finally:Catalog_snapshot.reset f
;;

let derived fields =
  match
    Model_catalog.model_entries
      (catalog
         ("[[models]]\nmodel_id = \"tool-choice\"\nbase = \"openai_chat\"\nsupports_tools = true\n"
          ^ fields))
  with
  | [ entry ] -> apply_catalog_entry ~provider_entry:None ~wire:None entry
  | [] | _ :: _ :: _ -> failwith "one row was declared"
;;

let named_tool_choice =
  [ holds "a row that is silent on named choice keeps its base's answer" (fun () ->
      let row = derived "supports_tool_choice = true\n" in
      let base = Capability_profile.capabilities_of_preset Capability_preset.Openai_chat in
      row.supports_tool_choice
      && row.supports_named_tool_choice = base.supports_named_tool_choice)
  ; holds "a row that declares named choice has it" (fun () ->
      (derived "supports_tool_choice = true\nsupports_named_tool_choice = true\n")
        .supports_named_tool_choice)
  ; holds "named choice needs tool choice" (fun () ->
      not
        (derived "supports_tool_choice = false\nsupports_named_tool_choice = true\n")
          .supports_named_tool_choice)
  ]
;;

let anthropic_policy model_id =
  anthropic_thinking_control_for_provider_model_id
    ~provider:(Model_catalog.Anonymous_wire Provider_kind.Anthropic)
    ~model_id
;;

let lookup =
  [ holds "an undeclared variant does not inherit a row" (fun () ->
      with_rows "[[models]]\nmodel_id = \"declared\"\nbase = \"openai_chat\"\n" (fun () ->
        Option.is_some (for_model_id "declared")
        && List.for_all
             (fun name -> Option.is_none (for_model_id name))
             [ "declared.undeclared"; "undeclared-provider/declared"; "decl" ]))
  ; holds "a thinking policy is read from the model's row" (fun () ->
      with_rows
        "[[models]]\nmodel_id = \"declared\"\nanthropic_thinking_control = \"adaptive_default\"\n"
        (fun () ->
           anthropic_policy "declared" = Some Anthropic_adaptive_default))
  ; holds "a provider's own row is seen only through that provider" (fun () ->
      with_rows
        "[[models]]\nmodel_id = \"scoped\"\nprovider_name = \"deepseek-anthropic\"\nanthropic_thinking_control = \"always_adaptive\"\n"
        (fun () ->
           anthropic_thinking_control_for_provider_model_id
             ~provider:(Model_catalog.Declared_provider "deepseek-anthropic")
             ~model_id:"scoped"
           = Some Anthropic_always_adaptive
           && Option.is_none (anthropic_policy "scoped")))
  ]
;;

let suites = [ "named tool choice", named_tool_choice; "model row lookup", lookup ]
