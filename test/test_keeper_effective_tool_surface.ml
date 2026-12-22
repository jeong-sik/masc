open Alcotest
open Masc

let instruction_skill ?(description = "Read these instructions before working.") name =
  Printf.sprintf
    {|---
name: %s
description: %s
---

Use the repository's focused validation wrapper.
|}
    name description
;;

(* [skills_lines] are written under [skills], above the first source table. *)
let configured_snapshot ?(skills_lines = "") ~source_id ~anchor ~path documents =
  let config_text =
    Printf.sprintf
      "[skills]\nresource-read-max-bytes = 16384\n%s[[skills.sources]]\nid = %S\nanchor = %S\npath = %S\naccess = \"read-only\"\n"
      skills_lines
      source_id
      anchor
      path
  in
  let config =
    match Skill_source_config.parse_text config_text with
    | Ok config -> config
    | Error _ -> fail "external Skill source fixture config was rejected"
  in
  let source =
    match config.Skill_source_config.sources with
    | [ source ] -> source
    | _ -> fail "external Skill fixture did not contain exactly one source"
  in
  let resolved =
    Skill_source_config.resolve ~base_path:"/workspace" ~user_home:None source
  in
  let scan : Skill_catalog_snapshot.source_scan =
    { source = resolved
    ; observation =
        Skill_catalog_snapshot.Source_ready
          { resolved_path = path; candidates = List.length documents }
    ; candidates =
        List.map
          (fun (directory, source_text) ->
             Skill_catalog_snapshot.Candidate_document { directory; source_text })
          documents
    }
  in
  let snapshot =
    match Skill_catalog_snapshot.configured ~config [ scan ] with
    | Ok snapshot -> snapshot
    | Error _ -> fail "external Skill snapshot fixture was rejected"
  in
  snapshot
;;

let skill_snapshot_with_description ?skills_lines description =
  configured_snapshot
    ?skills_lines
    ~source_id:"fixture-catalog"
    ~anchor:"base-path"
    ~path:"skills"
    [ "guide", instruction_skill ~description "guide" ]
;;

let default_description = "Read these instructions before working."

let skill_snapshot ?skills_lines () =
  skill_snapshot_with_description ?skills_lines default_description
;;

let names_and_descriptions_line = "available-list = \"names-and-descriptions\"\n"

let reference_by_name snapshot name =
  match Skill_catalog_snapshot.find_effective_by_name snapshot name with
  | Some entry -> Skill_catalog_snapshot.entry_reference entry
  | None -> failf "fixture Skill %S is absent" name
;;

let instruction_entries snapshot references =
  let catalog, _ = Keeper_skill_catalog.of_snapshot snapshot in
  Keeper_instruction_skill.instruction_skills_of_catalog catalog
  |> List.filter (fun (skill : Keeper_instruction_skill.instruction_skill) ->
       List.exists (Skill_reference.equal skill.reference) references)
;;

let names (surface : Keeper_effective_tool_surface.t) =
  surface.tools
  |> List.map (fun (tool : Keeper_effective_tool_surface.tool) -> tool.name)
  |> List.sort String.compare
;;

(* The trailing unit is what lets [?snapshot] be left out. Without it every
   argument is labelled, nothing marks the application as finished, and each
   call reads as a function still waiting for the optional rather than as
   the result it is used as. *)
let project
      ?(snapshot = skill_snapshot ())
      ?(skills_left_out = [])
      ?(skill_names = None)
      ~native_posture
      ()
  =
  Keeper_effective_tool_surface.For_testing.project
    ~keeper_name:"fixture"
    ~runtime_id:"fixture.runtime"
    ~official_client_kind:"codex"
    ~tool_delivery:Keeper_effective_tool_surface.Tools_delivered
    ~native_posture:(Some native_posture)
    ~tool_deny:[]
    ~sandbox_profile:Masc.Keeper_types_profile.Docker
    ~skill_names
    ~current_task_id:(Some "task-001")
    ~skills_left_out
    ~tool_authority:None
    ~skill_snapshot:snapshot
;;

let test_skill_name_selection_is_structured_and_filters_the_catalog () =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let snapshot =
    configured_snapshot
      ~source_id:"fixture-catalog"
      ~anchor:"base-path"
      ~path:"skills"
      [ "guide", instruction_skill "guide"
      ; "unnamed", instruction_skill "unnamed"
      ]
  in
  let unnamed = reference_by_name snapshot "unnamed" in
  let selected =
    match
      project
        ~snapshot
        ~skill_names:(Some [ "guide"; "missing" ])
        ~native_posture:Runtime_native_tools.Native_read
        ()
    with
    | Ok surface -> surface
    | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
  in
  check int "one selected instruction" 1 (List.length selected.instruction_skills);
  check bool "the Skill outside the configured names is filtered" false
    (List.exists (Skill_reference.equal unnamed) selected.instruction_skills);
  let json = Keeper_effective_tool_surface.to_yojson (Available selected) in
  check string
    "operator projection does not claim to be a frozen executed turn"
    "computed_current"
    Yojson.Safe.Util.(member "projection_basis" json |> to_string);
  check string
    "selection mode"
    "names"
    Yojson.Safe.Util.(member "skill_selection" json |> member "mode" |> to_string);
  check (list string)
    "configured names"
    [ "guide"; "missing" ]
    Yojson.Safe.Util.(member "skill_selection" json |> member "names" |> to_list |> List.map to_string);
  let unavailable = Yojson.Safe.Util.(member "unavailable_skill_names" json |> to_list) in
  check int "one structured unavailable name" 1 (List.length unavailable);
  (match unavailable with
   | [ value ] ->
     check string "unavailable name" "missing" Yojson.Safe.Util.(member "name" value |> to_string);
     check string
       "unavailable reason"
       "not_in_turn_skill_catalog"
       Yojson.Safe.Util.(member "reason" value |> to_string)
   | _ -> fail "unavailable name projection changed shape");
  let selected_reasons =
    Yojson.Safe.Util.(member "skill_profiles" json |> to_list)
    |> List.concat_map (fun profile ->
         Yojson.Safe.Util.(member "load_reasons" profile |> to_list)
         |> List.map (fun reason ->
              Yojson.Safe.Util.(member "kind" reason |> to_string)))
  in
  check (list string)
    "configured Keeper profile is the exact load reason"
    [ "keeper_profile" ]
    selected_reasons;
  let none =
    match
      project
        ~snapshot
        ~skill_names:(Some [])
        ~native_posture:Runtime_native_tools.Native_read
        ()
    with
    | Ok surface -> surface
    | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
  in
  check int "explicit empty has no instruction Skills" 0 (List.length none.instruction_skills)
;;

let test_projection_names_equal_turn_surface_authority () =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let snapshot = skill_snapshot ~skills_lines:names_and_descriptions_line () in
  let guide_reference = reference_by_name snapshot "guide" in
  match
    project
      ~snapshot
      ~skill_names:None
      ~native_posture:Runtime_native_tools.Native_read
      ()
  with
  | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
  | Ok surface ->
    let descriptors = Keeper_tool_descriptor.model_visible_descriptors () in
    let catalog, diagnostics = Keeper_skill_catalog.of_snapshot snapshot in
    check int "snapshot projection diagnostics" 0 (List.length diagnostics);
    let expected =
      Keeper_run_tools_setup.expected_model_tool_names
        ~identity_names:[]
        ~skill_catalog:catalog
        ~model_visible_descriptors:descriptors
        ()
    in
    check (list string) "projection and turn setup names are identical"
      expected (names surface);
    check string
      "instruction skill is exact"
      (Skill_reference.list_to_yojson [ guide_reference ] |> Yojson.Safe.to_string)
      (Skill_reference.list_to_yojson surface.instruction_skills
       |> Yojson.Safe.to_string);
    check bool "instruction reader provenance exists" true
      (List.exists
         (fun (tool : Keeper_effective_tool_surface.tool) ->
            String.equal tool.name "keeper_skill"
            && tool.origin = Keeper_effective_tool_surface.Instruction_skill)
         surface.tools);
    check bool "official client digest exists" true
      (Option.is_some surface.tool_surface_sha256);
    check bool "whole tool surface bytes are measured" true
      (surface.tool_surface_bytes > 0);
    check bool "Skill tool bytes are a strict subset" true
      (surface.skill_tool_surface_bytes > 0
       && surface.skill_tool_surface_bytes < surface.tool_surface_bytes);
    check bool "Skill bodies are measured" true
      (surface.skill_body_bytes > 0);
    check bool "Skill discovery total is measured" true
      (surface.skill_discovery_bytes > 0);
    let json = Keeper_effective_tool_surface.to_yojson (Available surface) in
    let profile_reasons =
      Yojson.Safe.Util.(member "skill_profiles" json |> to_list)
      |> List.map (fun profile ->
           Yojson.Safe.Util.(member "load_reasons" profile |> to_list)
           |> List.map (fun reason ->
                Yojson.Safe.Util.(member "kind" reason |> to_string)))
    in
    check (list (list string))
      "the exact load reason is the catalog default"
      [ [ "catalog_default" ] ]
      profile_reasons;
    (match surface.skill_profiles with
     | [ instruction ] ->
       check string "instruction activation" "on_demand"
         (Keeper_skill_observability.execution_label instruction.surface);
       check (option int) "shared instruction schema is not double-counted" None
         instruction.tool_schema_bytes
     | profiles -> failf "expected one instruction Skill profile, got %d" (List.length profiles));
    check (option int) "resource bound follows frozen snapshot"
      (Some Skill_source_config.skill_file_max_bytes)
      surface.skill_resource_read_max_bytes;
    check string
      "surface names the frozen Skill snapshot"
      (Skill_catalog_snapshot.snapshot_revision snapshot
       |> Skill_catalog_snapshot.snapshot_revision_to_string)
      (Skill_catalog_snapshot.snapshot_revision_to_string
         surface.skill_snapshot_revision);
    let instruction_entries = instruction_entries snapshot [ guide_reference ] in
    let tool =
      Keeper_instruction_skill.instruction_skill_schema_tool
        ~available_list:Skill_source_config.Names_and_descriptions
        ~instruction_skills:instruction_entries |> Result.get_ok
    in
    (
       check string "projection carries the exact Available list"
         (Keeper_instruction_skill.instruction_skill_description
            ~available_list:Skill_source_config.Names_and_descriptions
            instruction_entries)
         tool.schema.description;
       (* The line carries what a call needs and stops there: the name. The
          source and package printed on every row were what a call got wrong --
          48 of 56 refused calls wrote the right name beside another source or
          package (2026-11-21..27) -- and a call no longer has to write them. *)
       let contains needle text =
         let needle_length = String.length needle in
         let rec search index =
           index + needle_length <= String.length text
           && (String.equal (String.sub text index needle_length) needle
               || search (index + 1))
         in
         search 0
       in
       check bool "a row starts with the name" true
         (contains
            ("\n" ^ guide_reference.Skill_reference.identity.Skill_reference.name ^ ": ")
            tool.schema.description);
       check bool "the Available line drops the source and package" false
         (contains
            (Skill_reference.identity_to_yojson guide_reference.Skill_reference.identity
             |> Yojson.Safe.to_string)
            tool.schema.description);
       check bool "the Available line drops the revision" false
         (contains
            (Skill_reference.content_revision_to_string
               guide_reference.Skill_reference.content_revision)
            tool.schema.description);
       let input_schema =
         match tool.schema.input_schema with
         | Some input_schema -> input_schema
         | None -> fail "keeper_skill omitted its required input schema"
       in
       let required =
         input_schema
         |> Yojson.Safe.Util.member "required"
         |> Yojson.Safe.Util.to_list
         |> List.map Yojson.Safe.Util.to_string
       in
       (* The identity is required; the revision is not. Requiring it meant the
          caller had to type a 64-hex digest nothing outside this tool's own
          Available list hands them. Omitted, the turn's frozen list decides — the same list a
          spelled-out revision is matched against, so dropping it reaches
          nothing new. *)
       check (list string) "identity is required, the revision is not"
         [ "identity" ] required;
       check bool "the revision is still an accepted field" true
         (input_schema
          |> Yojson.Safe.Util.member "properties"
          |> Yojson.Safe.Util.member "content_revision"
          <> `Null);
       (* A bare top-level name is still not the input shape: the name goes
          inside [identity], beside the source and package that tell two
          same-named Skills apart when one list holds both. *)
       check bool "name-only input is absent" true
         (input_schema
          |> Yojson.Safe.Util.member "properties"
          |> Yojson.Safe.Util.member "name"
          = `Null))
;;

(* Verify that the surface's JSON serialization writes the expected origin kind
   for every projected tool. *)
let test_every_tool_row_writes_its_origin_kind () =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let surface =
    match
      Keeper_effective_tool_surface.For_testing.project
        ~keeper_name:"fixture"
        ~runtime_id:"fixture.runtime"
        ~official_client_kind:"codex"
        ~tool_delivery:Keeper_effective_tool_surface.Tools_delivered
        ~tool_deny:[]
        ~sandbox_profile:Masc.Keeper_types_profile.Docker
        ~native_posture:None
        ~skill_names:None
        ~current_task_id:None
        ~skills_left_out:[]
        ~tool_authority:None
        ~skill_snapshot:(skill_snapshot ())
    with
    | Ok surface -> surface
    | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
  in
  let expected =
    List.map
      (fun (tool : Keeper_effective_tool_surface.tool) ->
         ( tool.name
         , match tool.origin with
           | Keeper_effective_tool_surface.Descriptor -> "descriptor"
           | Instruction_skill -> "instruction_skill" ))
      surface.tools
  in
  check bool "the fixture carries a descriptor" true
    (List.exists (fun (_, kind) -> String.equal kind "descriptor") expected);
  let wire = Keeper_effective_tool_surface.to_yojson (Available surface) in
  let open Yojson.Safe.Util in
  let actual =
    wire |> member "tools" |> to_list
    |> List.map (fun row ->
      let name = row |> member "name" |> to_string in
      let kind = row |> member "origin" |> member "kind" |> to_string in
      (name, kind))
  in
  check bool "every tool serializes to the exact origin written by the surface" true
    (actual = expected)

let test_instruction_skill_without_read_is_admitted () =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let snapshot = skill_snapshot () in
  let guide_reference = reference_by_name snapshot "guide" in
  match
    project
      ~snapshot
      ~native_posture:Runtime_native_tools.Native_read
      ()
  with
  | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
  | Ok surface ->
    check string
      "exact instruction reference is admitted"
      (Skill_reference.list_to_yojson [ guide_reference ] |> Yojson.Safe.to_string)
      (Skill_reference.list_to_yojson surface.instruction_skills
       |> Yojson.Safe.to_string);
    check bool "dedicated reader is present" true
      (List.exists (String.equal "keeper_skill") (names surface))
;;

(* The description reaches the tool surface only when the workspace lists
   descriptions, so this fixture asks for them. *)
let test_instruction_description_changes_digest () =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let project_description description =
    let snapshot =
      skill_snapshot_with_description ~skills_lines:names_and_descriptions_line description
    in
    project
      ~snapshot
      ~native_posture:Runtime_native_tools.Native_read
      ()
  in
  match project_description "first contract", project_description "second contract" with
  | Ok left, Ok right ->
    check bool "instruction description participates in digest" true
      (left.tool_surface_sha256 <> right.tool_surface_sha256)
  | Error error, _ | _, Error error ->
    fail (Keeper_effective_tool_surface.projection_error_to_string error)
;;

(* The workspace's [skills] available-list reaches the tool surface a turn
   freezes: the same Skill costs exactly its ": description" more when
   descriptions are listed, and the digest an official client session keys on
   moves with it. *)
let test_available_list_reaches_the_tool_surface () =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let project_with skills_lines =
    let snapshot = skill_snapshot ?skills_lines () in
    match
      project
        ~snapshot
        ~native_posture:Runtime_native_tools.Native_read
        ()
    with
    | Ok surface -> surface
    | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
  in
  let names_only = project_with (Some "available-list = \"names\"\n") in
  let absent = project_with None in
  let with_descriptions = project_with (Some names_and_descriptions_line) in
  check int
    "an absent key lists names like \"names\""
    names_only.skill_tool_surface_bytes
    absent.skill_tool_surface_bytes;
  check int
    "descriptions cost exactly \": \" and the description"
    (String.length (": " ^ default_description))
    (with_descriptions.skill_tool_surface_bytes - names_only.skill_tool_surface_bytes);
  check bool
    "the tool surface digest follows the list shape"
    true
    (names_only.tool_surface_sha256 <> with_descriptions.tool_surface_sha256)
;;

(* Skills are listed only with a list setting from the same frozen snapshot;
   Skills without one are an error, never a default. *)
let test_listing_needs_the_setting () =
  let snapshot = skill_snapshot () in
  let rows = instruction_entries snapshot [ reference_by_name snapshot "guide" ] in
  check bool "no Skill and no setting lists nothing" true
    (match Keeper_instruction_skill.listing ~available_list:None [] with
     | Ok None -> true
     | Ok (Some _) | Error _ -> false);
  check bool "no Skill with a setting lists nothing" true
    (match
       Keeper_instruction_skill.listing
         ~available_list:(Some Skill_source_config.Names)
         []
     with
     | Ok None -> true
     | Ok (Some _) | Error _ -> false);
  check bool "Skills with a setting are listed in that shape" true
    (match
       Keeper_instruction_skill.listing
         ~available_list:(Some Skill_source_config.Names_and_descriptions)
         rows
     with
     | Ok (Some (Skill_source_config.Names_and_descriptions, listed)) -> listed == rows
     | Ok (Some (Skill_source_config.Names, _)) | Ok None | Error _ -> false);
  check bool "Skills without a setting are the missing-setting error" true
    (match Keeper_instruction_skill.listing ~available_list:None rows with
     | Error error -> error = Keeper_instruction_skill.available_list_missing
     | Ok _ -> false)
;;

let test_available_list_row_shape () =
  let snapshot = skill_snapshot () in
  let rows = instruction_entries snapshot [ reference_by_name snapshot "guide" ] in
  let description available_list =
    Keeper_instruction_skill.instruction_skill_description ~available_list rows
  in
  check bool
    "names end the description at the name"
    true
    (String.ends_with
       ~suffix:"\n\nAvailable:\nguide"
       (description Skill_source_config.Names));
  check bool
    "names and descriptions end it with the one-line description"
    true
    (String.ends_with
       ~suffix:("\n\nAvailable:\nguide: " ^ default_description)
       (description Skill_source_config.Names_and_descriptions))
;;

(* A document the catalog could not read reaches the surface that answers
   "what can this Keeper call". Left off it, the skill is simply absent, and
   absence with nothing beside it reads as a skill nobody wrote rather than
   one that did not load -- which is how yesterday's outage looked from the
   operator's side once it stopped being fatal. *)
let test_left_out_skills_reach_the_surface () =
  match
    project
      ~skills_left_out:[ "not-a-policy: skill \"not-a-policy\": unsupported" ]
      ~skill_names:None
      ~native_posture:Runtime_native_tools.Native_read
      ()
  with
  | Error error -> Alcotest.fail (Keeper_effective_tool_surface.projection_error_to_string error)
  | Ok surface ->
    Alcotest.(check (list string))
      "the surface carries what was left out"
      [ "not-a-policy: skill \"not-a-policy\": unsupported" ]
      surface.Keeper_effective_tool_surface.skills_left_out;
    (* And a workspace with nothing left out gains nothing: a row drawn on
       every turn stops being read. *)
    (match
       project ~native_posture:Runtime_native_tools.Native_read ()
     with
     | Error error -> Alcotest.fail (Keeper_effective_tool_surface.projection_error_to_string error)
     | Ok clean ->
       Alcotest.(check (list string)) "and says nothing when there is nothing"
         [] clean.Keeper_effective_tool_surface.skills_left_out)
;;

(* A Skill the snapshot holds but the catalog cannot project (here a blank
   instruction body) is named in the left-out list the renderers draw, while a
   valid >16 KiB Skill body is projected without refusal. *)
let test_unprojectable_skill_is_left_out () =
  let oversized =
    Printf.sprintf
      "---\nname: huge\ndescription: Large valid fixture.\n---\n\n%s"
      (String.make (Common.max_tool_result_wire_bytes + 1) 'x')
  in
  let blank = "---\nname: blank\ndescription: Blank fixture.\n---\n\n   " in
  let snapshot =
    configured_snapshot
      ~source_id:"fixture-catalog"
      ~anchor:"base-path"
      ~path:"skills"
      [ "guide", instruction_skill "guide"; "huge", oversized; "blank", blank ]
  in
  let huge = reference_by_name snapshot "huge" in
  let blank_ref = reference_by_name snapshot "blank" in
  match project ~snapshot ~native_posture:Runtime_native_tools.Native_read () with
  | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
  | Ok surface ->
    check bool "the oversized Skill is projected" true
      (List.exists (Skill_reference.equal huge) surface.instruction_skills);
    check bool "the blank Skill is not projected" false
      (List.exists (Skill_reference.equal blank_ref) surface.instruction_skills);
    check (list string) "the left-out list names the blank Skill and its catalog error"
      [ Printf.sprintf "%s: %s"
          (Skill_catalog_snapshot.identity_to_yojson blank_ref.Skill_reference.identity
           |> Yojson.Safe.to_string)
          (Keeper_skill_catalog.error_to_string
             (Keeper_skill_catalog.Body_blank { skill = "blank" }))
      ]
      surface.skills_left_out
;;

let test_global_instruction_is_present_in_receipt () =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let snapshot = skill_snapshot () in
  match
    project
      ~snapshot
      ~native_posture:Runtime_native_tools.Native_read
      ()
  with
  | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
  | Ok surface ->
    check string
      "global instruction receipt is exact"
      (Skill_reference.list_to_yojson
         [ reference_by_name snapshot "guide" ]
       |> Yojson.Safe.to_string)
      (Skill_reference.list_to_yojson surface.instruction_skills
      |> Yojson.Safe.to_string)
;;

let test_runtime_capability_suppression_is_explicit_and_empty () =
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let skill_snapshot = skill_snapshot () in
  match
    Keeper_effective_tool_surface.For_testing.project
      ~keeper_name:"fixture"
      ~runtime_id:"fixture.runtime"
      ~official_client_kind:"agent_core"
      ~tool_delivery:
        Keeper_effective_tool_surface.Tools_suppressed_runtime_unsupported
            ~tool_deny:[]
            ~sandbox_profile:Masc.Keeper_types_profile.Docker
~native_posture:None
      ~skill_names:None
      ~current_task_id:(Some "task-001")
      ~skills_left_out:[]
      ~tool_authority:None
      ~skill_snapshot
  with
  | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
  | Ok surface ->
    check (list string) "no tool reaches the model" [] (names surface);
    check int "instruction tool is not readable" 0
      (List.length surface.instruction_skills);
    let open Yojson.Safe.Util in
    let delivery =
      Keeper_effective_tool_surface.to_yojson (Available surface)
      |> member "tool_delivery"
    in
    check string "typed status" "suppressed"
      (delivery |> member "status" |> to_string);
    check string "typed reason" "runtime_tools_unsupported"
      (delivery |> member "reason" |> to_string)
;;

(* A projection with no captured turn prepares the catalog itself and records
   one retained surface for it, under the snapshot it projected. *)
let test_fresh_projection_reports_one_retained_surface () =
  Eio_main.run @@ fun _ ->
  let module O = Keeper_skill_preparation_observation in
  let snapshot = skill_snapshot () in
  let reports = ref [] in
  (match
     O.capture ~on_report:(fun report -> reports := report :: !reports) (fun () ->
       project ~snapshot ~native_posture:Runtime_native_tools.Native_read ())
   with
   | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
   | Ok surface ->
     check bool "the global Skill reaches the surface" true
       (List.exists
          (Skill_reference.equal (reference_by_name snapshot "guide"))
          surface.instruction_skills));
  let report =
    match !reports with
    | [ report ] -> report
    | _ -> fail "one surface report expected"
  in
  check bool "the projection reports a returned capture" true
    (report.coverage = O.Fiber_capture && report.outcome = O.Returned);
  let retained =
    List.filter
      (fun (sample : O.sample) -> sample.component = O.Retained_turn_surface)
      report.samples
  in
  check int "one retained surface for the projection" 1 (List.length retained);
  List.iter
    (fun (sample : O.sample) ->
       check bool "the retained surface names the projected snapshot" true
         (sample.snapshot_revision = Skill_catalog_snapshot.snapshot_revision snapshot
          && sample.outcome = O.Returned
          && sample.decision = Some O.Reused))
    retained
;;

let[@inline never] unowned_addon_generation tool =
  let owner = Lane_addon_tool_export.create_owner ~instance_id:"same-fixture-id" in
  let export = Lane_addon_tool_export.create ~owner ~tool in
  let descriptor = Keeper_lane_addon_descriptor.create export in
  let owner_weak = Weak.create 1 and export_weak = Weak.create 1 and descriptor_weak = Weak.create 1 in
  Weak.set owner_weak 0 (Some owner);
  Weak.set export_weak 0 (Some export);
  Weak.set descriptor_weak 0 (Some descriptor);
  owner_weak,export_weak,descriptor_weak
;;

let test_addon_factory_ownership_survives_concurrency_and_releases_retired_inputs () =
  let tool = match Mcp_protocol.Mcp_types.tool_of_yojson
      (`Assoc ["name",`String "fixture_owned_machine";"inputSchema",`Assoc ["type",`String "object"]]) with
    | Ok tool -> tool | Error detail -> fail detail in
  let owner = Lane_addon_tool_export.create_owner ~instance_id:"same-fixture-id" in
  let ready = Semaphore.Counting.make 0 and start = Semaphore.Counting.make 0 in
  let build () =
    Semaphore.Counting.release ready;
    Semaphore.Counting.acquire start;
    Keeper_lane_addon_descriptor.create (Lane_addon_tool_export.create ~owner ~tool) in
  let left = Domain.spawn build and right = Domain.spawn build in
  Semaphore.Counting.acquire ready;
  Semaphore.Counting.acquire ready;
  Semaphore.Counting.release start;
  Semaphore.Counting.release start;
  let left = Domain.join left and right = Domain.join right in
  check bool "concurrent observations publish one canonical descriptor" true (left == right);
  let dead_owner,dead_export,dead_descriptor = unowned_addon_generation tool in
  Gc.full_major ();
  check bool "owned inputs survive collection of temporary key containers" true
    (left == Keeper_lane_addon_descriptor.create (Lane_addon_tool_export.create ~owner ~tool));
  check bool "unowned generation is not kept by its cached export" false (Weak.check dead_owner 0);
  check bool "unowned export is not kept by its cached descriptor" false (Weak.check dead_export 0);
  check bool "factory issuance does not retain a retired descriptor" false (Weak.check dead_descriptor 0)
;;

let test_masc_disabled_withholds_all_tools_and_skills () =
  let snapshot =
    configured_snapshot ~source_id:"masc-disabled-skills" ~anchor:"absolute"
      ~path:"/srv/masc-disabled-skills"
      [ "guide", instruction_skill "guide" ]
  in
  let project_with masc_tools =
    match
      Keeper_effective_tool_surface.For_testing.project_with_masc_tools
        ~masc_tools
        ~keeper_name:"person-keeper" ~runtime_id:"account.claude" ~skills_left_out:[]
        ~official_client_kind:"agent_core"
        ~tool_delivery:Keeper_effective_tool_surface.Tools_delivered
        ~native_posture:None ~tool_deny:[] ~sandbox_profile:Keeper_types_profile.Docker
        ~skill_names:None ~current_task_id:None
        ~tool_authority:None ~skill_snapshot:snapshot
    with
    | Ok surface -> surface
    | Error error -> fail (Keeper_effective_tool_surface.projection_error_to_string error)
  in
  let enabled_surface = project_with Keeper_masc_tools.Full in
  check bool "masc_enabled=true marks masc_enabled true" true enabled_surface.masc_enabled;
  check bool "masc_enabled=true exposes tools" true (enabled_surface.tools <> []);
  let disabled_surface = project_with Keeper_masc_tools.No_tools in
  check bool "masc_enabled=false marks masc_enabled false" false disabled_surface.masc_enabled;
  check (list string) "masc_enabled=false exposes zero tools" []
    (names disabled_surface);
  check int "masc_enabled=false emits zero instruction skills" 0
    (List.length disabled_surface.instruction_skills);
  check int "masc_enabled=false yields zero tool_surface_bytes" 0 disabled_surface.tool_surface_bytes;
  check int "masc_enabled=false yields zero skill_tool_surface_bytes" 0
    disabled_surface.skill_tool_surface_bytes;
  (* A person's Keeper: the three Board reads, and no Skill although the
     snapshot has one. *)
  let board_surface = project_with Keeper_masc_tools.Board_reads in
  check (list string) "Board_reads is exactly the three reads"
    [ "masc_board_list"; "masc_board_post_get"; "masc_board_search" ]
    (List.sort String.compare (names board_surface));
  check int "Board_reads offers no instruction skill" 0
    (List.length board_surface.instruction_skills)
;;

let test_lane_approval_posture () =
  let open Runtime_native_tools in
  let project = function
    | "reader" -> Some Native_read
    | "writer" -> Some Native_full
    | "disabled" -> Some Native_none
    | "api" -> None
    | id -> failf "unexpected projection of %s" id
  in
  let expect label first rest expected =
    let surface = Keeper_effective_tool_surface.For_testing.lane_approval_surface
        ~declared_servers:false ~first:(first, false) ~project:(fun id -> project id, false) rest in
    check string label (to_string expected) (to_string surface.strongest_posture)
  in
  expect "API first, official spare" None ["reader"; "writer"; "unused"] Native_full;
  expect "read first, official spare" (Some Native_read) ["api"; "writer"] Native_full;
  expect "full first" (Some Native_full) ["unused"] Native_full;
  expect "read survives disabled spare" (Some Native_read) ["disabled"; "api"] Native_read;
  expect "only API" None ["api"] Native_none;
  let direct ~declared_servers first rest =
    let surface = Keeper_effective_tool_surface.For_testing.lane_approval_surface
        ~declared_servers ~first ~project:(fun id -> project id, id = "reader") rest in
    surface.direct_mcp
  in
  check bool "direct servers on the current client" true
    (direct ~declared_servers:true (Some Native_none, true) []);
  check bool "direct servers on a runnable spare" true
    (direct ~declared_servers:true (None, false) ["disabled"; "reader"]);
  check bool "a full head still checks a spare for direct servers" true
    (direct ~declared_servers:true (Some Native_full, false) ["reader"; "unused"]);
  check bool "no eligible client takes the servers" false
    (direct ~declared_servers:true (None, false) ["api"; "disabled"]);
  check bool "a declared client alone does not invent a server" false
    (direct ~declared_servers:false (Some Native_none, true) ["reader"])
;;

let () =
  Alcotest.run
    "keeper effective tool surface"
    [ ( "projection"
      , [ test_case "Add-on factory ownership survives concurrency and releases retired inputs" `Quick
            test_addon_factory_ownership_survives_concurrency_and_releases_retired_inputs
        ; test_case "names equal turn setup authority" `Quick
            test_projection_names_equal_turn_surface_authority
        ; test_case "Skill names filter the catalog and expose unavailable" `Quick
            test_skill_name_selection_is_structured_and_filters_the_catalog
        ; test_case "unprojectable Skill is left out" `Quick
            test_unprojectable_skill_is_left_out
        ; test_case "every tool row writes its origin kind" `Quick
            test_every_tool_row_writes_its_origin_kind
        ; test_case "instruction skill does not require Read" `Quick
            test_instruction_skill_without_read_is_admitted
        ; test_case "left out skills reach the surface" `Quick
            test_left_out_skills_reach_the_surface
        ; test_case "instruction description changes digest" `Quick
            test_instruction_description_changes_digest
        ; test_case "available list reaches the tool surface" `Quick
            test_available_list_reaches_the_tool_surface
        ; test_case "available list row shape" `Quick test_available_list_row_shape
        ; test_case "listing needs the setting" `Quick test_listing_needs_the_setting
        ; test_case "global instruction is present in receipt" `Quick
            test_global_instruction_is_present_in_receipt
        ; test_case "approval covers every runnable spare" `Quick test_lane_approval_posture
        ; test_case "runtime capability suppression is explicit and empty" `Quick
            test_runtime_capability_suppression_is_explicit_and_empty
        ; test_case "fresh projection reports one retained surface" `Quick
            test_fresh_projection_reports_one_retained_surface
        ; test_case "masc_enabled false withholds all descriptors and skills" `Quick
            test_masc_disabled_withholds_all_tools_and_skills
        
] )
    ]
;;
