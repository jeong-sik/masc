(** Which lane is handed the attached-tool listing.

    The listing is only useful to a lane that can widen a running turn, and
    exactly one can: {!Agent_core.Agent.extend_tools} reaches the agent that
    {!Runtime_agent} publishes, and nothing publishes one on the
    official-client lanes. Claude Code fixes its tool set in the spawn argv,
    Codex in [thread/start], Antigravity at turn start, and on all three the
    surface digest is part of a resumable session's identity.

    So a Keeper on one of those lanes that was handed the listing would read a
    tool name and be told there is no agent to make it callable in — with no
    other way to reach the service it attached. The bundle therefore carries
    both shapes and the lane picks. *)

open Alcotest
open Masc
let () = Mirage_crypto_rng_unix.use_default ()

let provider () =
  let declaration =
    {|
id = "atlassian"
label = "Atlassian"
mcp_url = "https://mcp.atlassian.com/v2/mcp"
access_token_env = "ATLASSIAN_ACCESS_TOKEN"
expires_at_env = "ATLASSIAN_ACCESS_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.atlassian/refresh_token"
renew_before_sec = 600
|}
  in
  match Keeper_oauth_provider.load ~file_name:"atlassian" ~contents:declaration with
  | Ok provider -> provider
  | Error e ->
    failf "the declaration must parse: %s" (Keeper_oauth_provider.error_to_string e)
;;

let offered names =
  let catalog =
    { Keeper_identity_tools.provider_id = "atlassian"
    ; provider_label = "Atlassian"
    ; discovered_at = 0.0
    ; tools =
        List.map
          (fun name ->
             { Mcp_client.name
             ; output = Mcp_output_contract.empty
             ; description = "Does one thing for Atlassian."
             ; input_schema = `Assoc [ "type", `String "object" ]
             ; read_only = Some true
             })
          names
    }
  in
  (Keeper_identity_tools.agent_tools ~account:Keeper_oauth_account.default ~provider:(provider ()) catalog)
    .Keeper_identity_tools.offered
;;

let make_meta () : Keeper_meta_contract.keeper_meta =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
          [ "name", `String "lane-scope"
          ; "trace_id", `String "test-trace-lane-scope"
          ])
  with
  | Ok meta -> meta
  | Error e -> failf "make_meta failed: %s" e
;;

let tool_names tools =
  List.map (fun (tool : Agent_core.Tool.t) -> tool.Agent_core.Tool.schema.name) tools
;;

(* No descriptors, so the only difference between the two shapes is the one
   under test. *)
let with_bundle
      ?(history = [])
      ?(attached = true)
      ?(attached_names = [ "jira_search"; "confluence_search" ])
      ?(with_loader = true)
      ?(tool_allow = None)
      ?(attached_tool_loading = Keeper_types_profile_defaults.Attached_deferred)
      ?skills
      ?retained_agent
      ?(prepare = fun _ -> ())
      f
  =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let dir = Filename.temp_file "masc_lane_scope" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Masc_test_deps.with_publication_recovery_registry
    ~sw
    ~fs:(Eio.Stdenv.fs env)
    ~registry_root:dir
  @@ fun registry ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  prepare dir;
  let meta = make_meta () in
  (* The production loader reads current task ownership from the live owner
     inventory before recording a load receipt. A retained Agent therefore
     needs the same persisted metadata and owner lifecycle as a real turn. *)
  (match retained_agent with
   | None -> ()
   | Some _ ->
     let config = Workspace.default_config dir in
     (match Keeper_meta_store.replace_snapshot config meta with
      | Ok () -> ()
      | Error detail -> fail detail);
     (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None
       config with
      | Ok count -> check int "the retained Agent has one real metadata owner" 1 count
      | Error error -> fail (Keeper_owner_registry.install_error_to_string error)));
  (* No skills unless a case passes a snapshot and its catalog, so the bundle
     carries no composition tools and the only difference between the two
     shapes is the one under test. A Skill-bearing bundle is refused without a
     frozen activation context, so a case with skills gets one, built from the
     same snapshot the catalog came from. *)
  let snapshot, skill_catalog =
    match skills with
    | None ->
      let snapshot =
        match Skill_source_config.parse_text "" with
        | Error _ -> failf "an empty skill source config must parse"
        | Ok config ->
          (match Skill_catalog_snapshot.configured ~config [] with
           | Ok snapshot -> snapshot
           | Error _ -> failf "an empty skill snapshot must build")
      in
      snapshot, Keeper_skill_catalog.empty
    | Some (snapshot, catalog) -> snapshot, catalog
  in
  let capability_surface =
    Keeper_capability_surface.create_with_descriptors_policy
      ~masc_tools:Keeper_masc_tools.Full
      ~pull_requests_reader:None
      ~tool_descriptors:(Keeper_tool_descriptor.all_descriptors ())
      ~tool_allow
      ~tool_deny:[]
      ~withheld_skill_sources:[]
      ~skill_names:None
      ~global_skill_catalog:skill_catalog
      ~skill_inventory:(Keeper_skill_inventory.of_snapshot snapshot)
  in
  let context = Agent_core.Context.create_sync () in
  let load_receipts =
    match Keeper_tool_load_receipts.restore ~source:context ~target:context with
    | Ok restored -> restored
    | Error error -> fail (Keeper_tool_load_receipts.error_to_string error)
  in
  let agent_cell = match retained_agent with Some cell -> cell | None -> ref None in
  let identity_surface =
    if with_loader then
      Some
        { Keeper_tools_agent_core.offered =
            offered (if attached then attached_names else [])
        ; agent_cell
        ; history
        ; load_receipts
        ; keeper_turn_id = 1
        }
    else None
  in
  let bundle =
    Keeper_tools_agent_core_bundle.make_tool_bundle_for_capability_surface ~principal:None
      ~release_post:(fun _ ~draft:_ -> Ok ())
      ~config:(Workspace.default_config dir)
      ~meta
      ~publication_recovery:
        Keeper_publication_recovery_availability.
          { provider = Masc_test_deps.publication_recovery_provider registry
          ; keeper_name = meta.Keeper_meta_contract.name
          }
      ~ctx_snapshot:(Keeper_context_runtime.create ~eio:false ~system_prompt:"test")
      ?identity_surface
      ~attached_tool_loading
      ~turn_sandbox_factory:
        (Keeper_sandbox_factory.create ~config:(Workspace.default_config dir) ~meta ())
      ~capability_surface
      () |> Result.get_ok
  in
  (match retained_agent with
   | None -> ()
   | Some cell ->
     cell := Some (Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~context
       ~config:(Agent_core.Types.default_config ~model:"test-model")
       ~tools:bundle.Keeper_tools_agent_core.agent_core_tools ()));
  Fun.protect ~finally:bundle.Keeper_tools_agent_core.cleanup (fun () -> f bundle)
;;

let called name =
  { origin = Llm_provider.Types.Conversation;  Agent_core.Types.role = Agent_core.Types.Assistant
  ; content =
      [ Agent_core.Types.ToolUse
          { id = "toolu_fixture"
          ; name
          ; input = `Assoc []
          }
      ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

(* Every tool in this bundle whose own file declares [defer_loading = true],
   whether or not the turn ended up placing it. *)
(* The two halves of [listing], for a bundle a case already has in hand. *)
let listing_placed bundle =
  match bundle.Keeper_tools_agent_core.listing with
  | Keeper_tools_agent_core.No_listing -> false
  | Keeper_tools_agent_core.Listing _ -> true
;;

let listing_deferred_names bundle =
  match bundle.Keeper_tools_agent_core.listing with
  | Keeper_tools_agent_core.No_listing -> []
  | Keeper_tools_agent_core.Listing { deferred_builtin_names } -> deferred_builtin_names
;;

let declared_deferrable bundle =
  List.filter
    (fun name ->
       match Keeper_tool_descriptor.declared_loading_of_model_name name with
       | Tool_definition_toml.Deferrable -> true
       | Tool_definition_toml.Always_loaded -> false)
    (tool_names bundle.Keeper_tools_agent_core.tools)
;;

let test_the_official_client_lanes_get_the_tools_themselves () =
  with_bundle (fun bundle ->
    let names = tool_names bundle.Keeper_tools_agent_core.tools in
    List.iter
      (fun name ->
         check
           bool
           (Printf.sprintf "%s is sent to a lane that cannot widen a turn" name)
           true
           (List.mem name names))
      [ "atlassian_jira_search"; "atlassian_confluence_search" ])
;;

(* Attached text is externalized at the lane ceiling, but a result can also
   carry native image bytes. Do not advertise the text threshold as a bound
   on that complete result. Built-in and composition bounds stay intact. *)
let test_attached_media_does_not_claim_a_text_only_result_bound () =
  with_bundle (fun bundle ->
    let sent = tool_names bundle.Keeper_tools_agent_core.tools in
    let bounds = bundle.Keeper_tools_agent_core.result_bounds in
    List.iter
      (fun name ->
         check
           (option int)
           (Printf.sprintf "%s does not claim a total bound from its text threshold" name)
           None
           (List.assoc_opt name bounds))
      [ "atlassian_jira_search"; "atlassian_confluence_search" ];
    check bool "the built-ins declare their bound" true (bounds <> []);
    let default_descriptor =
      Keeper_tool_descriptor.model_visible_descriptors ()
      |> List.find (fun (descriptor : Keeper_tool_descriptor.t) ->
           match descriptor.model_output_projection with
           | Tool_output.Store_above _ -> true
           | Tool_output.Inline_up_to _ -> false)
    in
    let default_name =
      List.hd (Keeper_tool_descriptor.keeper_model_names default_descriptor)
    in
    check
      (option int)
      "a built-in declares the Claude Code ceiling used by its projection"
      (Some Runtime_execution.claude_code_inline_result_bytes)
      (List.assoc_opt default_name bounds);
    List.iter
      (fun (name, bytes) ->
         check
           bool
           (Printf.sprintf "%s is a tool this turn sends" name)
           true
           (List.mem name sent);
         check bool (Printf.sprintf "%s declares a positive bound" name) true (bytes > 0))
      bounds)
;;

let test_the_agent_core_lane_gets_the_listing_instead () =
  with_bundle (fun bundle ->
    let listed = tool_names bundle.Keeper_tools_agent_core.agent_core_tools in
    let sent = tool_names bundle.Keeper_tools_agent_core.tools in
    List.iter
      (fun name ->
         check
           bool
           (Printf.sprintf "%s is not sent as a schema on this lane" name)
           false
           (List.mem name listed))
      [ "atlassian_jira_search"; "atlassian_confluence_search" ];
    (* What the lane view drops is every tool held back, whatever its source:
       the attached ones, which are held by default, and the built-ins whose
       own tool file declares [defer_loading = true]. What it gains in their
       place is one listing. *)
    let dropped = List.filter (fun n -> not (List.mem n listed)) sent in
    check
      bool
      "the attached tools are among what the lane view drops"
      true
      (List.for_all
         (fun n -> List.mem n dropped)
         [ "atlassian_confluence_search"; "atlassian_jira_search" ]);
    check
      (list string)
      "and every other dropped tool is one that declared itself deferrable"
      []
      (List.filter
         (fun n ->
            (not (List.mem n [ "atlassian_confluence_search"; "atlassian_jira_search" ]))
            &&
            match Keeper_tool_descriptor.declared_loading_of_model_name n with
            | Tool_definition_toml.Deferrable -> false
            | Tool_definition_toml.Always_loaded -> true)
         dropped);
    let gained = List.filter (fun n -> not (List.mem n sent)) listed in
    check int "and gains exactly one tool in their place" 1 (List.length gained))
;;

(* The axis this change adds: a built-in leaves the request because its own
   file says so, not because of where it came from. Of 89 built-ins on one
   Keeper, 33 went a whole day uncalled -- 21,601 bytes on every request of
   every turn, and a turn is many requests. *)
let test_a_builtin_that_declares_deferral_leaves_the_request () =
  with_bundle (fun bundle ->
    let listed = tool_names bundle.Keeper_tools_agent_core.agent_core_tools in
    let sent = tool_names bundle.Keeper_tools_agent_core.tools in
    let declared_deferrable = declared_deferrable bundle in
    check
      bool
      "at least one built-in declares deferral, or this proves nothing"
      true
      (declared_deferrable <> []);
    check
      (list string)
      "no tool that declared deferral is sent as a schema on this lane"
      []
      (List.filter (fun n -> List.mem n listed) declared_deferrable);
    (* The model knows masc_browser_read as BrowserRead. Its declaration is in
       the file named for the internal name, and a lookup by the model name
       once missed it and kept the schema on every request. *)
    if List.mem "BrowserRead" sent
    then
      check
        bool
        "a tool the model knows by a public name follows its own file"
        false
        (List.mem "BrowserRead" listed);
    (* And the lanes that cannot widen a turn still get every one of them:
       a name they cannot load is a name they cannot reach. *)
    check
      bool
      "the lanes that cannot widen a turn still get them as schemas"
      true
      (List.for_all (fun n -> List.mem n sent) declared_deferrable))
;;

(* A Skill composition declares [defer_loading] in its composition block, not
   in a [config/tools] file. Two compositions over the same node tool, one
   declaring deferral and one not, so the declaration is the only thing that
   separates them. *)
let _composition_skill_document ~name ~defer_line =
  Printf.sprintf
    "---\nname: %s\ndescription: Read the Keeper lane status.\n---\n\nComposition fixture.\n\n```toml composition\n[[compositions]]\nname = \"%s\"\nexecution = \"inline\"\n%s\n[[compositions.nodes]]\nid = \"lane\"\ntool = \"keeper_lane_status\"\n[compositions.nodes.input]\nkind = \"literal\"\nvalue = {}\n```\n"
    name
    name
    defer_line
;;

let _composition_skill_snapshot documents =
  let config_text =
    {|[skills]
resource-read-max-bytes = 16384
[[skills.sources]]
id = "composition-fixture"
anchor = "base-path"
path = "skills"
access = "read-write"
|}
  in
  let skill_config =
    match Skill_source_config.parse_text config_text with
    | Ok config -> config
    | Error _ -> fail "composition Skill source fixture was rejected"
  in
  let source =
    match skill_config.Skill_source_config.sources with
    | [ source ] -> source
    | _ -> fail "composition Skill fixture must have one source"
  in
  let scan : Skill_catalog_snapshot.source_scan =
    { source =
        Skill_source_config.resolve ~base_path:"/workspace" ~user_home:None source
    ; observation =
        Skill_catalog_snapshot.Source_ready
          { resolved_path = "/workspace/skills"; candidates = List.length documents }
    ; candidates =
        List.map
          (fun (directory, source_text) ->
             Skill_catalog_snapshot.Candidate_document { directory; source_text })
          documents
    }
  in
  let snapshot =
    match Skill_catalog_snapshot.configured ~config:skill_config [ scan ] with
    | Ok snapshot -> snapshot
    | Error _ -> fail "composition Skill snapshot fixture was rejected"
  in
  match Keeper_skill_catalog.of_snapshot snapshot with
  | catalog, [] -> snapshot, catalog
  | _, diagnostic :: _ ->
    failf
      "composition fixture was rejected as a skill: %s"
      (Keeper_skill_catalog.error_to_string diagnostic.error)
;;



(* [Keeper_run_tools_setup] compares the bundle against what the descriptor
   projection says the surface should hold, and logs [Log.Error] every turn
   when they disagree. There are two surfaces now and they name the attached
   tools differently, so a check written for one of them passes while the
   other drifts. This pins the shape the Agent Core lane is checked against;
   [test_keeper_tool_bundle_classifiable] pins the other. *)
let test_the_agent_core_shape_is_what_the_projection_expects () =
  with_bundle (fun bundle ->
    let expected =
      Keeper_run_tools_setup.expected_model_tool_names
        ~deferred_names:(listing_deferred_names bundle)
        ~skill_catalog:Keeper_skill_catalog.empty
        ~identity_names:[ Keeper_identity_tool_search.tool_name ]
        ~model_visible_descriptors:(Keeper_tool_descriptor.model_visible_descriptors ())
        ()
    in
    check
      (list string)
      "the listing stands for every attached tool and nothing else moved"
      expected
      (List.sort_uniq
         String.compare
         (tool_names bundle.Keeper_tools_agent_core.agent_core_tools)))
;;

let test_a_carried_tool_is_part_of_the_agent_core_identity_projection () =
  let jira = "atlassian_jira_search" in
  with_bundle ~history:[ called jira ] (fun bundle ->
    let actual = tool_names bundle.Keeper_tools_agent_core.agent_core_tools in
    let identity_names =
      Keeper_run_tools_setup.agent_core_identity_names
        ~listed:true
        ~attached_names:[ jira; "atlassian_confluence_search" ]
        ~actual_names:actual
    in
    check
      (list string)
      "the listing and the carried schema are both projected"
      [ jira; Keeper_identity_tool_search.tool_name ]
      identity_names;
    let expected =
      Keeper_run_tools_setup.expected_model_tool_names
        (* Same rule the setup uses: declared and not on the surface. A
           declared tool that is present -- because this conversation ran it --
           must not be subtracted, or the check expects it gone. *)
        ~deferred_names:
          (Keeper_run_tools_setup.deferred_names_absent_from
             ~declared_names:(declared_deferrable bundle)
             ~actual_names:actual)
        ~skill_catalog:Keeper_skill_catalog.empty
        ~identity_names
        ~model_visible_descriptors:(Keeper_tool_descriptor.model_visible_descriptors ())
        ()
    in
    check
      (list string)
      "the carried surface no longer produces a false projection mismatch"
      expected
      (List.sort_uniq String.compare actual))
;;

let test_an_unknown_actual_tool_stays_out_of_the_identity_expectation () =
  let jira = "atlassian_jira_search" in
  check
    (list string)
    "a configured carried tool is expected, an unknown actual tool is not"
    [ jira; Keeper_identity_tool_search.tool_name ]
    (Keeper_run_tools_setup.agent_core_identity_names
       ~listed:true
       ~attached_names:[ jira ]
       ~actual_names:[ jira; "unconfigured_service_tool" ])
;;

(* The two axes meet here. A built-in can declare [defer_loading = true] and
   still be on the surface, because this conversation has run it and a tool it
   has run is placed with its schema again.

   Live on 2026-08-31 this cost 60 [keeper_model_tool_projection_mismatch]
   errors in an hour: the bundle reported what declared itself deferrable, so
   the projection check expected [keeper_ide_annotate] to be gone from a
   Keeper that had called it the day before. What the check needs is what is
   actually missing. *)
let test_a_declared_tool_this_conversation_ran_is_not_reported_as_held () =
  let ran_a_declared_builtin =
    { origin = Llm_provider.Types.Conversation;  Agent_core.Types.role = Agent_core.Types.Assistant
    ; content =
        [ Agent_core.Types.ToolUse
            { id = "toolu_fixture"; name = "keeper_ide_annotate"; input = `Assoc [] }
        ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  with_bundle ~history:[ ran_a_declared_builtin ] (fun bundle ->
    let listed = tool_names bundle.Keeper_tools_agent_core.agent_core_tools in
    check
      bool
      "the tool this conversation ran is on the surface despite its declaration"
      true
      (List.mem "keeper_ide_annotate" listed);
    (* Which is the whole point: the projection check subtracts what is
       missing from the surface, so a declared tool that is present must not
       be subtracted. *)
    let expected =
      Keeper_run_tools_setup.expected_model_tool_names
        ~deferred_names:
          (Keeper_run_tools_setup.deferred_names_absent_from
             ~declared_names:(declared_deferrable bundle)
             ~actual_names:listed)
        ~skill_catalog:Keeper_skill_catalog.empty
        ~identity_names:
          (Keeper_run_tools_setup.agent_core_identity_names
       ~listed:true
             ~attached_names:[ "atlassian_jira_search"; "atlassian_confluence_search" ]
             ~actual_names:listed)
        ~model_visible_descriptors:(Keeper_tool_descriptor.model_visible_descriptors ())
        ()
    in
    check
      (list string)
      "so the projection check agrees with the surface"
      expected
      (List.sort_uniq String.compare listed))
;;

(* A Keeper with nothing attached still gets a listing, because a built-in can
   declare its own deferral. Deriving "is there a listing" from "is anything
   attached" left code-reviewer -- no attachment, declared built-ins -- logging
   keeper_tool_search as a tool the projection did not expect, twice in the
   two minutes after the fix for the previous mismatch went live. *)
let test_a_keeper_with_nothing_attached_still_gets_a_listing () =
  with_bundle ~attached:false (fun bundle ->
    let listed = tool_names bundle.Keeper_tools_agent_core.agent_core_tools in
    check
      bool
      "the bundle reports that it placed a listing"
      true
      (listing_placed bundle);
    check
      bool
      "and the listing is on the surface"
      true
      (List.mem Keeper_identity_tool_search.tool_name listed);
    let expected =
      Keeper_run_tools_setup.expected_model_tool_names
        ~deferred_names:
          (Keeper_run_tools_setup.deferred_names_absent_from
             ~declared_names:(declared_deferrable bundle)
             ~actual_names:listed)
        ~skill_catalog:Keeper_skill_catalog.empty
        ~identity_names:
          (Keeper_run_tools_setup.agent_core_identity_names
             ~listed:(listing_placed bundle)
             ~attached_names:[]
             ~actual_names:listed)
        ~model_visible_descriptors:(Keeper_tool_descriptor.model_visible_descriptors ())
        ()
    in
    check
      (list string)
      "so the projection check does not report the listing as unexpected"
      expected
      (List.sort_uniq String.compare listed))
;;

let test_a_surface_without_a_loader_keeps_builtin_schemas () =
  with_bundle ~attached:false ~with_loader:false (fun bundle ->
    check bool "no listing advertises an impossible extension" false
      (listing_placed bundle);
    check (list string) "every built-in remains directly callable"
      (tool_names bundle.Keeper_tools_agent_core.tools |> List.sort_uniq String.compare)
      (tool_names bundle.Keeper_tools_agent_core.agent_core_tools
       |> List.sort_uniq String.compare))
;;

(* And the thing the [listed] flag must not become: read back off the surface,
   it would expect the listing exactly when the listing is there. *)
let test_a_missing_listing_is_still_caught () =
  check
    (list string)
    "a listing the turn placed but the surface lost is still expected"
    [ "atlassian_jira_search"; Keeper_identity_tool_search.tool_name ]
    (Keeper_run_tools_setup.agent_core_identity_names
       ~listed:true
       ~attached_names:[ "atlassian_jira_search" ]
       ~actual_names:[ "atlassian_jira_search" ])
;;

(* The order the agent_core lane sends its tools in is the order the provider
   caches, and a prefix is reusable only byte-for-byte. The bundle states that
   order: the always-loaded tools first, then the listing, then the attached
   tools this conversation has already run. A set comparison does not see a
   reordering, and a reordering costs the whole prefix. *)
let test_the_agent_core_order_is_stated_by_the_bundle () =
  let jira = "atlassian_jira_search" in
  with_bundle (fun bundle ->
    let sent = tool_names bundle.Keeper_tools_agent_core.agent_core_tools in
    check
      bool
      "with nothing carried, the listing is last"
      true
      (match List.rev sent with
       | last :: _ -> String.equal last Keeper_identity_tool_search.tool_name
       | [] -> false);
    check
      bool
      "no tool is sent twice"
      true
      (List.length (List.sort_uniq String.compare sent) = List.length sent));
  with_bundle ~history:[ called jira ] (fun bundle ->
    let sent = tool_names bundle.Keeper_tools_agent_core.agent_core_tools in
    check
      (list string)
      "a carried tool follows the listing"
      [ Keeper_identity_tool_search.tool_name; jira ]
      (let rec from_listing = function
         | [] -> []
         | name :: rest
           when String.equal name Keeper_identity_tool_search.tool_name ->
           name :: rest
         | _ :: rest -> from_listing rest
       in
       from_listing sent))
;;

let schema_bytes tools =
  List.fold_left
    (fun total tool ->
       total + Keeper_skill_observability.tool_component_bytes tool)
    0
    tools
;;

let tool_invocation ~tool_use_id (tool : Agent_core.Tool.t) =
  Agent_core.Tool_contract.Invocation.create
    ~tool_use_id
    ~turn:0
    ~schedule:
      { planned_index = 0
      ; batch_index = 0
      ; batch_size = 1
      ; execution_mode = Agent_core.Tool_contract.Serial
      }
    ~completion:(Agent_core.Tool.completion tool)
;;

let test_low_frequency_workspace_tools_are_deferred_but_loadable_on_demand () =
  let deferred_targets =
    [ "keeper_candle_balance"
    ; "keeper_candle_catalog"
    ; "keeper_candle_purchase"
    ; "masc_schedule_list"
    ; "masc_schedule_get"
    ; "masc_board_post"
    ; "masc_board_comment"
    ; "keeper_tasks_list"
    ; "keeper_task_claim"
    ; "keeper_task_done"
    ]
  in
  let cell = ref None in
  with_bundle ~attached:false ~retained_agent:cell (fun bundle ->
    let eager = tool_names bundle.Keeper_tools_agent_core.agent_core_tools in
    let full = tool_names bundle.Keeper_tools_agent_core.tools in
    List.iter
      (fun name ->
         check bool (name ^ " stays in full surface") true (List.mem name full);
         check bool (name ^ " is deferred from default agent_core_tools") false
           (List.mem name eager))
      deferred_targets;
    let agent = match !cell with Some a -> a | None -> fail "missing retained agent" in
    let loader =
      match Agent_core.Tool_set.find Keeper_identity_tool_search.tool_name
              (Agent_core.Agent.tools agent) with
      | Some tool -> tool
      | None -> fail "missing keeper_tool_search"
    in
    let invocation = tool_invocation ~tool_use_id:"load-deferred-workspace" loader in
    (match
       Agent_core.Tool.execute
         ~invocation
         loader
         (`Assoc
            [ "names"
            , `List [ `String "keeper_candle_balance"; `String "masc_schedule_list" ]
            ])
     with
     | Ok _ -> ()
     | Error err -> fail err.Agent_core.Types.message);
    check bool "keeper_candle_balance became callable on demand" true
      (Option.is_some
         (Agent_core.Tool_set.find "keeper_candle_balance" (Agent_core.Agent.tools agent)));
    check bool "masc_schedule_list became callable on demand" true
      (Option.is_some
         (Agent_core.Tool_set.find "masc_schedule_list" (Agent_core.Agent.tools agent))))
;;

let test_focused_attached_eager_surface_sheds_all_builtins_and_listing () =
  let remote_tools = [ "exec_cmd"; "read_file"; "write_file"; "list_dir" ] in
  let expected_attached =
    List.map (fun name -> "atlassian_" ^ name) remote_tools
    |> List.sort String.compare
  in
  with_bundle
    ~attached:true
    ~attached_names:remote_tools
    ~tool_allow:(Some [])
    ~attached_tool_loading:Keeper_types_profile_defaults.Attached_eager
    (fun bundle ->
       let actual =
         tool_names bundle.Keeper_tools_agent_core.agent_core_tools
         |> List.sort String.compare
       in
       check (list string) "agent_core_tools carries only attached tools"
         expected_attached actual;
       check bool "no listing is placed when nothing is deferred" false
         (listing_placed bundle);
       check (list string) "official clients mark no tools on demand" []
         bundle.Keeper_tools_agent_core.on_demand_tool_names;
       let identity_names =
         Keeper_run_tools_setup.agent_core_identity_names_for_loading
           ~attached_tool_loading:Keeper_types_profile_defaults.Attached_eager
           ~listed:(listing_placed bundle)
           ~attached_names:expected_attached
           ~actual_names:actual
       in
       let expected =
         Keeper_run_tools_setup.expected_model_tool_names
           ~deferred_names:(listing_deferred_names bundle)
           ~skill_catalog:Keeper_skill_catalog.empty
           ~identity_names
           ~model_visible_descriptors:[]
           ()
       in
       check (list string) "projection agrees with eager attached-only surface"
         expected actual;
       let bytes = schema_bytes bundle.Keeper_tools_agent_core.agent_core_tools in
       check bool
         (Printf.sprintf "focused eager attached schema bytes (%d) stay compact (< 6000 B)" bytes)
         true
         (bytes > 0 && bytes < 6000))
;;

let test_focused_attached_deferred_surface_lists_only_attached_tools () =
  let remote_tools = [ "exec_cmd"; "read_file"; "write_file"; "list_dir" ] in
  with_bundle
    ~attached:true
    ~attached_names:remote_tools
    ~tool_allow:(Some [])
    ~attached_tool_loading:Keeper_types_profile_defaults.Attached_deferred
    (fun bundle ->
       let tools = bundle.Keeper_tools_agent_core.agent_core_tools in
       check (list string) "only keeper_tool_search rides on turn 1"
         [ Keeper_identity_tool_search.tool_name ] (tool_names tools);
       let listing_desc = (List.hd tools).Agent_core.Tool.schema.description in
       check bool "listing advertises attached tool" true
         (String_util.contains_substring listing_desc "atlassian_exec_cmd");
       check bool "listing omits unallowed built-in Execute" false
         (String_util.contains_substring listing_desc "Execute");
       check bool "listing omits unallowed built-in masc_board_post" false
         (String_util.contains_substring listing_desc "masc_board_post");
       let bytes = schema_bytes tools in
       check bool
         (Printf.sprintf "focused deferred listing bytes (%d) stay compact (< 6000 B)" bytes)
         true
         (bytes > 0 && bytes < 6000))
;;

let () =
  run
    "attached tools lane scope"
    [ ( "the bundle"
      , [ test_case
            "hands the official-client lanes the tools themselves"
            `Quick
            test_the_official_client_lanes_get_the_tools_themselves
        ; test_case
            "hands the agent core lane the listing instead"
            `Quick
            test_the_agent_core_lane_gets_the_listing_instead
        ; test_case
            "attached media does not claim a text-only result bound"
            `Quick
            test_attached_media_does_not_claim_a_text_only_result_bound
        ; test_case
            "holds back a built-in that declares deferral"
            `Quick
            test_a_builtin_that_declares_deferral_leaves_the_request
        ; test_case
            "does not report a declared tool this conversation ran as held"
            `Quick
            test_a_declared_tool_this_conversation_ran_is_not_reported_as_held
        ; test_case
            "builds the agent core shape the projection expects"
            `Quick
            test_the_agent_core_shape_is_what_the_projection_expects
        ; test_case
            "projects an attached tool carried from history"
            `Quick
            test_a_carried_tool_is_part_of_the_agent_core_identity_projection
        ; test_case
            "gives a Keeper with nothing attached a listing"
            `Quick
            test_a_keeper_with_nothing_attached_still_gets_a_listing
        ; test_case "a surface without a loader keeps builtin schemas" `Quick
            test_a_surface_without_a_loader_keeps_builtin_schemas
        ; test_case
            "still expects a listing the surface lost"
            `Quick
            test_a_missing_listing_is_still_caught
        ; test_case
            "states the agent_core tool order"
            `Quick
            test_the_agent_core_order_is_stated_by_the_bundle
        ; test_case
            "does not explain an unknown actual tool"
            `Quick
            test_an_unknown_actual_tool_stays_out_of_the_identity_expectation
        ; test_case
            "low-frequency workspace tools are deferred but loadable on demand"
            `Quick
            test_low_frequency_workspace_tools_are_deferred_but_loadable_on_demand
        ; test_case
            "focused eager attached surface sheds all built-ins and listing"
            `Quick
            test_focused_attached_eager_surface_sheds_all_builtins_and_listing
        ; test_case
            "focused deferred attached surface lists only attached tools"
            `Quick
            test_focused_attached_deferred_surface_lists_only_attached_tools
        
] )
    ]
;;
