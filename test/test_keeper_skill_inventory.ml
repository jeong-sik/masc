open Alcotest

module Inventory = Masc.Keeper_skill_inventory
module Snapshot = Skill_catalog_snapshot
module Tool_descriptor = Masc.Keeper_tool_descriptor

(* [skills_lines] are written under [skills], above the first source table. *)
let config_text ?(skills_lines = "") sources =
  "[skills]\nresource-read-max-bytes = 16384\n"
  ^ skills_lines
  ^ sources
;;

let source_row ~id ~path =
  Printf.sprintf
    "[[skills.sources]]\nid = %S\nanchor = \"base-path\"\npath = %S\naccess = \"read-write\"\n"
    id
    path
;;

let parse_config text =
  match Skill_source_config.parse_text text with
  | Ok config -> config
  | Error diagnostics ->
    fail
      (String.concat
         "; "
         (List.map Skill_source_config.diagnostic_to_string diagnostics))
;;

let scans ?(base_path = "/workspace") config candidates_by_source =
  List.map2
    (fun source candidates ->
       let resolved =
         Skill_source_config.resolve ~base_path ~user_home:None source
       in
       let resolved_path =
         match resolved.Skill_source_config.resolution with
         | Resolved path -> path
         | Anchor_unavailable _ | Anchor_invalid _ | Path_rejected _ ->
           fail "fixture Skill source did not resolve"
       in
       { Snapshot.source = resolved
       ; observation = Source_ready { resolved_path; candidates = List.length candidates }
       ; candidates
       })
    config.Skill_source_config.sources
    candidates_by_source
;;

let snapshot ?base_path config candidates_by_source =
  match Snapshot.configured ~config (scans ?base_path config candidates_by_source) with
  | Ok snapshot -> snapshot
  | Error _ -> fail "fixture Skill snapshot was rejected"
;;

let candidate ~directory source_text =
  Snapshot.Candidate_document { directory; source_text }
;;

let unreadable_candidate ~directory ~path ~detail =
  Snapshot.Candidate_unreadable { directory; path; detail }
;;

let instruction_document =
  {|---
name: release-checklist
description: Check the release before shipping.
---

# Release checklist

Read the diff.
|}
;;

(* The row shape follows the [skills] table the snapshot froze; a table the
   snapshot refused or could not read has none. *)
let test_available_list_follows_the_config_state () =
  let configured skills_lines =
    let config =
      parse_config
        (config_text ~skills_lines (source_row ~id:"only" ~path:"skills"))
    in
    snapshot config [ [] ]
  in
  let available_list_of snapshot = Inventory.available_list (Inventory.of_snapshot snapshot) in
  let shape = function
    | Some value -> Skill_source_config.available_list_to_string value
    | None -> "none"
  in
  check string "an absent key defers discovery" "deferred" (shape (available_list_of (configured "")));
  check string
    "names-and-descriptions"
    "names-and-descriptions"
    (shape
       (available_list_of (configured "available-list = \"names-and-descriptions\"\n")));
  check string
    "a refused table has no setting"
    "none"
    (shape
       (available_list_of
          (Snapshot.config_rejected ~source_text:"not toml" ~diagnostics:[])));
  check string
    "an unreadable table has no setting"
    "none"
    (shape (available_list_of (Snapshot.config_unreadable ~detail:"disk gone")))
;;

let valid_items inventory =
  Inventory.items inventory
  |> List.filter_map (function
       | Inventory.Valid valid -> Some valid
       | Invalid _ -> None)
;;

let invalid_items inventory =
  Inventory.items inventory
  |> List.filter_map (function
       | Inventory.Invalid invalid -> Some invalid
       | Valid _ -> None)
;;

let valid_named name inventory =
  valid_items inventory
  |> List.find_opt (fun (valid : Inventory.valid_skill) ->
    String.equal valid.reference.identity.name name)
  |> function
  | Some valid -> valid
  | None -> failf "valid Skill %S missing from inventory" name
;;

let capability_surface
      ?(lane_addon_exports = [])
      ?(tool_allow = None)
      ?(tool_deny = [])
      ?(withheld_skill_sources = [])
      ?(skill_names = None)
      ?(pull_requests_reader = None)
      frozen
  =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let tool_descriptors = Tool_descriptor.all_descriptors ()
    @ List.map Masc.Keeper_lane_addon_descriptor.create lane_addon_exports in
  let global_skill_catalog, diagnostics =
    Masc.Keeper_skill_catalog.of_snapshot frozen
  in
  check int "catalog diagnostics" 0 (List.length diagnostics);
  Masc.Keeper_capability_surface.create_with_descriptors_policy
    ~masc_tools:Masc.Keeper_masc_tools.Full
    ~pull_requests_reader
    ~tool_descriptors
    ~tool_allow
    ~tool_deny
    ~withheld_skill_sources
    ~skill_names
    ~global_skill_catalog
    ~skill_inventory:(Inventory.of_snapshot frozen)
;;

let exact_capability_by_reference surface reference =
  Masc.Keeper_capability_surface.skill_capabilities surface
  |> List.find_opt (fun (capability : Masc.Keeper_capability_surface.skill_capability) ->
    match capability.identity with
    | Exact_skill (Inventory.Valid valid) ->
      Skill_reference.equal valid.reference reference
    | Exact_skill (Inventory.Invalid invalid) ->
      Option.exists (Skill_reference.equal reference) invalid.reference
    | Missing_configured_skill_name _ -> false)
  |> function
  | Some capability -> capability
  | None -> fail "exact Skill capability is absent"
;;

let search_candidates surface query =
  let documents =
    Masc.Keeper_capability_surface.candidates surface
    |> List.map (fun candidate ->
      Masc.Keeper_capability_search.
        { payload = candidate
        ; name = Masc.Keeper_capability_surface.candidate_name candidate
        ; description =
            Masc.Keeper_capability_surface.candidate_description candidate
        ; invocation_name =
            Masc.Keeper_capability_surface.candidate_invocation_name candidate
        })
  in
  match Masc.Keeper_capability_search.search ~query:(Masc.Keeper_capability_search.Fts5 query) documents with
  | Ok hits -> hits
  | Error error ->
    fail
      (Yojson.Safe.to_string
         (Masc.Keeper_capability_search.error_to_yojson error))
;;

let test_literal_and_expression_search () =
  let module Search = Masc.Keeper_capability_search in
  let document name = Search.{payload=name;name;description="";invocation_name=None} in
  let documents = List.map document ["preparation-stdout";"OR";"한글 \"인용\""] in
  let found query = match Search.search ~query documents with
    | Ok hits -> List.map (fun hit -> hit.Search.document.payload) hits |> List.sort String.compare
    | Error error -> fail (Yojson.Safe.to_string (Search.error_to_yojson error)) in
  List.iter (fun text -> check (list string) "literal names survive query punctuation and operators"
      [text] (found (Search.Literal text))) ["preparation-stdout";"OR";"한글 \"인용\""];
  check (list string) "a literal operator is one more word to find"
    ["OR";"preparation-stdout";"한글 \"인용\""]
    (found (Search.Literal "preparation-stdout OR 한글"));
  check (list string) "the parts of a hyphenated name stay together" []
    (found (Search.Literal "stdout-preparation"));
  check (list string) "explicit expressions retain boolean search"
    ["OR";"preparation-stdout"] (found (Search.Fts5 "\"preparation-stdout\" OR \"OR\""));
  (match Search.search ~query:(Search.Fts5 "preparation-stdout") documents with
   | Error (Search.Invalid_query _) -> ()
   | Ok _ | Error (Search.Empty_query | Search.Index_unavailable _) ->
     fail "invalid explicit FTS must not silently become literal search");
  match Search.search ~query:(Search.Literal " \n\t") documents with
  | Error Search.Empty_query -> ()
  | Ok _ | Error (Search.Invalid_query _ | Search.Index_unavailable _) ->
    fail "empty literal query was not rejected"
;;

let test_literal_words_find_and_rank () =
  let module Search = Masc.Keeper_capability_search in
  let documents =
    List.map
      (fun (name, description) ->
         Search.{ payload = name; name; description; invocation_name = None })
      [ "jira-browser-read", "Read one Jira ticket in the browser."
      ; "issue-notes", "Write down an open issue."
      ; "release-steps", "Review each step, then release."
      ; "ship-check", "Run the release review before shipping."
      ; "calendar-plan", "Plan the week."
      ; "photo-album", "Sort the pictures."
      ; "radio-host", "Speak on air."
      ; "music-pick", "Choose the next song."
      ]
  in
  let ranked text =
    match Search.search ~query:(Search.Literal text) documents with
    | Ok hits -> List.map (fun hit -> hit.Search.document.payload) hits
    | Error error -> fail (Yojson.Safe.to_string (Search.error_to_yojson error))
  in
  check (list string) "one matching word is enough, and other rows stay out"
    [ "issue-notes"; "jira-browser-read" ]
    (List.sort String.compare (ranked "jira issue"));
  check (list string) "the row that holds the words in order comes first"
    [ "ship-check"; "release-steps" ]
    (ranked "release review");
  check (list string) "words nothing holds find nothing" [] (ranked "slack channel")
;;

let test_exact_literal_name_precedes_description_hits () =
  let module Search = Masc.Keeper_capability_search in
  let name = "jira-browser-read" in
  let document name description =
    Search.{ payload = name; name; description; invocation_name = None }
  in
  let mentions =
    List.init 6 (fun index -> document (Printf.sprintf "related-%d" index) name)
  in
  let exact = document name (String.concat " " (List.init 200 (fun _ -> "documentation"))) in
  let first_five query =
    match Search.search ~query (mentions @ [ exact ]) with
    | Ok hits -> List.take 5 hits |> List.map (fun hit -> hit.Search.document.payload)
    | Error error -> fail (Yojson.Safe.to_string (Search.error_to_yojson error))
  in
  let expression = first_five (Search.Fts5 "\"jira-browser-read\"") in
  check bool "plain BM25 would leave the exact name out" false (List.mem name expression);
  check (list string) "literal name takes a default slot without changing other ranks"
    (name :: List.take 4 expression)
    (first_five (Search.Literal "  JIRA-browser-read  "))
;;

let test_valid_instruction_and_exact_reference () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let frozen =
    snapshot config [ [ candidate ~directory:"release-checklist" instruction_document ] ]
  in
  let inventory = Inventory.of_snapshot frozen in
  let valid = valid_named "release-checklist" inventory in
  (match valid.catalog_status with
   | Inventory.Effective -> ()
   | Shadowed -> fail "effective instruction Skill was marked shadowed");
  let entry =
    match Snapshot.entries frozen with
    | [ entry ] -> entry
    | entries -> failf "expected one snapshot entry, got %d" (List.length entries)
  in
  check bool
    "exact snapshot reference"
    true
    (Skill_reference.equal valid.reference (Snapshot.entry_reference entry));
  check
    string
    "exact source digest"
    (Skill_reference.content_revision_of_source_text instruction_document
     |> Skill_reference.content_revision_to_string)
    (valid.reference.content_revision |> Skill_reference.content_revision_to_string);
  check
    string
    "inventory names its frozen snapshot"
    (Snapshot.snapshot_revision frozen |> Snapshot.snapshot_revision_to_string)
    (Inventory.snapshot_revision inventory |> Snapshot.snapshot_revision_to_string)
;;

let test_invalid_sibling_isolated_with_digest () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let cases =
    [ ( "missing-name"
      , "---\ndescription: Missing name.\n---\nbody\n"
      , function
        | Agent_core.Skill_document.Missing_name -> true
        | _ -> false )
    ; ( "mismatch"
      , "---\nname: declared-name\ndescription: Mismatched name.\n---\nbody\n"
      , function
        | Agent_core.Skill_document.Name_mismatch
            { declared = "declared-name"; directory = "mismatch" } -> true
        | _ -> false )
    ; ( "description-limit"
      , Printf.sprintf
          "---\nname: description-limit\ndescription: %s\n---\nbody\n"
          (String.make 1025 'x')
      , function
        | Agent_core.Skill_document.Description_too_long { length = 1025 } -> true
        | _ -> false )
    ; ( "unknown-field"
      , "---\nname: unknown-field\ndescription: Unknown field.\ncustom: value\n---\nbody\n"
      , function
        | Agent_core.Skill_document.Unexpected_frontmatter_field "custom" -> true
        | _ -> false )
    ]
  in
  List.iter
    (fun (directory, malformed, has_expected_diagnostic) ->
       let inventory =
         snapshot
           config
           [ [ candidate ~directory malformed
             ; candidate ~directory:"release-checklist" instruction_document
             ] ]
         |> Inventory.of_snapshot
       in
       ignore (valid_named "release-checklist" inventory);
       match invalid_items inventory with
       | [ invalid ] ->
         check string "invalid directory" directory invalid.directory;
         check bool
           "snapshot rejection has no fabricated reference"
           true
           (Option.is_none invalid.reference);
         (match invalid.error with
          | Inventory.Snapshot_rejection (Snapshot.Document_rejected diagnostics) ->
            check bool
              "typed parser diagnostic retained"
              true
              (List.exists has_expected_diagnostic diagnostics)
          | Snapshot_rejection _ ->
            fail "invalid document has the wrong snapshot reason"
          | Catalog_rejection _ ->
            fail "invalid document bypassed snapshot rejection");
         (match invalid.content_revision with
          | None -> fail "readable invalid document lost its source digest"
          | Some revision ->
            check
              string
              "invalid source digest"
              (Skill_reference.content_revision_of_source_text malformed
               |> Skill_reference.content_revision_to_string)
              (Skill_reference.content_revision_to_string revision))
       | invalid -> failf "expected one invalid item, got %d" (List.length invalid))
    cases
;;

let test_catalog_status_tracks_source_precedence () =
  let config =
    parse_config
      (config_text
         (source_row ~id:"first" ~path:"first-skills"
          ^ source_row ~id:"second" ~path:"second-skills"))
  in
  let first =
    "---\nname: review\ndescription: First source.\n---\nfirst body\n"
  in
  let second =
    "---\nname: review\ndescription: Second source.\n---\nsecond body\n"
  in
  let inventory =
    snapshot
      config
      [ [ candidate ~directory:"review" first ]
      ; [ candidate ~directory:"review" second ]
      ]
    |> Inventory.of_snapshot
  in
  match valid_items inventory with
  | [ first; second ] ->
    check string "winner" "First source." first.description;
    check string "shadow" "Second source." second.description;
    (match first.catalog_status, second.catalog_status with
     | Inventory.Effective, Inventory.Shadowed -> ()
     | _ -> fail "inventory lost the typed source-precedence result");
    check bool
      "shadow keeps a different exact reference"
      false
      (Skill_reference.equal first.reference second.reference)
  | valid -> failf "expected two exact valid items, got %d" (List.length valid)
;;

(* With no deny and a sandbox that runs every Tool, each inventoried Tool is
   either callable this turn or not something the model can call at all. A
   deny or a sandbox refusal is the only way a model-visible Tool reads
   otherwise; the tests below cover those. *)
let test_unrestricted_inventory_is_active_or_not_model_invocable () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let frozen = snapshot config [ [] ] in
  let surface = capability_surface frozen in
  let capabilities = Masc.Keeper_capability_surface.tool_capabilities surface in
  check bool "the surface has active Tools at all" true
    (List.exists
       (fun (capability : Masc.Keeper_capability_surface.tool_capability) ->
          capability.availability = Masc.Keeper_capability_surface.Active)
       capabilities);
  List.iter
    (fun (capability : Masc.Keeper_capability_surface.tool_capability) ->
       match capability.availability with
       | Masc.Keeper_capability_surface.Active
       | Masc.Keeper_capability_surface.Not_model_invocable -> ()
       | other ->
         failf
           "%s is %s, which no Tool can be"
           capability.descriptor.internal_name
           (Masc.Keeper_capability_surface.capability_availability_to_string other))
    capabilities
;;

let tool_capability_by_internal_name surface internal_name =
  Masc.Keeper_capability_surface.tool_capabilities surface
  |> List.find_opt (fun (capability : Masc.Keeper_capability_surface.tool_capability) ->
    String.equal capability.descriptor.internal_name internal_name)
  |> function
  | Some capability -> capability
  | None -> failf "Tool capability %S is absent" internal_name
;;

let descriptor_ids descriptors =
  List.map (fun (descriptor : Tool_descriptor.t) -> descriptor.id) descriptors
;;

let active_capability_descriptor_ids surface =
  Masc.Keeper_capability_surface.tool_capabilities surface
  |> List.filter_map (fun (capability : Masc.Keeper_capability_surface.tool_capability) ->
    match capability.availability with
    | Masc.Keeper_capability_surface.Active -> Some capability.descriptor.id
    | Outside_skill_surface
    | Not_model_invocable
    | Denied_by_profile
    | Github_reader_not_ready _
    | Invalid_definition
    | Missing_configured_skill -> None)
;;


let test_lane_addon_surface_binds_incarnation_and_deny () =
  let module Surface = Masc.Keeper_capability_surface in
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let frozen = snapshot config [ [] ] in
  let tool = match Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc [
      "name", `String "machine_screen"; "description", `String "Read machine screen";
      "inputSchema", `Assoc ["type", `String "object"; "properties", `Assoc []]]) with
    | Ok tool -> tool | Error detail -> fail detail in
  let export instance_id = Masc.Lane_addon_tool_export.create
      ~owner:(Masc.Lane_addon_tool_export.create_owner ~installation_id:instance_id
        ~package_id:"fixture" ~instance_id) ~tool in
  let first = export "first" in
  let surface = capability_surface ~lane_addon_exports:[first] frozen in
  let descriptor = match Surface.find_descriptor_by_name surface "machine_screen" with
    | Some descriptor -> descriptor | None -> fail "attached export missing" in
  check bool "exact descriptor is admitted" true (Surface.admits surface descriptor);
  check bool "the handler of an attached export answers that export" true
    (match Tool_descriptor.lane_addon_export descriptor.runtime_handler with
     | Some attached ->
       Masc.Lane_addon_tool_export.equal_owner
         attached.Masc.Lane_addon_tool_export.owner first.Masc.Lane_addon_tool_export.owner
     | None -> false);
  check (list string) "registered descriptors that answer an export" []
    (List.filter_map
       (fun registered ->
          Option.map
            (fun _ -> registered.Tool_descriptor.internal_name)
            (Tool_descriptor.lane_addon_export registered.Tool_descriptor.runtime_handler))
       (Tool_descriptor.all_descriptors ()));
  let forged = { descriptor with description = "forged" } in
  check bool "same identity does not admit a forged descriptor" false (Surface.admits surface forged);
  let denied = capability_surface ~lane_addon_exports:[first] ~tool_deny:["addon:machine_screen"] frozen in
  check bool "denied export is not callable" true
    (Surface.find_descriptor_by_name denied "machine_screen" = None);
  check bool "denied export retains reason" true
    (Surface.tool_row_availability_for_name denied "machine_screen" = Some Surface.Denied_by_profile);
  check (list string) "the inventory files the denied export under its reason"
    [ "machine_screen" ]
    Yojson.Safe.Util.(
      Surface.inventory_to_yojson denied
      |> member "tools" |> member "denied_by_profile" |> member "names" |> to_list
      |> List.map to_string);
  let replacement = capability_surface ~lane_addon_exports:[export "replacement"] frozen in
  check bool "replacement changes frozen surface digest" false
    (String.equal (Surface.digest surface) (Surface.digest replacement));
  check bool "replacement rejects previous descriptor" false (Surface.admits replacement descriptor);
  check bool "no attachment leaves no callable name" true
    (Surface.find_descriptor_by_name (capability_surface frozen) "machine_screen" = None)
;;


(* A machine's tools are merged after this Keeper's own lists narrowed them. The
   worker's name allows or denies one machine, the shared name every machine,
   and a machine that is denied is not in the tool the model is offered. *)
let test_a_keeper_without_one_machine_keeps_the_other () =
  let module Surface = Masc.Keeper_capability_surface in
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let frozen = snapshot config [ [] ] in
  let export name =
    let tool = match Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc [
        "name", `String name; "description", `String name;
        "inputSchema", `Assoc ["type", `String "object"; "properties", `Assoc []]]) with
      | Ok tool -> tool | Error detail -> fail detail in
    Masc.Lane_addon_tool_export.create
      ~owner:(Masc.Lane_addon_tool_export.create_owner ~installation_id:name
        ~package_id:"fixture" ~instance_id:name) ~tool in
  let exports = List.map export
      [ "masc_dos_screen"; "masc_dos_press"; "masc_dos_type"; "masc_msx_screen"; "masc_msx_press" ] in
  let machines surface name =
    Surface.find_descriptor_by_name surface name
    |> Option.map (fun (descriptor : Tool_descriptor.t) ->
      Yojson.Safe.Util.(
        descriptor.input_schema |> member "properties" |> member "machine" |> member "enum"
        |> to_list |> List.map to_string |> List.sort String.compare)) in
  let offers what ?(tool_allow = None) ?(tool_deny = []) ~screen ~press () =
    let surface = capability_surface ~lane_addon_exports:exports ~tool_allow ~tool_deny frozen in
    let offered = option (list string) in
    check offered (what ^ ": screen") screen (machines surface "masc_machine_screen");
    check offered (what ^ ": press") press (machines surface "masc_machine_press");
    List.iter
      (fun (export : Masc.Lane_addon_tool_export.t) ->
        check bool (what ^ ": no worker tool beside them") true
          (Surface.find_descriptor_by_name surface export.tool.name = None))
      exports;
    surface in
  let both = Some [ "dos"; "msx" ] and msx = Some [ "msx" ] in
  ignore (offers "no list" ~screen:both ~press:both ());
  let without_dos = offers "DOS keys denied" ~screen:both ~press:msx
      ~tool_deny:[ "addon:masc_dos_press"; "addon:masc_dos_type" ] () in
  check bool "the denied worker tool is not behind the shared one" true
    (Surface.find_addon_export without_dos "masc_dos_press" = None);
  check bool "and keeps its reason" true
    (Surface.tool_row_availability_for_name without_dos "masc_dos_press"
     = Some Surface.Denied_by_profile);
  ignore (offers "pressing denied everywhere" ~screen:both ~press:None
      ~tool_deny:[ "addon:masc_machine_press" ] ());
  ignore (offers "one machine's screen allowed" ~screen:msx ~press:None
      ~tool_allow:(Some [ "addon:masc_msx_screen" ]) ());
  ignore (offers "every machine's screen allowed" ~screen:both ~press:None
      ~tool_allow:(Some [ "addon:masc_machine_screen" ]) ())
;;

let test_operator_only_tool_is_in_inventory_and_search () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let surface = capability_surface (snapshot config [ [] ]) in
  let operator_only = tool_capability_by_internal_name surface "masc_keeper_up" in
  check bool "operator-only Tool is explicitly non-model-invocable" true
    (operator_only.availability
     = Masc.Keeper_capability_surface.Not_model_invocable);
  check (list string) "operator-only Tool has no Keeper model name" []
    (Tool_descriptor.keeper_model_names operator_only.descriptor);
  let found =
    search_candidates surface "masc_keeper_up"
    |> List.exists (fun hit ->
      match hit.Masc.Keeper_capability_search.document.payload with
      | Masc.Keeper_capability_surface.Ordinary_tool capability ->
        String.equal capability.descriptor.id operator_only.descriptor.id
        && capability.availability
           = Masc.Keeper_capability_surface.Not_model_invocable
      | Attached_tool _ | Skill _ -> false)
  in
  check bool "operator-only Tool remains searchable without becoming executable" true found
;;

let test_complete_inventory_preserves_agent_core_surface () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let frozen = snapshot config [ [] ] in
  let unrestricted = capability_surface frozen in
  let unrestricted_descriptor_ids =
    descriptor_ids (Masc.Keeper_capability_surface.descriptors unrestricted)
  in
  check (list string) "unrestricted descriptors stay canonical model projection"
    (descriptor_ids (Tool_descriptor.model_visible_descriptors ()))
    unrestricted_descriptor_ids;
  check (list string) "unrestricted active descriptors stay Agent Core projection"
    unrestricted_descriptor_ids
    (active_capability_descriptor_ids unrestricted);
  check int "inventory covers every canonical descriptor"
    (List.length (Tool_descriptor.all_descriptors ()))
    (List.length (Masc.Keeper_capability_surface.tool_capabilities unrestricted));
  let restricted = capability_surface frozen in
  let restricted_descriptor_ids =
    descriptor_ids (Masc.Keeper_capability_surface.descriptors restricted)
  in
  let expected_restricted =
    Tool_descriptor.model_visible_descriptors () |> descriptor_ids
  in
  check (list string) "restricted descriptors stay canonical model projection"
    expected_restricted
    restricted_descriptor_ids;
  check (list string) "restricted active descriptors stay Agent Core projection"
    restricted_descriptor_ids
    (active_capability_descriptor_ids restricted);
  let read = tool_capability_by_internal_name restricted "tool_read_file" in
  check string "a model-visible Tool is active in every surface"
    "active"
    (Masc.Keeper_capability_surface.capability_availability_to_string
       read.availability)
;;

let test_empty_selection_makes_valid_skill_operator_only () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let frozen =
    snapshot config [ [ candidate ~directory:"release-checklist" instruction_document ] ]
  in
  let reference =
    match Snapshot.entries frozen with
    | [ entry ] -> Snapshot.entry_reference entry
    | _ -> fail "fixture entry count changed"
  in
  let capability =
    capability_surface ~skill_names:(Some []) frozen
    |> fun surface -> exact_capability_by_reference surface reference
  in
  check bool "empty selection is outside Skill surface" true
    (capability.availability = Masc.Keeper_capability_surface.Outside_skill_surface);
  check bool "outside Skill is operator-only" true
    (capability.exposure = Masc.Keeper_capability_surface.Operator_only)
;;

let test_a_withheld_source_is_not_offered () =
  let config =
    parse_config
      (config_text (source_row ~id:"kept" ~path:"kept" ^ source_row ~id:"held-back" ~path:"held-back"))
  in
  let document name = Printf.sprintf "---\nname: %s\ndescription: Say how.\n---\nbody\n" name in
  let frozen =
    snapshot config
      [ [ candidate ~directory:"write-notes" (document "write-notes") ]
      ; [ candidate ~directory:"use-apps" (document "use-apps") ]
      ]
  in
  let availability ?skill_names name =
    let surface = capability_surface ?skill_names ~withheld_skill_sources:[ "held-back" ] frozen in
    (exact_capability_by_reference surface (valid_named name (Inventory.of_snapshot frozen)).reference).availability
  in
  check bool "a Skill of another source is offered" true
    (availability "write-notes" = Masc.Keeper_capability_surface.Active);
  check bool "a Skill of the held back source is not, and says so" true
    (availability "use-apps" = Masc.Keeper_capability_surface.Denied_by_profile);
  check bool "naming it does not bring it back" true
    (availability ~skill_names:(Some [ "use-apps" ]) "use-apps"
     = Masc.Keeper_capability_surface.Denied_by_profile)
;;

let test_shadowed_and_invalid_skills_keep_typed_availability () =
  let config =
    parse_config
      (config_text
         (source_row ~id:"first" ~path:"first-skills"
          ^ source_row ~id:"second" ~path:"second-skills"))
  in
  let first = "---\nname: review\ndescription: First source.\n---\nfirst body\n" in
  let second = "---\nname: review\ndescription: Second source.\n---\nsecond body\n" in
  let malformed = "---\nname: broken\n---\nbody\n" in
  let frozen =
    snapshot
      config
      [ [ candidate ~directory:"review" first; candidate ~directory:"broken" malformed ]
      ; [ candidate ~directory:"review" second ]
      ]
  in
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let descriptors = Tool_descriptor.all_descriptors () in
  let inventory = Inventory.of_snapshot frozen in
  let catalog, diagnostics = Masc.Keeper_skill_catalog.of_snapshot frozen in
  check int "the catalog has its effective Skill" 1
    (List.length (Masc.Keeper_skill_catalog.skills catalog));
  check int "valid catalog projection keeps no fabricated diagnostic" 0 (List.length diagnostics);
  check int "retained inventory keeps both exact source entries" 2 (List.length (valid_items inventory));
  (match invalid_items inventory with
   | [invalid] ->
     check string "rejected sibling remains in the original inventory" "broken" invalid.directory;
     check bool "rejected sibling keeps its original source digest" true
       (invalid.content_revision = Some (Skill_reference.content_revision_of_source_text malformed))
   | _ -> fail "retained inventory lost its rejected sibling");
  let surface ?(skill_names = None) () =
    Masc.Keeper_capability_surface.create_with_descriptors
      ~tool_descriptors:descriptors ~tool_deny:[]
      ~skill_names
      ~global_skill_catalog:catalog ~skill_inventory:inventory in
  let shadow =
    match
      valid_items inventory
      |> List.find_opt (fun (valid : Inventory.valid_skill) ->
        valid.catalog_status = Inventory.Shadowed)
    with
    | Some shadow -> shadow
    | None -> fail "shadowed Skill is absent"
  in
  let shadow_capability =
    surface ()
    |> fun surface -> exact_capability_by_reference surface shadow.reference
  in
  check bool "shadow is not model invocable" true
    (shadow_capability.availability
     = Masc.Keeper_capability_surface.Not_model_invocable);
  let listed =
    surface ~skill_names:(Some [ "review"; "broken"; "absent" ]) ()
    |> Masc.Keeper_capability_surface.inventory_to_yojson
    |> Yojson.Safe.Util.member "skills"
  in
  let names availability kind =
    Yojson.Safe.Util.(listed |> member availability |> member kind |> to_list |> List.map to_string)
  in
  check (list string) "the selected Skill is active" [ "review" ]
    (names "active" "instruction");
  check (list string) "the shadowed Skill is still listed" [ "review" ]
    (names "not_model_invocable" "instruction");
  check (list string) "invalid definitions are retained" [ "broken" ]
    (names "invalid_definition" "invalid");
  check (list string) "only an absent name is missing" [ "absent" ]
    (names "missing_configured_skill" "missing_configured");
  let broken_capabilities =
    Masc.Keeper_capability_surface.skill_capabilities
      (surface ~skill_names:(Some [ "broken" ]) ())
  in
  let invalid_capabilities =
    broken_capabilities
    |> List.filter (fun capability ->
      capability.Masc.Keeper_capability_surface.availability
      = Masc.Keeper_capability_surface.Invalid_definition)
  in
  check int "configured broken Skill has one invalid row" 1
    (List.length invalid_capabilities);
  let invalid_capability =
    match invalid_capabilities with
    | [ capability ] -> capability
    | _ -> fail "invalid Skill capability count changed after assertion"
  in
  check bool "invalid definition stays typed" true
    (invalid_capability.availability
     = Masc.Keeper_capability_surface.Invalid_definition);
  let missing_count =
    broken_capabilities
    |> List.filter (fun capability ->
      capability.Masc.Keeper_capability_surface.availability
      = Masc.Keeper_capability_surface.Missing_configured_skill)
    |> List.length
  in
  check int "invalid configured Skill is not double-reported missing" 0 missing_count
;;

let test_search_keeps_duplicate_exact_skill_references () =
  let config =
    parse_config
      (config_text
         (source_row ~id:"first" ~path:"first-skills"
          ^ source_row ~id:"second" ~path:"second-skills"))
  in
  let first = "---\nname: review\ndescription: Review first.\n---\nbody\n" in
  let second = "---\nname: review\ndescription: Review second.\n---\nbody\n" in
  let surface =
    snapshot
      config
      [ [ candidate ~directory:"review" first ]
      ; [ candidate ~directory:"review" second ]
      ]
    |> capability_surface
  in
  let references =
    search_candidates surface "review"
    |> List.filter_map (fun hit ->
      match hit.Masc.Keeper_capability_search.document.payload with
      | Masc.Keeper_capability_surface.Skill
          { identity = Exact_skill (Inventory.Valid valid); _ } ->
        Some valid.reference
      | Ordinary_tool _ | Attached_tool _
      | Skill
          { identity = (Exact_skill (Inventory.Invalid _)
                       | Missing_configured_skill_name _)
          ; _
          } -> None)
  in
  check int "both same-name Skills survive" 2 (List.length references);
  match references with
  | [ first; second ] ->
    check bool "same-name hits retain different exact refs" false
      (Skill_reference.equal first second)
  | _ -> fail "expected two exact Skill references"
;;

let test_search_includes_outside_tool_and_skill () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let frozen =
    snapshot config [ [ candidate ~directory:"release-checklist" instruction_document ] ]
  in
  let surface =
    capability_surface ~skill_names:(Some []) frozen
  in
  let read_tool =
    search_candidates surface "tool_read_file"
    |> List.exists (fun hit ->
      match hit.Masc.Keeper_capability_search.document.payload with
      | Masc.Keeper_capability_surface.Ordinary_tool capability ->
        capability.availability = Masc.Keeper_capability_surface.Active
      | Attached_tool _ | Skill _ -> false)
  in
  check bool "an active Tool is searchable" true read_tool;
  let outside_skill =
    search_candidates surface "\"release-checklist\""
    |> List.exists (fun hit ->
      match hit.Masc.Keeper_capability_search.document.payload with
      | Masc.Keeper_capability_surface.Skill capability ->
        capability.availability
        = Masc.Keeper_capability_surface.Outside_skill_surface
      | Ordinary_tool _ | Attached_tool _ -> false)
  in
  check bool "outside Skill is searchable" true outside_skill
;;

let test_invalid_skill_search_is_isolated () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let frozen =
    snapshot
      config
      [ [ candidate ~directory:"release-checklist" instruction_document
        ; candidate ~directory:"broken" "---\nname: broken\n---\nbody\n"
        ] ]
  in
  (* The search covers Tools and Skills together, so another Tool whose
     description happens to use the word (masc_wiki_lint's broken_link kind)
     is a legitimate hit. This test is about Skills: only the invalid one may
     match, and the valid Skill must not. *)
  let skill_hits =
    search_candidates (capability_surface frozen) "broken"
    |> List.filter_map (fun hit ->
      match hit.Masc.Keeper_capability_search.document.payload with
      | Masc.Keeper_capability_surface.Skill capability -> Some capability
      | Ordinary_tool _ | Attached_tool _ -> None)
  in
  check int "only invalid Skill matches" 1 (List.length skill_hits);
  match skill_hits with
  | [ capability ] ->
    check bool "invalid availability retained" true
      (capability.availability = Masc.Keeper_capability_surface.Invalid_definition)
  | _ -> fail "invalid Skill search count changed after assertion"
;;

let test_search_returns_every_fts_hit_without_cutoff () =
  let documents =
    List.init 32 (fun index ->
      Masc.Keeper_capability_search.
        { payload = index
        ; name = Printf.sprintf "candidate-%d" index
        ; description = "sharedneedle"
        ; invocation_name = None
        })
  in
  match Masc.Keeper_capability_search.search ~query:(Masc.Keeper_capability_search.Literal "sharedneedle") documents with
  | Ok hits -> check int "no top-N cutoff" 32 (List.length hits)
  | Error error ->
    fail
      (Yojson.Safe.to_string
         (Masc.Keeper_capability_search.error_to_yojson error))
;;

let test_surface_digest_binds_exact_tool_input_schema () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let surface = capability_surface (snapshot config [ [] ]) in
  let descriptor =
    Masc.Keeper_capability_surface.tool_capabilities surface
    |> List.find_opt (fun (capability : Masc.Keeper_capability_surface.tool_capability) ->
      String.equal capability.descriptor.internal_name "tool_read_file")
    |> function
    | Some capability -> capability.descriptor
    | None -> fail "Read capability is absent from digest fixture"
  in
  let material = Masc.Keeper_capability_surface.digest_material_to_yojson surface in
  let row =
    Yojson.Safe.Util.(material |> member "candidates" |> to_list)
    |> List.find_opt (fun row ->
      String.equal
        "tool_read_file"
        Yojson.Safe.Util.(
          row
          |> member "candidate"
          |> member "capability"
          |> member "internal_name"
          |> to_string))
    |> function
    | Some row -> row
    | None -> fail "Read digest material is absent"
  in
  check string "digest material retains exact input schema"
    (Yojson.Safe.to_string (Yojson.Safe.sort descriptor.input_schema))
    Yojson.Safe.Util.(row |> member "input_schema" |> Yojson.Safe.sort |> Yojson.Safe.to_string);
  let altered_material =
    match material with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (name, value) ->
              if String.equal name "candidates"
              then
                ( name
                , match value with
                  | `List rows ->
                    `List
                      (List.map
                         (fun row ->
                            let is_read =
                              match
                                Yojson.Safe.Util.(
                                  row
                                  |> member "candidate"
                                  |> member "capability"
                                  |> member "internal_name")
                              with
                              | `String name -> String.equal name "tool_read_file"
                              | _ -> false
                            in
                            if not is_read
                            then row
                            else
                              match row with
                              | `Assoc fields ->
                                `Assoc
                                  (List.map
                                     (fun (field, value) ->
                                        if String.equal field "input_schema"
                                        then field, `Assoc []
                                        else field, value)
                                     fields)
                              | other -> other)
                         rows)
                  | other -> other )
              else name, value)
           fields)
    | other -> other
  in
  let altered_digest =
    altered_material
    |> Yojson.Safe.sort
    |> Yojson.Safe.to_string
    |> Agent_core_sha256.digest_string
    |> Agent_core_sha256.to_hex
  in
  check bool "input schema change changes digest" false
    (String.equal (Masc.Keeper_capability_surface.digest surface) altered_digest)
;;

let test_tool_deny_removes_descriptors_from_surface () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let frozen = snapshot config [ [] ] in
  let full = capability_surface frozen in
  let denied =
    capability_surface ~tool_deny:[ "keeper_lane_status"; "masc_keeper_delegate" ] frozen
  in
  let model_names surface =
    Masc.Keeper_capability_surface.descriptors surface
    |> List.concat_map Masc.Keeper_tool_descriptor.keeper_model_names
  in
  check bool "lane status is model-visible without a deny" true
    (List.mem "keeper_lane_status" (model_names full));
  check bool "delegate is model-visible without a deny" true
    (List.mem "masc_keeper_delegate" (model_names full));
  check bool "denied lane status leaves the surface" false
    (List.mem "keeper_lane_status" (model_names denied));
  check bool "denied delegate leaves the surface" false
    (List.mem "masc_keeper_delegate" (model_names denied));
  check int "exactly the two named descriptors left"
    (List.length (model_names full) - 2)
    (List.length (model_names denied));
  let lane_status_row =
    Masc.Keeper_capability_surface.tool_capabilities denied
    |> List.find_opt
         (fun (capability : Masc.Keeper_capability_surface.tool_capability) ->
           List.mem "keeper_lane_status"
             (Masc.Keeper_tool_descriptor.keeper_model_names capability.descriptor))
    |> function
    | Some capability -> capability
    | None -> fail "denied lane status has no inventory row"
  in
  check bool "denied lane status keeps an inventory row that names the deny" true
    (lane_status_row.availability = Masc.Keeper_capability_surface.Denied_by_profile);
  check (option string) "a denied row names no invocation" None
    (Masc.Keeper_capability_surface.candidate_invocation_name
       (Masc.Keeper_capability_surface.Ordinary_tool lane_status_row));
  check int "inventory keeps every canonical descriptor under a deny"
    (List.length (Tool_descriptor.all_descriptors ()))
    (List.length (Masc.Keeper_capability_surface.tool_capabilities denied));
  check bool "deny changes the surface digest" false
    (String.equal
       (Masc.Keeper_capability_surface.digest full)
       (Masc.Keeper_capability_surface.digest denied));
  let noop = capability_surface ~tool_deny:[ "no_such_tool" ] frozen in
  check string "a deny entry naming nothing changes nothing"
    (Masc.Keeper_capability_surface.digest full)
    (Masc.Keeper_capability_surface.digest noop)
;;

let test_tool_allow_narrows_descriptors_and_composes_with_deny () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let frozen = snapshot config [ [] ] in
  let model_names surface =
    Masc.Keeper_capability_surface.descriptors surface
    |> List.concat_map Masc.Keeper_tool_descriptor.keeper_model_names
    |> List.sort String.compare
  in
  let empty = capability_surface ~tool_allow:(Some []) frozen in
  check (list string) "empty tool_allow admits zero built-in descriptors" []
    (model_names empty);
  let operator_only_kept =
    List.exists
      (fun (cap : Masc.Keeper_capability_surface.tool_capability) ->
         Masc.Keeper_tool_descriptor.keeper_model_names cap.descriptor = []
         && cap.availability = Masc.Keeper_capability_surface.Not_model_invocable)
      (Masc.Keeper_capability_surface.tool_capabilities empty)
  in
  check bool "operator-only descriptors remain Not_model_invocable under empty allow" true
    operator_only_kept;
  check bool "unallowed model-visible descriptor is marked Denied_by_profile" true
    (Masc.Keeper_capability_surface.tool_row_availability_for_name empty "Execute"
     = Some Masc.Keeper_capability_surface.Denied_by_profile);
  let focused =
    capability_surface ~tool_allow:(Some [ "Execute"; "Read" ]) frozen
  in
  check (list string) "exact allowlist admits only named descriptors"
    [ "Execute"; "Read" ] (model_names focused);
  let narrowed =
    capability_surface
      ~tool_allow:(Some [ "Execute"; "Read" ])
      ~tool_deny:[ "Execute" ]
      frozen
  in
  check (list string) "tool_deny narrows tool_allow fail-closed"
    [ "Read" ] (model_names narrowed)
;;

(* The list answers only from what the server's own GitHub reader read. *)
let test_open_pull_request_list_needs_a_github_reader () =
  let module Surface = Masc.Keeper_capability_surface in
  let module Pulls = Masc.Repository_pulls in
  let tool = "keeper_pull_requests_list" in
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let frozen = snapshot config [ [] ] in
  let model_names surface =
    Surface.descriptors surface
    |> List.concat_map Masc.Keeper_tool_descriptor.keeper_model_names
  in
  let row surface =
    match Surface.tool_row_availability_for_name surface tool with
    | Some availability -> availability
    | None -> fail "the pull request list has no inventory row"
  in
  let offered = model_names (capability_surface frozen) in
  check bool "the list is a tool a Keeper can be given" true (List.mem tool offered);
  List.iter
    (fun (why, pull_requests_reader) ->
       let surface = capability_surface ~pull_requests_reader frozen in
       check (list string) (why ^ ": the turn keeps every tool") offered
         (model_names surface);
       check bool (why ^ ": the row is active") true (row surface = Surface.Active))
    [ "no refresh has returned yet", None
    ; "the reader can read", Some Pulls.Reader_ready
    ];
  List.iter
    (fun (why, reader) ->
       let surface = capability_surface ~pull_requests_reader:(Some reader) frozen in
       check (list string) (why ^ ": only this tool leaves the turn")
         (List.filter (fun name -> not (String.equal name tool)) offered)
         (model_names surface);
       check bool (why ^ ": the row carries what the reader lacks") true
         (row surface = Surface.Github_reader_not_ready reader);
       let details =
         Yojson.Safe.Util.(Surface.inventory_to_yojson surface |> member "tools"
           |> member "github_reader_not_ready" |> member "details" |> to_list)
       in
       check bool (why ^ ": the inventory identifies the affected tool and reader state") true
         (List.exists (fun entry ->
            Yojson.Safe.Util.(member "name" entry = `String tool
              && Yojson.Safe.equal (member "github_reader" entry) (Pulls.reader_to_yojson reader)))
            details))
    [ "no token file is declared", Pulls.Reader_not_declared
    ; "the declaration is refused", Pulls.Reader_declaration_invalid "a relative path"
    ];
  let denied =
    capability_surface ~tool_deny:[ tool ]
      ~pull_requests_reader:(Some Pulls.Reader_not_declared) frozen
  in
  check bool "a profile that denies the tool is the reason given" true
    (row denied = Surface.Denied_by_profile)
;;


let test_surface_digest_binds_exact_tool_reference () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let surface = capability_surface (snapshot config [ [] ]) in
  let material = Masc.Keeper_capability_surface.digest_material_to_yojson surface in
  let rewrite_reference = function
    | `Assoc candidate_fields ->
      let is_tool =
        match List.assoc_opt "candidate_kind" candidate_fields with
        | Some (`String "ordinary_tool") -> true
        | _ -> false
      in
      if not is_tool
      then `Assoc candidate_fields
      else
        `Assoc
          (List.map
             (fun (field, value) ->
                if not (String.equal field "reference")
                then field, value
                else
                  ( field
                  , match value with
                    | `Assoc reference_fields ->
                      `Assoc
                        (List.map
                           (fun (reference_field, reference_value) ->
                              if String.equal reference_field "capability_id"
                              then reference_field, `String "tampered-capability"
                              else reference_field, reference_value)
                           reference_fields)
                    | other -> other ))
             candidate_fields)
    | other -> other
  in
  let altered_material =
    match material with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (field, value) ->
              if not (String.equal field "candidates")
              then field, value
              else
                ( field
                , match value with
                  | `List (row :: rest) ->
                    let changed_row =
                      match row with
                      | `Assoc row_fields ->
                        `Assoc
                          (List.map
                             (fun (row_field, row_value) ->
                                if String.equal row_field "candidate"
                                then row_field, rewrite_reference row_value
                                else row_field, row_value)
                             row_fields)
                      | other -> other
                    in
                    `List (changed_row :: rest)
                  | other -> other ))
           fields)
    | other -> other
  in
  let altered_digest =
    altered_material
    |> Yojson.Safe.sort
    |> Yojson.Safe.to_string
    |> Agent_core_sha256.digest_string
    |> Agent_core_sha256.to_hex
  in
  check bool "exact Tool reference change changes surface digest" false
    (String.equal (Masc.Keeper_capability_surface.digest surface) altered_digest)
;;

let test_surface_digest_is_path_independent () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let left =
    snapshot ~base_path:"/private/host-a" config
      [ [ candidate ~directory:"release-checklist" instruction_document ] ]
    |> capability_surface
  in
  let right =
    snapshot ~base_path:"/different/host-b" config
      [ [ candidate ~directory:"release-checklist" instruction_document ] ]
    |> capability_surface
  in
  check bool "snapshot revisions retain host-specific scan identity" false
    (Snapshot.equal_snapshot_revision
       (Masc.Keeper_capability_surface.skill_snapshot_revision left)
       (Masc.Keeper_capability_surface.skill_snapshot_revision right));
  check string "logical capability digest ignores host base path"
    (Masc.Keeper_capability_surface.digest left)
    (Masc.Keeper_capability_surface.digest right)
;;

let test_unreadable_public_diagnostics_do_not_enter_digest () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let make_surface ~base_path ~path ~detail =
    snapshot ~base_path config
      [ [ unreadable_candidate ~directory:"broken" ~path ~detail ] ]
    |> capability_surface
  in
  let left =
    make_surface
      ~base_path:"/private/host-a"
      ~path:"/private/host-a/skills/broken/SKILL.md"
      ~detail:"permission denied on host a"
  in
  let right =
    make_surface
      ~base_path:"/different/host-b"
      ~path:"/different/host-b/skills/broken/SKILL.md"
      ~detail:"operation not permitted on host b"
  in
  let public_error surface =
    match Masc.Keeper_capability_surface.skill_capabilities surface with
    | [ capability ] ->
      Yojson.Safe.Util.(
        Masc.Keeper_capability_surface.skill_capability_to_yojson capability
        |> member "error"
        |> member "reason")
    | capabilities ->
      failf "expected one invalid capability, got %d" (List.length capabilities)
  in
  let check_public ~path ~detail surface =
    let error = public_error surface in
    check string "public unreadable path retained" path
      Yojson.Safe.Util.(error |> member "path" |> to_string);
    check string "public unreadable detail retained" detail
      Yojson.Safe.Util.(error |> member "detail" |> to_string)
  in
  check_public
    ~path:"/private/host-a/skills/broken/SKILL.md"
    ~detail:"permission denied on host a"
    left;
  check_public
    ~path:"/different/host-b/skills/broken/SKILL.md"
    ~detail:"operation not permitted on host b"
    right;
  check string "unreadable host diagnostics do not affect digest"
    (Masc.Keeper_capability_surface.digest left)
    (Masc.Keeper_capability_surface.digest right)
;;

let test_duplicate_public_diagnostic_retains_first_directory () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let changed =
    "---\nname: release-checklist\ndescription: Changed.\n---\nchanged body\n"
  in
  let surface =
    snapshot config
      [ [ candidate ~directory:"release-checklist" instruction_document
        ; candidate ~directory:"release-checklist" changed
        ] ]
    |> capability_surface
  in
  let duplicate =
    Masc.Keeper_capability_surface.skill_capabilities surface
    |> List.find_opt (fun capability ->
      capability.Masc.Keeper_capability_surface.availability
      = Masc.Keeper_capability_surface.Invalid_definition)
    |> function
    | Some capability -> capability
    | None -> fail "duplicate invalid capability is absent"
  in
  check string "public duplicate keeps first_directory"
    "release-checklist"
    Yojson.Safe.Util.(
      Masc.Keeper_capability_surface.skill_capability_to_yojson duplicate
      |> member "error"
      |> member "reason"
      |> member "first_directory"
      |> to_string)
;;

let test_surface_digest_changes_with_skill_content_revision () =
  let config = parse_config (config_text (source_row ~id:"only" ~path:"skills")) in
  let changed_document =
    String.concat "\n"
      [ "---"
      ; "name: release-checklist"
      ; "description: Check the release before shipping."
      ; "---"
      ; ""
      ; "# Release checklist"
      ; ""
      ; "Read the exact release artifacts."
      ]
  in
  let surface source_text =
    snapshot config [ [ candidate ~directory:"release-checklist" source_text ] ]
    |> capability_surface
  in
  check bool "exact Skill content revision changes surface digest" false
    (String.equal
       (Masc.Keeper_capability_surface.digest (surface instruction_document))
       (Masc.Keeper_capability_surface.digest (surface changed_document)))
;;

let () =
  run
    "keeper_skill_inventory"
    [ ( "inventory"
      , [ test_case "valid instruction and exact reference" `Quick
            test_valid_instruction_and_exact_reference
        ; test_case "invalid sibling isolation" `Quick
            test_invalid_sibling_isolated_with_digest
        ; test_case "catalog source precedence" `Quick
            test_catalog_status_tracks_source_precedence
        ; test_case "unrestricted inventory is active or not model invocable" `Quick
            test_unrestricted_inventory_is_active_or_not_model_invocable
        ; test_case "operator-only Tool inventory and search" `Quick
            test_operator_only_tool_is_in_inventory_and_search
        ; test_case "complete inventory preserves Agent Core surface" `Quick
            test_complete_inventory_preserves_agent_core_surface
        ; test_case "empty Skill selection" `Quick
            test_empty_selection_makes_valid_skill_operator_only
        ; test_case "a withheld source is not offered" `Quick
            test_a_withheld_source_is_not_offered
        ; test_case "shadowed and invalid Skill availability" `Quick
            test_shadowed_and_invalid_skills_keep_typed_availability
        ; test_case "duplicate-name search keeps exact refs" `Quick
            test_search_keeps_duplicate_exact_skill_references
        ; test_case "literal names and explicit search expressions" `Quick
            test_literal_and_expression_search
        ; test_case "literal words find and rank" `Quick
            test_literal_words_find_and_rank
        ; test_case "exact names precede description matches" `Quick
            test_exact_literal_name_precedes_description_hits
        ; test_case "outside Tool and Skill search" `Quick
            test_search_includes_outside_tool_and_skill
        ; test_case "invalid Skill search isolation" `Quick
            test_invalid_skill_search_is_isolated
        ; test_case "search has no cutoff" `Quick
            test_search_returns_every_fts_hit_without_cutoff
        ; test_case "surface digest binds exact Tool schema" `Quick
            test_surface_digest_binds_exact_tool_input_schema
        ; test_case "surface digest binds exact Tool reference" `Quick
            test_surface_digest_binds_exact_tool_reference
        ; test_case "Lane Add-on surface binds installation and deny" `Quick
            test_lane_addon_surface_binds_incarnation_and_deny
        ; test_case
            "a Keeper without one machine keeps the other"
            `Quick
            test_a_keeper_without_one_machine_keeps_the_other
        ; test_case "tool deny removes descriptors from surface" `Quick
            test_tool_deny_removes_descriptors_from_surface
        ; test_case "tool allow narrows descriptors and composes with deny" `Quick
            test_tool_allow_narrows_descriptors_and_composes_with_deny
        ; test_case "the open pull request list needs a GitHub reader" `Quick
            test_open_pull_request_list_needs_a_github_reader
        ; test_case "surface digest is path independent" `Quick
            test_surface_digest_is_path_independent
        ; test_case "unreadable diagnostics stay public only" `Quick
            test_unreadable_public_diagnostics_do_not_enter_digest
        ; test_case "duplicate diagnostic keeps first directory" `Quick
            test_duplicate_public_diagnostic_retains_first_directory
        ; test_case "Skill content revision changes surface digest" `Quick
            test_surface_digest_changes_with_skill_content_revision
        ; test_case "available list follows the config state" `Quick
            test_available_list_follows_the_config_state

] )
    ]
;;
