open Alcotest
open Test_keeper_tool_dispatch_runtime_fixture

module KET = Masc.Keeper_tool_dispatch_runtime

module KTE = Masc.Keeper_tool_execution
module KES = Masc.Keeper_tool_shared_runtime
module KTD = Masc.Keeper_tool_descriptor

module Workspace = Masc.Workspace

(* #26648: [cleanup_dir] must unlink symlinks instead of following them. The
   fixture leaves a live directory link ([escape-link], created by the visible
   cwd projection case) under the swept root. A following cleanup enumerated
   the link target, deleted its entries, then failed its rmdir with ENOTDIR,
   and [try rm path with _ -> ()] hid that — so the cleanup stopped halfway and
   the case still ended green, leaking a temp tree on every run.

   Two shapes pin the behaviour, and the target's contents pin the blast
   radius: following the link empties [outside], unlinking it leaves the target
   alone. [dangling] covers the second half of the old guard —
   [Sys.file_exists] reads false for a dangling link, so the old code skipped
   it and the parent rmdir tripped over the leftover entry. *)
let test_cleanup_dir_unlinks_symlinks_without_following () =
  let outside = Filename.temp_file "cleanup-dir-outside-" "" in
  Sys.remove outside;
  Unix.mkdir outside 0o755;
  let keep = Filename.concat outside "keep.txt" in
  let oc = open_out keep in
  output_string oc "x";
  close_out oc;
  let root = Filename.temp_file "cleanup-dir-root-" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let nested = Filename.concat root "nested" in
  Unix.mkdir nested 0o755;
  Unix.symlink outside (Filename.concat root "dir_link");
  Unix.symlink (Filename.concat nested "missing") (Filename.concat root "dangling");
  Fun.protect
    ~finally:(fun () -> try cleanup_dir outside with _ -> ())
    (fun () ->
      cleanup_dir root;
      check bool "a tree holding a directory link is fully removed" false
        (Sys.file_exists root);
      check bool "the link target still exists" true (Sys.file_exists outside);
      check bool "the link target's entries are untouched" true
        (Sys.file_exists keep))
;;

let json_list_contains name = function
  | `List values ->
      List.exists
        (function
          | `String value -> String.equal value name
          | _ -> false)
        values
  | _ -> false

(* #31728 removed the per-keeper tool surface, and with it the descriptor's
   tool group -- every name used to be filed under board/fs/memory/... and
   there is no such field any more. The list therefore says which names the
   model can call, and the group axis is gone rather than collapsed into one
   constant key. Absence is checked against the whole payload, not against a
   group that no longer exists, because a lookup on a missing key answers
   "not there" for every name and proves nothing. *)
let test_keeper_tools_list_names_the_model_visible_tools () =
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  let list_result =
    Masc.Keeper_tool_in_process_runtime.handle_tools_list
      ~capability_surface
      ~args:(`Assoc [])
      ()
  in
  let active_names =
    Yojson.Safe.Util.(
      parse_json list_result.KTE.raw_output
      |> member "tools"
      |> member "active"
      |> to_list)
    |> List.map (fun row -> Yojson.Safe.Util.(row |> member "name" |> to_string))
  in
  let names name = List.mem name active_names in
  let is_model_visible name =
    List.exists
      (fun (s : Masc_domain.tool_schema) -> String.equal s.name name)
      (Masc.Keeper_tool_policy.keeper_model_tool_schemas ())
  in
  check bool "board tool is named" true (names "masc_board_post");
  check bool "voice tool is named" true (names "keeper_voice_speak");
  check bool "task tool is named" true (names "keeper_task_claim");
  check bool "surface read is named" true (names "keeper_surface_read");
  check bool "tools_list is named" true (names "keeper_tools_list");
  check bool "Grep is named" true (names "Grep");
  check bool "Read is named" true (names "Read");
  check bool "memory tool is named" true (names "keeper_memory_search");
  check bool "MASC task tool tracks the model schemas"
    (is_model_visible "masc_transition") (names "masc_transition");
  check bool "MASC plan tool tracks the model schemas"
    (is_model_visible "masc_plan_get_task") (names "masc_plan_get_task");
  check bool "a board-looking name nobody registered is absent" false
    (String_util.contains_substring list_result.KTE.raw_output "masc_board_fake");
  check bool "the internal Grep route is not a model name" false
    (names "tool_search_files");
  let string_member field obj =
    Yojson.Safe.Util.(member field obj |> to_string)
  in
  let list_member_contains field expected obj =
    json_list_contains expected Yojson.Safe.Util.(member field obj)
  in
  let descriptor_for_internal internal_name =
    match KTD.descriptors_for_internal internal_name with
    | descriptor :: _ -> descriptor
    | [] -> fail ("missing registered descriptor for " ^ internal_name)
  in
  let find_descriptor internal_name =
    `Assoc (KTD.discovery_fields (descriptor_for_internal internal_name))
  in
  let tools_list = find_descriptor "keeper_tools_list" in
  check string
    "tools_list schema authority is the TOML registry"
    "canonical_registry"
    (string_member "input_schema_source" tools_list);
  let execute_descriptor = descriptor_for_internal "tool_execute" in
  let execute_fields = KTD.discovery_fields execute_descriptor in
  check string "discovery_fields internal name" "tool_execute"
    (match List.assoc_opt "internal_name" execute_fields with
     | Some (`String internal_name) -> internal_name
     | _ -> fail "discovery_fields missing internal_name");
  let execute = `Assoc execute_fields in
  check string "Execute public name" "Execute"
    (string_member "public_name" execute);
  check string "Execute executor" "shell_ir"
    (string_member "executor" execute);
  check (list string) "Execute is offered only under its public name"
    [ "Execute" ] (KTD.keeper_model_names execute_descriptor);
  check string "Execute model projection" "preferred_public_name"
    (string_member "keeper_model_projection" execute);
  let policy = Yojson.Safe.Util.member "policy" execute in
  check bool "Execute policy group omitted" true
    (Yojson.Safe.Util.member "policy_group" policy = `Null);
  let schema_shape = Yojson.Safe.Util.member "schema_shape" execute in
  check bool "Execute schema properties include argv" true
    (list_member_contains "properties" "argv" schema_shape);
  check bool "Execute schema properties omit retired executable" false
    (list_member_contains "properties" "executable" schema_shape);
  check bool "Execute schema properties omit retired pipeline" false
    (list_member_contains "properties" "pipeline" schema_shape);
  check bool "Execute schema properties include command" true
    (list_member_contains "properties" "command" schema_shape);
  check bool "Execute schema has no shape errors" true
    (Yojson.Safe.Util.member "schema_errors" schema_shape = `Null);
  let examples = Yojson.Safe.Util.(member "examples" execute |> to_list) in
  let execute_properties =
    Yojson.Safe.Util.(member "properties" schema_shape |> to_list)
    |> List.map Yojson.Safe.Util.to_string
  in
  List.iter
    (fun example ->
       Yojson.Safe.Util.(member "input" example |> to_assoc)
       |> List.iter (fun (key, _) ->
         check bool ("example input property is declared: " ^ key) true
           (List.mem key execute_properties)))
    examples;
  let example_with_program program =
    List.exists
      (fun example ->
         match Yojson.Safe.Util.(member "input" example |> member "argv" |> to_list) with
         | `String argv0 :: _ -> String.equal program argv0
         | _ -> false)
      examples
  in
  check int "Execute has one neutral typed example" 1 (List.length examples);
  check bool "Execute example uses an opaque program identity" true
    (example_with_program "program");
  List.iter
    (fun product_name ->
       check bool ("Execute example excludes product identity " ^ product_name) false
         (example_with_program product_name))
    [ "gh"; "git"; "rg" ];
  check bool "Execute examples use neutral cwd placeholders" true
    (List.for_all
       (fun example ->
          String.equal
            "<allowed-directory>"
            Yojson.Safe.Util.(member "input" example |> member "cwd" |> to_string))
       examples);
  let grep = find_descriptor "tool_search_files" in
  check bool "non-execute descriptor omits examples field" true
    (Yojson.Safe.Util.member "examples" grep = `Null);
  let grep_policy = Yojson.Safe.Util.member "policy" grep in
  check bool "Grep policy group omitted" true
    (Yojson.Safe.Util.member "policy_group" grep_policy = `Null);
  check (list string) "Grep is offered only under its public name"
    [ "Grep" ] (KTD.keeper_model_names (descriptor_for_internal "tool_search_files"));
  let malformed_execute =
    { (descriptor_for_internal "tool_execute") with
      KTD.input_schema =
        `Assoc
          [ "properties", `String "not-an-object"
          ; "required", `List [ `String "ok"; `Int 1; `String "  " ]
          ; "oneOf", `List [ `String "not-an-object"; `Assoc [ "required", `String "bad" ] ]
          ]
    }
  in
  let malformed_shape =
    Yojson.Safe.Util.(
      `Assoc (KTD.discovery_fields malformed_execute) |> member "schema_shape")
  in
  check bool "malformed schema surfaces property error" true
    (list_member_contains
       "schema_errors"
       "properties: expected object, got string"
       malformed_shape);
  check bool "malformed schema surfaces required error" true
    (list_member_contains
       "schema_errors"
       "required: expected non-empty string, got int"
       malformed_shape);
  check bool "malformed schema surfaces whitespace required error" true
    (list_member_contains
       "schema_errors"
       "required: expected non-empty string, got string"
       malformed_shape);
  check bool "malformed schema surfaces oneOf case error" true
    (list_member_contains
       "schema_errors"
       "oneOf[0]: expected object, got string"
       malformed_shape);
  check bool "malformed schema surfaces oneOf required-shape error" true
    (list_member_contains
       "schema_errors"
       "oneOf[1].required: expected string array, got string"
       malformed_shape);
  let one_of_execute =
    { (descriptor_for_internal "tool_execute") with
      KTD.input_schema =
        `Assoc
          [ "properties", `Assoc [ "argv", `Assoc []; "command", `Assoc [] ]
          ; "oneOf"
          , `List
              [ `Assoc [ "required", `List [ `String "argv" ] ]
              ; `Assoc [ "required", `List [] ]
              ]
          ]
    }
  in
  let one_of_shape =
    Yojson.Safe.Util.(
      `Assoc (KTD.discovery_fields one_of_execute) |> member "schema_shape")
  in
  let one_of_required =
    Yojson.Safe.Util.(member "one_of_required" one_of_shape |> to_list)
  in
  check int "oneOf shape keeps both branches" 2 (List.length one_of_required);
  (match one_of_required with
   | [ argv_branch; empty_branch ] ->
     check bool "oneOf argv branch retained" true
       (json_list_contains "argv" argv_branch);
     check int "oneOf empty-required branch retained" 0
       Yojson.Safe.Util.(empty_branch |> to_list |> List.length)
   | _ -> fail "expected exactly two oneOf required branches");
  let empty_shape =
    Yojson.Safe.Util.(
      `Assoc
        (KTD.discovery_fields
           { (descriptor_for_internal "tool_execute") with
             KTD.input_schema = `Assoc []
           })
      |> member "schema_shape")
  in
  check int "empty schema has no properties" 0
    Yojson.Safe.Util.(member "properties" empty_shape |> to_list |> List.length);
  check int "empty schema has no required names" 0
    Yojson.Safe.Util.(member "required" empty_shape |> to_list |> List.length);
  check bool "empty schema has no shape errors" true
    (Yojson.Safe.Util.member "schema_errors" empty_shape = `Null);
  let old_search =
    Masc.Keeper_tool_in_process_runtime.handle_tools_list
      ~capability_surface
      ~args:(`Assoc [ "query", `String "time" ])
      ()
  in
  (match old_search.KTE.disposition with
   | Tool_result.Failed Tool_result.Policy_rejection -> ()
   | Tool_result.Failed class_ ->
     failf
       "retired list query has wrong failure class: %s"
       (Tool_result.tool_failure_class_to_string class_)
   | Tool_result.Completed () | Tool_result.Deferred () ->
     fail "keeper_tools_list still accepted query");
  check string
    "list query rejection is typed"
    "unexpected_arguments"
    (match old_search.data with
     | Some data ->
       Yojson.Safe.Util.(data |> member "error" |> member "kind" |> to_string)
     | None -> fail "list query omitted typed rejection data")

(* ── Agent Core descriptor execution mode ───────────────────────────

   WebSearch/WebFetch hit external rate-limited APIs. They must not be
   assigned an inferred execution mode merely because they are read-only. *)

let make_dummy_agent_core_tool name =
  Masc.Tool_bridge.agent_core_tool_of_masc
    ~name
    ~description:"descriptor probe"
    ~input_schema:
      (`Assoc
         [ "type", `String "object"
         ; "properties", `Assoc []
         ; "required", `List []
         ])
    (fun _ -> Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ~data:(`String "") ())
  |> Result.get_ok
;;

let test_descriptor_route_miss_payload_is_typed_runtime_failure () =
  let descriptor =
    match KTD.descriptors_for_internal "tool_execute" with
    | [ descriptor ] -> descriptor
    | [] -> fail "missing tool_execute descriptor"
    | _ :: _ :: _ -> fail "duplicate tool_execute descriptors"
  in
  let payload =
    KET.For_testing.descriptor_route_invariant_payload
      ~tool_name:"Execute"
      descriptor
  in
  (match
     KET.For_testing.descriptor_route_kind ~descriptor ~output:None
   with
   | KET.For_testing.Invariant -> ()
   | KET.For_testing.Output ->
     fail "resolved descriptor without output must be a route invariant failure");
  check bool "descriptor route miss is not ok" false
    Yojson.Safe.Util.(member "ok" payload |> to_bool);
  check string
    "descriptor route miss has typed error"
    "keeper_tool_descriptor_route_invariant"
    Yojson.Safe.Util.(member "error" payload |> to_string);
  check string
    "descriptor route miss is a runtime failure"
    "runtime_failure"
    Yojson.Safe.Util.(member "failure_class" payload |> to_string);
  check string "descriptor identity is retained" "agent.execute"
    Yojson.Safe.Util.(member "descriptor_id" payload |> to_string);
  check string "executor identity is retained" "shell_ir"
    Yojson.Safe.Util.(member "executor" payload |> to_string);
  check string "runtime handler identity is retained" "tool_execute"
    Yojson.Safe.Util.(member "runtime_handler" payload |> to_string)
;;

let check_no_inferred_descriptor ~msg name =
  let tool = make_dummy_agent_core_tool name in
  match Agent_core.Tool.descriptor tool with
  | None -> ()
  | Some _ -> fail (Printf.sprintf "%s: inferred descriptor for %s" msg name)
;;

let test_catalog_metadata_does_not_infer_agent_core_descriptors () =
  List.iter
    (fun name -> check_no_inferred_descriptor ~msg:"generic bridge" name)
    [ "masc_web_search"; "masc_web_fetch"; "tool_read_file"; "tool_search_files" ]
;;

let check_bundle_has_canonical_descriptor ~msg tools name =
  match find_tool_by_name tools name with
  | None -> fail (Printf.sprintf "%s: %s not in bundle" msg name)
  | Some t ->
    (match Agent_core.Tool.descriptor t with
     | Some _ -> ()
     | None -> fail (Printf.sprintf "%s: %s lost its canonical descriptor" msg name))
;;

let test_model_visible_tools_keep_canonical_agent_core_descriptors () =
  with_exec_fixture
    "model_visible_agent_core_descriptors"
    (fun ~config ~meta ~publication_recovery ~ctx_work:_ ->
       let tools =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tools
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:(make_ctx ())
           ()
       in
       List.iter
         (fun name ->
            check_bundle_has_canonical_descriptor ~msg:"model-visible" tools name)
         [ "WebSearch"; "WebFetch"; "Grep"; "Read" ])
;;

let test_surface_post_bundle_names_reader_and_repeat_cost () =
  with_exec_fixture
    "surface_post_model_description"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       let description =
         (terminal_surface_post bundle.tools).Agent_core.Tool.schema.description
       in
       let help_description =
         match
           List.find_opt
             (fun (schema : Masc_domain.tool_schema) ->
                String.equal schema.name "keeper_surface_post")
             Tool_shard_types.surface_tools
         with
         | Some schema -> schema.description
         | None -> fail "keeper_surface_post missing from help schema projection"
       in
       check string
         "help and Agent Core projections use the same description"
         help_description
         description)
;;

let composition_descriptor name =
  Masc.Keeper_tool_descriptor.all_descriptors ()
  |> List.find_opt (fun descriptor ->
    Masc.Keeper_tool_descriptor.keeper_model_names descriptor
    |> List.exists (String.equal name))
  |> function
  | Some descriptor -> descriptor
  | None -> fail ("composition descriptor missing: " ^ name)
;;

let test_frozen_surface_lists_and_searches_operator_only_tool () =
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  let list_result =
    Masc.Keeper_tool_in_process_runtime.handle_tools_list
      ~capability_surface
      ~args:(`Assoc [])
      ()
  in
  check bool "complete inventory list completes" true
    (list_result.disposition = Tool_result.Completed ());
  let inventory = parse_json list_result.raw_output in
  let tool_names_filed_under availability =
    match Yojson.Safe.Util.(inventory |> member "tools" |> member availability) with
    | `Null -> []
    | `List rows ->
      List.map (fun row -> Yojson.Safe.Util.(row |> member "name" |> to_string)) rows
    | _ -> fail ("keeper_tools_list filed " ^ availability ^ " as a non-list")
  in
  check bool "operator-only Tool is listed under its availability" true
    (List.mem "masc_keeper_up" (tool_names_filed_under "not_model_invocable"));
  check bool "operator-only Tool is not listed as active" false
    (List.mem "masc_keeper_up" (tool_names_filed_under "active"));
  let search_result =
    Masc.Keeper_tool_in_process_runtime.handle_capability_search
      ~capability_surface
      ~args:(`Assoc [ "query", `String "masc_keeper_up" ])
      ()
  in
  check bool "operator-only inventory search completes" true
    (search_result.disposition = Tool_result.Completed ());
  let matches =
    match search_result.data with
    | Some data -> Yojson.Safe.Util.(data |> member "matches" |> to_list)
    | None -> fail "operator-only inventory search omitted typed data"
  in
  let found =
    List.exists
      (fun row ->
         let capability =
           Yojson.Safe.Util.(row |> member "candidate" |> member "capability")
         in
         String.equal
           "masc_keeper_up"
           Yojson.Safe.Util.(capability |> member "internal_name" |> to_string)
         && String.equal
              "not_model_invocable"
              Yojson.Safe.Util.(capability |> member "availability" |> to_string))
      matches
  in
  check bool "operator-only Tool search retains typed availability" true found
;;

(* A surface with no deny and a sandbox that runs every Tool holds every
   model-visible descriptor. What it still does not hold is a name registered
   only in [Tool_dispatch] with no descriptor behind it, which is what this
   covers; a denied or sandbox-refused Tool is covered below. *)
let test_frozen_surface_direct_dispatch_rejects_registered_only_tool () =
  with_exec_fixture "frozen-surface-direct-excluded"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  register_registered_dispatch_probe ();
  let registered_result =
    KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~name:registered_dispatch_probe_tool
      ~input:(`Assoc [])
      ()
  in
  check_frozen_surface_rejection
    "registered-only fallback"
    registered_result;
  check string "a name with no inventory row reads outside the surface"
    "outside_tool_surface"
    Yojson.Safe.Util.(
      execution_data_exn "registered-only fallback" registered_result
      |> member "availability"
      |> to_string)
;;

(* MASC tools are off when the surface was frozen without them or when the
   Keeper's meta sets masc_tools_enabled to false (e.g. person Keepers). Either
   way dispatch fails closed with a masc_tools_disabled Policy_rejection before
   any execution effect. *)
let masc_surface ~detail masc_tools =
  Masc.Keeper_capability_surface.create_with_policy
    ~masc_tools
    ~tool_deny:[]
    ~skill_names:None
    ~global_skill_catalog:Masc.Keeper_skill_catalog.empty
    ~skill_inventory:
      (Masc.Keeper_skill_inventory.of_snapshot
         (Skill_catalog_snapshot.config_unreadable ~detail))
;;

(* A turn with the Board reads runs those and refuses every other name before
   any effect, a Board write included. *)
let test_board_reads_surface_runs_reads_only () =
  with_exec_fixture "board-reads-surface"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let capability_surface =
    masc_surface ~detail:"Board_reads test snapshot" Masc.Keeper_masc_tools.Board_reads
  in
  let call name input =
    KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~name
      ~input
      ()
  in
  let listed = call "masc_board_list" (`Assoc []) in
  check string "the Board list runs" "success" (outcome_label listed.disposition);
  List.iter
    (fun name ->
       let refused = call name (`Assoc []) in
       check_frozen_surface_rejection name refused;
       check bool (name ^ " is proven pre-effect") true
         (refused.failure_effect_disposition = Tool_result.Proven_pre_effect))
    [ "masc_board_comment"; "masc_board_post"; "keeper_lane_status" ];
  let module M = Masc.Keeper_masc_tools in
  check bool "a wider surface than the Keeper may have runs nothing" false
    (M.covers ~keeper:M.Board_reads ~surface:M.Full);
  check bool "nor does any surface once the Keeper may have none" false
    (M.covers ~keeper:M.No_tools ~surface:M.Board_reads)
;;

let test_long_board_answer_is_cut_inline () =
  let maximum_bytes = 400 in
  let cut raw =
    (Masc.Keeper_tool_board_runtime.For_testing.cut_to_inline
       ~result_projection:(Tool_output.Inline_up_to { maximum_bytes })
       (KTE.success raw)).raw_output
  in
  check string "an answer that fits is untouched" "short" (cut "short");
  let whole = String.concat "" (List.init 400 (fun _ -> "가")) in
  let shown = cut whole in
  check bool "a longer one fits the ceiling" true (String.length shown <= maximum_bytes);
  check bool "it is still UTF-8" true (String.is_valid_utf_8 shown);
  check bool "it says how long the whole is" true
    (String_util.contains_substring shown "the whole answer is 1200 bytes")
;;

let test_masc_tools_disabled_rejects_dispatch () =
  with_exec_fixture "masc-tools-disabled"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let disabled_surface =
    masc_surface ~detail:"No_tools test snapshot" Masc.Keeper_masc_tools.No_tools
  in
  check bool "disabled surface has no MASC tool" false
    (Masc.Keeper_masc_tools.any (Masc.Keeper_capability_surface.masc_tools disabled_surface));
  check int "disabled surface exposes zero descriptors" 0
    (List.length (Masc.Keeper_capability_surface.descriptors disabled_surface));
  let check_disabled label (result : KET.executed_tool_result) =
    check string (label ^ " outcome") "failure" (outcome_label result.disposition);
    check bool (label ^ " is policy rejection") true
      (result.disposition = Tool_result.Failed Tool_result.Policy_rejection);
    check bool (label ^ " is proven pre-effect") true
      (result.failure_effect_disposition = Tool_result.Proven_pre_effect);
    let data = execution_data_exn label result in
    check string (label ^ " error") "masc_tools_disabled"
      Yojson.Safe.Util.(data |> member "error" |> to_string)
  in
  check_disabled "frozen call"
    (KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
       ~release_post:no_answer_cable
       ~capability_surface:disabled_surface
       ~config
       ~meta
       ~publication_recovery
       ~ctx_work
       ~name:"keeper_lane_status"
       ~input:(`Assoc [])
       ());
  check_disabled "frozen descriptor"
    (KET.execute_keeper_tool_descriptor_for_capability_surface_with_outcome ~principal:None
       ~release_post:no_answer_cable
       ~capability_surface:disabled_surface
       ~config
       ~meta
       ~publication_recovery
       ~ctx_work
       ~descriptor:(composition_descriptor "keeper_lane_status")
       ~input:(`Assoc [])
       ());
  let disabled_meta = { meta with masc_tools_enabled = Some false } in
  check_disabled "meta-disabled call"
    (execute_call_on_full_surface
       ~config
       ~meta:disabled_meta
       ~publication_recovery
       ~ctx_work
       ~name:"keeper_lane_status"
       ~input:(`Assoc [])
       ())
;;

(* A Tool the profile denies keeps an inventory row, and calling it by name
   answers with that row's reason, the same words [keeper_tools_list] shows for
   it. *)
let test_frozen_surface_rejection_names_the_inventory_reason () =
  with_exec_fixture "frozen-surface-rejection-reason"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let call ~capability_surface name =
    KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~name
      ~input:(`Assoc [])
      ()
  in
  let denied =
    call
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ~tool_deny:[ "keeper_lane_status" ] ())
      "keeper_lane_status"
  in
  check_frozen_surface_rejection "denied Tool" denied;
  check string "a denied call names the deny" "denied_by_profile"
    Yojson.Safe.Util.(
      execution_data_exn "denied Tool" denied |> member "availability" |> to_string)
;;

let test_frozen_surface_direct_dispatch_accepts_included_exact_descriptor () =
  with_exec_fixture "frozen-surface-direct-included"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  let descriptor = composition_descriptor "keeper_lane_status" in
  let result =
    KET.execute_keeper_tool_descriptor_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~descriptor
      ~input:(`Assoc [])
      ()
  in
  check string "included descriptor completes" "success"
    (outcome_label result.disposition);
  let name_result =
    KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~name:"keeper_lane_status"
      ~input:(`Assoc [])
      ()
  in
  check string "included exposed name completes" "success"
    (outcome_label name_result.disposition)
;;

(* Direct descriptor dispatch takes the descriptor object from its caller, so
   a copy that keeps a registered id can present fields the surface does not
   hold. The surface refuses it. *)
let test_frozen_surface_rejects_same_id_counterfeit_descriptor () =
  with_exec_fixture "frozen-surface-counterfeit-descriptor"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  let canonical = composition_descriptor "keeper_lane_status" in
  let counterfeit =
    { canonical with description = canonical.description ^ " (counterfeit)" }
  in
  check string "counterfeit retains the registered id" canonical.id counterfeit.id;
  check bool "counterfeit is not canonical" false (counterfeit == canonical);
  let result =
    KET.execute_keeper_tool_descriptor_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~descriptor:counterfeit
      ~input:(`Assoc [])
      ()
  in
  check_frozen_surface_rejection "counterfeit descriptor" result
;;

let test_frozen_surface_production_bundle_executes_public_read () =
  with_exec_fixture ~require_sandbox:true "frozen-surface-production-read"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let playground = KES.keeper_default_write_root ~config ~meta in
  let relative_path = "frozen-bundle-read.txt" in
  let expected_content = "canonical frozen bundle content\n" in
  mkdir_p playground;
  write_file (Filename.concat playground relative_path) expected_content;
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  let bundle =
    Masc.Keeper_tools_agent_core_bundle.make_tool_bundle_for_capability_surface ~principal:None
      ~release_post:no_answer_cable
      ~config
      ~meta
      ~publication_recovery
      ~ctx_snapshot:ctx_work
      ~capability_surface
      () |> Result.get_ok
  in
  Fun.protect
    ~finally:bundle.cleanup
    (fun () ->
       let read_tool =
         match find_tool_by_name bundle.tools "Read" with
         | Some tool -> tool
         | None -> fail "production capability bundle omitted public Read"
       in
       match
         Agent_core.Tool.execute
           read_tool
           (`Assoc [ "file_path", `String relative_path; "limit", `Int 4096 ])
       with
       | Error error ->
         failf
           "production capability bundle Read failed: %s"
           error.Agent_core.Types.message
       | Ok output ->
         let payload = parse_json output.content in
         check string
           "production capability bundle returns fixture content"
           expected_content
           Yojson.Safe.Util.(payload |> member "content" |> to_string))
;;

let test_frozen_surface_name_dispatch_rejects_non_exposed_alias () =
  with_exec_fixture "frozen-surface-name-alias"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  check bool
    "Read descriptor is active in the fixture"
    true
    (Masc.Keeper_capability_surface.descriptors capability_surface
     |> List.exists (fun descriptor ->
       Masc.Keeper_tool_descriptor.keeper_model_names descriptor
       |> List.exists (String.equal "Read")));
  let result =
    KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~name:"tool_read_file"
      ~input:(`Assoc [ "path", `String "outside.txt" ])
      ()
  in
  check_frozen_surface_rejection "non-exposed internal alias" result
;;

let test_tools_search_error_reaches_agent_core_as_typed_payload () =
  with_exec_fixture
    "tools-search-agent-core-error"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let tools =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tools
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       let tool =
         match find_tool_by_name tools "keeper_capability_search" with
         | Some tool -> tool
         | None -> fail "keeper_capability_search is absent from Agent Core bundle"
       in
       let reject input =
         match
           Agent_core.Tool.execute
             ~invocation:
               (composition_invocation
                  ~completion:Agent_core.Tool_contract.Continue_after_success)
             tool
             input
         with
         | Ok _ -> fail "invalid capability search unexpectedly completed"
         | Error error ->
           check
             (option bool)
             "policy rejection remains deterministic"
             (Some true)
             (Option.map
                (fun class_ -> class_ = Agent_core.Types.Deterministic)
                error.Agent_core.Types.error_class);
           parse_json error.Agent_core.Types.message
           |> Yojson.Safe.Util.member "masc.payload"
       in
       let empty = reject (`Assoc [ "query", `String "  " ]) in
       check string
         "Agent Core receives the typed search error kind"
         "empty_query"
         Yojson.Safe.Util.(empty |> member "error" |> member "kind" |> to_string);
       let wrong_type = reject (`Assoc [ "query", `Int 3 ]) in
       check string
         "descriptor validation reaches Agent Core as typed data"
         "invalid_args"
         Yojson.Safe.Util.(wrong_type |> member "reason" |> to_string))
;;

let test_direct_execute_artifact_manifest_survives_maintenance () =
  with_exec_fixture
    ~require_sandbox:true
    ~process:true
    ~always_allow:true
    "direct-shell-ir-artifact"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let execute =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tools
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
         |> List.find_opt (fun (tool : Agent_core.Tool.t) ->
           String.equal tool.schema.name "Execute")
         |> function
         | Some tool -> tool
         | None -> fail "direct Execute tool is absent"
       in
       let oversized =
         String.make (Masc.Tool_bridge.default_externalize_threshold_bytes + 1) 'd'
       in
       let output =
         match
           Agent_core.Tool.execute
             ~invocation:
               (composition_invocation
                  ~completion:Agent_core.Tool_contract.Continue_after_success)
             execute
             (`Assoc [ "argv", `List [ `String "printf"; `String oversized ] ])
         with
         | Ok output -> output.Agent_core.Types.content
         | Error error -> fail error.Agent_core.Types.message
       in
       (* The output is over the lane's ceiling, so the payload holds three
          artifact references instead of the text. That payload is small and
          reaches the model beside its manifest's reference. *)
       let manifest_ref =
         match Tool_output.decode_structured_reference output with
         | Tool_output.Result_envelope_manifest reference -> reference
         | Tool_output.No_structured_reference
         | Tool_output.Structured_handle _
         | Tool_output.Invalid_structured_handle _
         | Tool_output.Invalid_result_envelope_manifest _ ->
           fail "direct Execute did not send its artifact result as an envelope"
       in
       let durable_checkpoint =
         Filename.concat
           (Common.masc_dir_from_base_path ~base_path:config.base_path)
           "keepers/direct-execute/checkpoint.json"
       in
       Fs_compat.mkdir_p (Filename.dirname durable_checkpoint);
       Fs_compat.save_file
         durable_checkpoint
         (Yojson.Safe.to_string (`Assoc [ "tool_result", `String output ]));
       let structured =
         structured_tool_output_exn ~base_path:config.base_path output
       in
       let output_ref =
         Yojson.Safe.Util.member "output_artifact" structured
         |> Tool_output.normalized_artifact_ref_of_json
         |> function
         | Tool_output.Decoded_normalized_artifact_ref reference -> reference
         | Tool_output.Not_normalized_artifact_ref ->
           fail "direct Execute manifest lost its child output reference"
         | Tool_output.Invalid_normalized_artifact_ref { detail } -> fail detail
       in
       check bool
         "the model reads that the command succeeded without a second call"
         true
         (Yojson.Safe.equal (Yojson.Safe.Util.member "ok" structured) (`Bool true));
       check bool "the output's preview reaches the model" true
         (String.length output_ref.preview > 0);
       (* stderr is empty, so stdout is the same bytes as the output. *)
       (match
          Yojson.Safe.Util.member "stdout_artifact" structured
          |> Tool_output.normalized_artifact_ref_of_json
        with
        | Tool_output.Decoded_normalized_artifact_ref stdout_ref ->
          check string "stdout has the output's address" output_ref.sha256 stdout_ref.sha256;
          check string "and does not repeat its preview" "" stdout_ref.preview
        | Tool_output.Not_normalized_artifact_ref ->
          fail "direct Execute result has no stdout reference"
        | Tool_output.Invalid_normalized_artifact_ref { detail } -> fail detail);
       let maintenance mode =
         match Tool_blob_maintenance.run ~scope:Server_tool_blob_scope.scope ~base_path:config.base_path ~mode with
         | Ok report -> report
         | Error error -> fail (Tool_blob_maintenance.error_to_string error)
       in
       let observed = maintenance Tool_blob_maintenance.Observe_only in
       check bool
         "direct checkpoint roots manifest and child streams"
         true
         (observed.live_references >= 3);
       ignore (maintenance Tool_blob_maintenance.Delete_previous_candidates);
       check string
         "direct Execute child survives both maintenance passes"
         oversized
         (fetch_artifact_exn ~base_path:config.base_path output_ref);
       check bool
         "manifest itself survives both maintenance passes"
         true
         (match
            Tool_blob_store.fetch
              (Tool_blob_store.create ~base_path:config.base_path)
              ~sha256:manifest_ref.sha256
          with
          | Ok (Some _) -> true
          | Ok None | Error _ -> false))
;;

let test_direct_execute_post_effect_artifact_failure_closes_official_client_loop () =
  with_exec_fixture
    ~require_sandbox:true
    ~process:true
    ~always_allow:true
    "direct-shell-ir-post-effect-artifact-failure"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       Fun.protect
         ~finally:bundle.cleanup
         (fun () ->
            let blob_root =
              Tool_blob_store.create ~base_path:config.base_path
              |> Tool_blob_store.root_dir
            in
            Fs_compat.mkdir_p (Filename.dirname blob_root);
            Fs_compat.save_file blob_root "artifact persistence is blocked";
            let marker = playground_file ~config ~meta "execute-invocations" in
            let oversized =
              String.make
                (Masc.Tool_bridge.default_externalize_threshold_bytes + 1)
                'p'
            in
            let terminal_error = ref None in
            let projected =
              match
                Masc.Keeper_official_client_host.dynamic_tools ~continuation_channel:None ~result_scope:None
                  ~arrived_stimuli:Masc.Keeper_official_client_host.Arrived_stimuli_disabled
                  ~accepts_image_input:true
                  ~content_transport:Runtime_official_client_tool.Codex
                  ~tool_approval:None
                  ~pre_tool_rejects:(ref [])
                  ~runtime_label:"test-official-client"
                  ~keeper_name:meta.name
                  ~turn_count:1
                  ~tools:bundle.tools
                  ~loading_plan:Masc.Keeper_official_client_host.All_on_demand ~hooks:Agent_core.Hooks.empty
                  ~event_bus:None
                  ~context_injector:None
                  ~context:(Some (Agent_core.Context.create_sync ()))
                  ~terminal_effect_state:bundle.terminal_effect_state
                  ~terminal_error
                  ~raw_trace_run:None
                  ()
              with
              | Ok (tools, _) -> tools
              | Error error -> fail (Agent_core.Error.to_string error)
            in
            let execute =
              projected
              |> List.find_opt
                   (fun (tool : Masc.Keeper_official_client_host.dynamic_tool) ->
                      String.equal tool.name "Execute")
              |> function
              | Some tool -> tool
              | None -> fail "direct Execute tool was not projected"
            in
            let result =
              execute.call
                ~call_id:"direct-execute-post-effect-failure"
                (`Assoc
                   [ "command", `String
                       ("printf x >> execute-invocations; printf %s "
                        ^ Filename.quote oversized)
                   ])
            in
            check bool "artifact persistence failure is visible" false result.success;
            check string
              "the process effect occurs exactly once before settlement"
              "x"
              (read_file marker);
            (match bundle.terminal_effect_state () with
             | Masc.Keeper_tools_agent_core.Terminal_effect_failed
                 { effect_disposition = Tool_result.Proven_post_effect; _ } ->
               ()
             | _ -> fail "ordinary Execute post-effect failure left bundle open");
            match result.abort_turn with
            | Some
                (Masc.Keeper_official_client_host.Terminal_tool_boundary
                  { tool_name = "Execute"
                  ; outcome =
                      Masc.Keeper_official_client_host.Terminal_failed
                        { effect_disposition = Tool_result.Proven_post_effect; _ }
                  }) ->
              ()
            | Some
                (Masc.Keeper_official_client_host.Terminal_tool_boundary _)
            | None ->
              fail "direct Execute post-effect failure remained provider-retryable"))
;;

let test_direct_pre_effect_and_readonly_failures_remain_correction_capable () =
  with_exec_fixture
    ~process:true
    ~always_allow:true
    "direct-pre-effect-correction"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       Fun.protect
         ~finally:bundle.cleanup
         (fun () ->
            let terminal_error = ref None in
            let projected =
              match
                Masc.Keeper_official_client_host.dynamic_tools ~continuation_channel:None ~result_scope:None
                  ~arrived_stimuli:Masc.Keeper_official_client_host.Arrived_stimuli_disabled
                  ~accepts_image_input:true
                  ~content_transport:Runtime_official_client_tool.Codex
                  ~tool_approval:None
                  ~pre_tool_rejects:(ref [])
                  ~runtime_label:"test-official-client"
                  ~keeper_name:meta.name
                  ~turn_count:1
                  ~tools:bundle.tools
                  ~loading_plan:Masc.Keeper_official_client_host.All_on_demand ~hooks:Agent_core.Hooks.empty
                  ~event_bus:None
                  ~context_injector:None
                  ~context:(Some (Agent_core.Context.create_sync ()))
                  ~terminal_effect_state:bundle.terminal_effect_state
                  ~terminal_error
                  ~raw_trace_run:None
                  ()
              with
              | Ok (tools, _) -> tools
              | Error error -> fail (Agent_core.Error.to_string error)
            in
            let call name input =
              let tool =
                projected
                |> List.find_opt
                     (fun (tool : Masc.Keeper_official_client_host.dynamic_tool) ->
                        String.equal tool.name name)
                |> function
                | Some tool -> tool
                | None -> failf "%s was not projected" name
              in
              tool.call ~call_id:("correction-" ^ name) input
            in
            let invalid_execute =
              call "Execute" (`Assoc [ "argv", `List [ `String "" ] ])
            in
            check bool "invalid Execute is a failure" false invalid_execute.success;
            check
              (option string)
              "pre-effect Execute failure keeps the turn open"
              None
              (Option.map
                 (fun _ -> "abort")
                 invalid_execute.abort_turn);
            let invalid_write =
              call
                "Write"
                (`Assoc
                   [ "file_path", `String ""
                   ; "content", `String "must not be written"
                   ])
            in
            check bool "invalid Write is a failure" false invalid_write.success;
            check
              (option string)
              "unaudited ordinary producer keeps its prior correction behavior"
              None
              (Option.map (fun _ -> "abort") invalid_write.abort_turn);
            let missing_artifact =
              call
                "keeper_artifact_read"
                (`Assoc [ "sha256", `String (String.make 64 '0') ])
            in
            check bool "missing artifact is a failure" false missing_artifact.success;
            check
              (option string)
              "read-only failure keeps the turn open"
              None
              (Option.map
                 (fun _ -> "abort")
                 missing_artifact.abort_turn);
            match bundle.terminal_effect_state () with
            | Masc.Keeper_tools_agent_core.Terminal_effect_open -> ()
            | _ -> fail "correction-capable failures poisoned terminal state"))
;;

let test_lane_status_observation_per_profile () =
  let module Profile = Masc.Keeper_types_profile in
  with_exec_fixture
    ~always_allow:true
    "lane-status-observations"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       List.iter
         (fun (sandbox_profile, observation_field) ->
            let meta = { meta with sandbox_profile } in
            let result =
              execute_call_on_full_surface
                ~config ~meta ~publication_recovery ~ctx_work
                ~name:"keeper_lane_status" ~input:(`Assoc []) ()
            in
            check string "status observation completes without a guest"
              "success" (outcome_label result.KTE.disposition);
            match result.KTE.data with
            | None -> fail "lane status lost its structured observation"
            | Some data ->
              check string "the selected profile reaches the producer"
                (Profile.sandbox_profile_to_string sandbox_profile)
                Yojson.Safe.Util.(data |> member "profile" |> to_string);
              (match Yojson.Safe.Util.member observation_field data with
               | `String detail ->
                 check bool "the profile-specific observation is present"
                   true (String.length detail > 0)
               | _ -> fail "lane status lost its profile-specific observation"))
         [ Profile.Docker, "note"
         ; Profile.Micro_vm, "unreachable"
         ; Profile.Remote_ssh, "unreachable"
         ])

(* The paging alternatives of [keeper_tasks_list] run through the Keeper
   handler: a truncated first page, an unchanged revision and a last page. *)
let test_tasks_list_pages_through_dispatch () =
  with_exec_fixture ~always_allow:true "tasks-list-pages"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       ignore (Workspace.init config ~agent_name:None);
       let invoke input =
         let result = execute_call_on_full_surface
           ~config ~meta ~publication_recovery ~ctx_work
           ~name:"keeper_tasks_list" ~input () in
         check string "tasks producer succeeds" "success" (outcome_label result.KTE.disposition);
         match result.KTE.data with
         | None -> fail "tasks producer returned no structured data"
         | Some data -> data
       in
       let open Yojson.Safe.Util in
       let empty = invoke (`Assoc []) in
       check (list string) "empty producer snapshot" []
         (empty |> member "snapshot" |> to_list |> List.map (fun row -> row |> member "id" |> to_string));
       List.iter (fun title -> ignore (Masc_test_deps.add_task config
         ~created_by:"dispatch-observation-test" ~title ~priority:3 ~description:""))
         [ "first alternative"; "second alternative" ];
       let first = invoke (`Assoc [ "limit", `Int 1 ]) in
       check bool "first page is truncated" true (first |> member "truncated" |> to_bool);
       let cursor = first |> member "next_cursor" |> to_string in
       let revision = first |> member "revision" |> to_string in
       let unchanged = invoke (`Assoc [ "limit", `Int 1; "if_revision", `String revision ]) in
       check string "conditional producer branch" "unchanged" (unchanged |> member "kind" |> to_string);
       check bool "unchanged carries no snapshot or cursor" true
         (member "snapshot" unchanged = `Null && member "next_cursor" unchanged = `Null);
       let last = invoke (`Assoc [ "limit", `Int 1; "cursor", `String cursor ]) in
       check bool "last page is not truncated" false (last |> member "truncated" |> to_bool);
       check bool "last page omits cursor" true (member "next_cursor" last = `Null);
       let rows data = data |> member "snapshot" |> to_list in
       check int "one row on each page" 1 (List.length (rows first));
       check int "one final row" 1 (List.length (rows last));
       check bool "continuation does not repeat the first row" true (rows first <> rows last))
;;

let test_metric_observation_through_dispatch () =
  with_exec_fixture ~always_allow:true "metric-observations"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       ignore (Workspace.init config ~agent_name:None);
       let name = "exact-unobserved-metric-agent" in
       let input = `Assoc [ "agent_name", `String name ] in
       let invoke tool_name =
         execute_call_on_full_surface
           ~config ~meta ~publication_recovery ~ctx_work ~name:tool_name ~input () in
       let success_data tool_name =
         let result = invoke tool_name in
         check string "metric producer succeeds" "success" (outcome_label result.KTE.disposition);
         match result.KTE.data with
         | None -> fail "metric producer returned no data"
         | Some data -> data in
       let open Yojson.Safe.Util in
       let missing_metrics = invoke "masc_get_metrics" in
       check bool "missing metrics is a tool failure, not a success-schema value" true
         (outcome_label missing_metrics.KTE.disposition <> "success");
       let metric = Masc.Metrics_store_eio.create_metric ~agent_id:name ~task_id:"pending-observation" () in
       (match Masc.Metrics_store_eio.record config metric with
        | Ok Masc.Metrics_store_eio.Written -> ()
        | Ok Enqueued -> Masc.Metrics_store_eio.flush_pending ()
        | Error error -> fail (Masc.Metrics_store_eio.record_error_to_string error));
       let observed = success_data "masc_get_metrics" in
       check int "actual pending observation emitted" 1 (observed |> member "record_count" |> to_int);
       List.iter (fun field -> check bool (field ^ " remains null without an outcome") true
         (member field observed = `Null))
         [ "avg_completion_time_s"; "task_success_rate"; "error_rate"; "handoff_task_success_rate" ])
;;

(* The fixture's sandbox removal is tried again after a failure, and one that
   keeps failing is the case's own, on its last answer. *)
let test_fixture_sandbox_removal_is_tried_again () =
  let attempts = ref 0 in
  let answer =
    Masc_test_deps.repeat_until_ok ~attempts:Masc_test_deps.teardown_attempts (fun () ->
      incr attempts;
      if !attempts < Masc_test_deps.teardown_attempts then Error "docker ps timed out" else Ok ())
  in
  check (result unit string) "a removal that succeeds on a later attempt is a pass" (Ok ()) answer;
  check int "every attempt up to the successful one was made" Masc_test_deps.teardown_attempts !attempts
;;

let test_fixture_sandbox_removal_keeps_its_last_failure () =
  let attempts = ref 0 in
  let answer =
    Masc_test_deps.repeat_until_ok ~attempts:Masc_test_deps.teardown_attempts (fun () ->
      incr attempts;
      Error (Printf.sprintf "docker ps timed out on attempt %d" !attempts))
  in
  check (result unit string) "a removal that keeps failing is its last failure"
    (Error (Printf.sprintf "docker ps timed out on attempt %d" Masc_test_deps.teardown_attempts))
    answer;
  check int "no attempt follows the last" Masc_test_deps.teardown_attempts !attempts
;;

let suites =
  [ ( "frozen surface"
    , [ test_case "frozen surface rejects a registered-only tool" `Quick
        test_frozen_surface_direct_dispatch_rejects_registered_only_tool
      ; test_case "frozen surface rejection names the inventory reason" `Quick
        test_frozen_surface_rejection_names_the_inventory_reason
      ; test_case "frozen surface accepts its exact descriptor" `Quick
        test_frozen_surface_direct_dispatch_accepts_included_exact_descriptor
      ; test_case "frozen surface rejects a same-id counterfeit descriptor" `Quick
        test_frozen_surface_rejects_same_id_counterfeit_descriptor
      ; test_case "production frozen bundle executes public Read" `Quick
        test_frozen_surface_production_bundle_executes_public_read
      ; test_case "frozen surface rejects a non-exposed descriptor alias" `Quick
        test_frozen_surface_name_dispatch_rejects_non_exposed_alias
      ; test_case "direct Execute artifact manifest survives maintenance" `Quick
        test_direct_execute_artifact_manifest_survives_maintenance
      ; test_case "direct Execute artifact failure closes official-client loop" `Quick
        test_direct_execute_post_effect_artifact_failure_closes_official_client_loop
      ; test_case "direct pre-effect and read-only failures remain correction-capable" `Quick
        test_direct_pre_effect_and_readonly_failures_remain_correction_capable
      ] )
  ; ( "keeper_tools_list"
    , [ test_case "names the model visible tools" `Quick
        test_keeper_tools_list_names_the_model_visible_tools
      ; test_case "lists and searches operator-only Tools" `Quick
        test_frozen_surface_lists_and_searches_operator_only_tool
      ; test_case "Agent Core receives typed search failures" `Quick
        test_tools_search_error_reaches_agent_core_as_typed_payload
      ; test_case "descriptor route miss is typed runtime failure" `Quick
        test_descriptor_route_miss_payload_is_typed_runtime_failure
      ; test_case "Board reads run and everything else is refused" `Quick
        test_board_reads_surface_runs_reads_only
      ; test_case "a long Board answer is cut inline" `Quick
        test_long_board_answer_is_cut_inline
      ; test_case "masc_tools_enabled false fails closed from the surface and from meta" `Quick
        test_masc_tools_disabled_rejects_dispatch
      ] )
  ; ( "tool_observations_through_dispatch"
    , [ test_case "lane status keeps its per-profile observation" `Quick
        test_lane_status_observation_per_profile
      ; test_case "tasks list pages through dispatch" `Quick
        test_tasks_list_pages_through_dispatch
      ; test_case "metric observations through dispatch" `Quick
        test_metric_observation_through_dispatch
      ] )
  ; ( "agent_core_descriptor"
    , [ test_case "catalog flags do not infer Agent Core descriptors" `Quick
        test_catalog_metadata_does_not_infer_agent_core_descriptors
      ; test_case "model-visible tools keep canonical Agent Core descriptors" `Quick
        test_model_visible_tools_keep_canonical_agent_core_descriptors
      ; test_case "surface post description reaches the Agent Core bundle" `Quick
        test_surface_post_bundle_names_reader_and_repeat_cost
      ] )
  ; ( "fixture_cleanup"
    , [ test_case "#26648 cleanup unlinks symlinks without following them" `Quick
        test_cleanup_dir_unlinks_symlinks_without_following
      ; test_case "a sandbox removal that failed is tried again" `Quick
        test_fixture_sandbox_removal_is_tried_again
      ; test_case "a sandbox removal that keeps failing is the case's own" `Quick
        test_fixture_sandbox_removal_keeps_its_last_failure
      ] )
  ]
