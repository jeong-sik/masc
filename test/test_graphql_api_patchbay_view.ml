open Test_graphql_api_fixture

module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate

let test_patchbay_same_count_replacement () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let name = "masc_schedule_list" in
  let schema = List.find (fun (s : Masc_domain.tool_schema) -> String.equal s.name name)
      Tool_schemas_schedule.schemas in
  if not Tool_dispatch.Snapshot.(initialized (current ())) then (
    Masc.Unified_tool_registry.register_all ();
    Tool_dispatch.mark_tag_registry_initialized ());
  let original = Option.get (Tool_dispatch.lookup_tag name) in
  let install tag = Tool_dispatch.publish ~schema ~tag ~binding:Tag_dispatch in
  let registered () =
    List.length Tool_dispatch.Snapshot.(registered_names (current ())) in
  Fun.protect ~finally:(fun () -> install original) @@ fun () ->
  let category () =
    exec_ok ~config ~allow_mutations:false
      {|{ patchbay { availableTools { toolName category } } }|}
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "availableTools"
    |> gql_list
    |> List.find (fun row -> String.equal name (gql_string (gql_member "toolName" row)))
    |> gql_member "category" |> gql_string in
  install Mod_schedule;
  let count = registered () in
  Alcotest.(check string) "first publication" "SCHEDULE" (category ());
  install Mod_wiki;
  Alcotest.(check int) "same size" count (registered ());
  Alcotest.(check string) "replacement" "WIKI" (category ())

(* Passage queries can correlate a delivery with the originating record. *)
let test_patchbay_passage_names_its_source_record () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  let from_jack = "keeper:desk.out.owner_mention" in
  let to_jack = "keeper:desk.in.inbox" in
  let ends : Patchbay_signal.cable_ends =
    { from_end = ok_or_fail "from jack" (Patchbay_first_class.parse_out_jack from_jack)
    ; to_end = ok_or_fail "to jack" (Patchbay_first_class.parse_in_jack to_jack)
    }
  in
  let line : Patchbay_passage.t =
    { at = Unix.gettimeofday ()
    ; patch_id = "calls"
    ; patch_revision = None
    ; cable_id = "owner-called"
    ; ends
    ; envelope =
        Patchbay_connector_path.owner_mention_event ~keeper_name:"desk"
          ~channel_id:"C0123456789" ~event_id:"post-1"
    ; receiver =
        Patchbay_passage.Keeper
          { name = "desk"; wake = Patchbay_first_class.Wake_now }
    ; outcome = Patchbay_passage.Delivered { row_id = None }
    ; origin_turn_ref = None
    }
  in
  ok_or_fail "append"
    (Masc.Patchbay_passage_store.append ~masc_root:(Workspace.masc_dir config) line);
  let submission =
    Patchbay_producer.envelope
      (Task_moved { event_id = "separate-event-id"; task_id = "task-1"
       ; move = Submitted (Some "verification-1"); goals = Goals_linked []
       ; revision_digest = "separate-content-revision"; actor = Some "author" })
  in
  let task_end = ok_or_fail "task jack"
      (Patchbay_first_class.parse_out_jack "domain:tasks.out.task_submitted") in
  let revision = Agent_core_sha256.digest_string "configuration at dispatch" in
  ok_or_fail "append submission"
    (Masc.Patchbay_passage_store.append ~masc_root:(Workspace.masc_dir config)
       { line with cable_id = "submitted"; ends = { ends with from_end = task_end }
       ; patch_revision = Some revision; envelope = submission });
  let data =
    exec_ok ~config
      {|{
          calls: patchbayCablePassages(patchId: "calls", cableId: "owner-called",
            fromJack: "keeper:desk.out.owner_mention", toJack: "keeper:desk.in.inbox", limit: 5) {
            ... on PatchbayCablePassageLines { newest { subjectKey channelId patchRevision verificationId } }
          }
          submitted: patchbayCablePassages(patchId: "calls", cableId: "submitted",
            fromJack: "domain:tasks.out.task_submitted", toJack: "keeper:desk.in.inbox", limit: 5) {
            ... on PatchbayCablePassageLines { newest { subjectKey channelId patchRevision verificationId } }
          }
        }|}
    |> member "data"
  in
  let records key =
    data |> member key |> member "newest" |> to_list
    |> List.map (fun row ->
         ( row |> member "subjectKey" |> to_string
         , row |> member "channelId" |> to_string_option
         , (row |> member "verificationId" |> to_string_option,
            row |> member "patchRevision" |> to_string_option) ))
  in
  let record_list =
    Alcotest.(list (triple string (option string) (pair (option string) (option string)))) in
  Alcotest.check record_list "a legacy post has no inferred patch version"
    [ ("post-1", Some "C0123456789", (None, None)) ] (records "calls");
  Alcotest.check record_list "patch revision is independent of Task and verification"
    [ ("task-1", None, (Some "verification-1", Some (Agent_core_sha256.to_hex revision))) ]
    (records "submitted")

(* 14. Query.patchbay snapshot: groups, refused files, unresolved keepers,
       patches, availableTools and goalThroughput. *)
let test_patchbay_query () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let groups_dir = Filename.concat config_root "groups" in
  let patches_dir = Filename.concat config_root "patches" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let query =
    {|{
        patchbay {
          groups {
            id name description instructions goals
            members { name status }
          }
          refusedGroups { idOrFile reason detail }
          unresolvedKeepers { keeperName rawGroup status detail }
          patches {
            id name description enabled authority { __typename editable } toml
            utilities {
              id kind gate
              branches { branch whenFilter }
            }
            cables { id fromJack toJack wake whenFilter excludeActor gate }
          }
          refusedPatches { idOrFile reason detail }
          availableTools { toolName category outPorts }
          availableAddons { runId installationId enabled title outputs actions inPorts outPorts }
          goalThroughput { linkedGoalIds }
        }
      }|}
  in
  let empty_snap =
    exec_ok ~config ~allow_mutations:false query
    |> gql_member "data" |> gql_member "patchbay"
  in
  Alcotest.(check int)
    "empty groups" 0 (List.length (gql_list (gql_member "groups" empty_snap)));
  Alcotest.(check int)
    "empty patches" 0 (List.length (gql_list (gql_member "patches" empty_snap)));
  let tools = gql_list (gql_member "availableTools" empty_snap) in
  Alcotest.(check bool)
    "availableTools populated from live registry" true (List.length tools > 0);
  Alcotest.(check bool)
    "availableTools includes masc_transition with succeeded port" true
    (List.exists
       (fun row ->
         String.equal (gql_string (gql_member "toolName" row)) "masc_transition"
         && List.mem "tool:masc_transition.out.succeeded"
              (List.map gql_string (gql_list (gql_member "outPorts" row))))
       tools);
  (* Populate groups, keepers and patches. *)
  mkdir_p groups_dir;
  mkdir_p patches_dir;
  mkdir_p keepers_dir;
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"Code review voices\"\n\
     instructions = \"Review diffs\"\ngoals = [\"goal-alpha\"]\n";
  write_raw (Filename.concat groups_dir "broken.toml") "[group\n";
  write_raw (Filename.concat groups_dir "Bad_Name.toml")
    "[group]\nname = \"Bad\"\n";
  write_raw (Filename.concat keepers_dir "k-rev.toml")
    "[keeper]\nname = \"k-rev\"\ngroup = \"reviewers\"\ninstructions = \"hi\"\n";
  write_raw (Filename.concat keepers_dir "k-missing.toml")
    "[keeper]\nname = \"k-missing\"\ngroup = \"ghost\"\ninstructions = \"hi\"\n";
  write_raw (Filename.concat keepers_dir "k-invalid.toml")
    "[keeper]\nname = \"k-invalid\"\ngroup = \"Not A Slug\"\ninstructions = \"hi\"\n";
  write_raw (Filename.concat keepers_dir "k-unreadable.toml")
    "[keeper]\nname = \"k-unreadable\"\ngroup = \"broken\"\ninstructions = \"hi\"\n";
  write_raw (Filename.concat patches_dir "review-loop.toml")
    "[patch]\nname = \"Review Loop\"\ndescription = \"Route tasks\"\n\
     enabled = true\noperator_authority = false\n\n\
     [[cables]]\nid = \"c1\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"group:reviewers.in.dispatch_one\"\nwake = \"now\"\n\
     when = \"goal:goal-alpha\"\nexclude_actor = true\n";
  write_raw (Filename.concat patches_dir "bad-patch.toml")
    "[patch]\nname = \"Bad\"\nunknown_key = true\n";
  let snap =
    exec_ok ~config ~allow_mutations:false query
    |> gql_member "data" |> gql_member "patchbay"
  in
  let groups = gql_list (gql_member "groups" snap) in
  Alcotest.(check int) "1 valid group" 1 (List.length groups);
  let rev = List.hd groups in
  Alcotest.(check string) "group id" "reviewers" (gql_string (gql_member "id" rev));
  let members = gql_list (gql_member "members" rev) in
  Alcotest.(check int) "1 reviewer member" 1 (List.length members);
  Alcotest.(check string)
    "a declared Keeper that does not run is STOPPED" "STOPPED"
    (gql_string (gql_member "status" (List.hd members)));
  Alcotest.(check int)
    "2 refused groups (Bad_Name.toml + broken)" 2
    (List.length (gql_list (gql_member "refusedGroups" snap)));
  let unresolved =
    gql_list (gql_member "unresolvedKeepers" snap)
    |> List.map (fun u ->
           ( gql_string (gql_member "keeperName" u)
           , gql_string (gql_member "status" u) ))
  in
  Alcotest.(check (list (pair string string)))
    "unresolved keepers closed enum statuses"
    [ ("k-invalid", "INVALID_REFERENCE")
    ; ("k-missing", "MISSING_GROUP")
    ; ("k-unreadable", "UNREADABLE_GROUP")
    ]
    unresolved;
  Alcotest.(check int)
    "1 valid patch" 1 (List.length (gql_list (gql_member "patches" snap)));
  Alcotest.(check int)
    "1 refused patch" 1
    (List.length (gql_list (gql_member "refusedPatches" snap)));
  Alcotest.(check (list string))
    "linkedGoalIds" [ "goal-alpha" ]
    (List.map gql_string
       (gql_list (gql_member "linkedGoalIds" (gql_member "goalThroughput" snap))))

let with_addon_visibility_workspace f =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let addons_dir = Filename.concat config_root "lane-addons" in
  Fs_compat.mkdir_p addons_dir;
  let package ~name ~world =
    let path = Filename.concat base_path (name ^ ".toml") in
    write_raw path
      (Printf.sprintf
         {|id = "gql-scope-pkg"
revision = "1"
title = "GraphQL Scope Fixture"
contributions = ["observe"]
image = "fixture/image"
command = ["fixture"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
%s[world.outputs.report]
all_lanes = true
[world.outputs."report.v1"]
all_lanes = true
[world.outputs.all]
all_lanes = true
|}
         world);
    path
  in
  let manifest_path = package ~name:"package" ~world:"" in
  (* A package that keeps shared storage is the operator's alone to read. *)
  let storage_manifest_path =
    package ~name:"storage-package" ~world:"[world]\nshared_storage = true\n"
  in
  write_raw (Filename.concat addons_dir "shared.toml")
    (Printf.sprintf
       {|id = "shared-addon"
enabled = false
run_id = "r1"
manifest_path = %S
[binding]
sources = []
|}
       manifest_path);
  write_raw (Filename.concat addons_dir "alice.toml")
    (Printf.sprintf
       {|id = "alice-addon"
enabled = false
run_id = "r1"
manifest_path = %S
[binding]
sources = []
[[webhooks]]
id = "receive"
direction = "inbound"
protocol = "masc_v1"
identity = { kind = "keeper", keeper = "alice" }
output_id = "report"
secret_name = "signing"
|}
       manifest_path);
  write_raw (Filename.concat addons_dir "operator.toml")
    (Printf.sprintf
       {|id = "op-addon"
enabled = false
operator_authority = true
run_id = "r1"
manifest_path = %S
[binding]
sources = []
|}
       storage_manifest_path);
  f ~config

let test_patchbay_available_addons_visibility () =
  with_addon_visibility_workspace @@ fun ~config ->
  let make_named_worker name =
    let user_id = id_or_fail "user_id" (Authz_types.User_id.of_string name) in
    {
      (make_worker_caller ~narrowing:Auth.Unnarrowed ()) with
      Auth_gate.principal = Authz_types.Principal.Human user_id;
    }
  in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let alice = make_named_worker "alice" in
  let mallory = make_named_worker "mallory" in
  let query_for caller =
    exec_ok ~config ~caller "{ patchbay { availableAddons { installationId } } }"
    |> gql_member "data" |> gql_member "patchbay"
    |> gql_member "availableAddons" |> gql_list
    |> List.map (fun row -> gql_string (gql_member "installationId" row))
    |> List.sort String.compare
  in
  Alcotest.(check (list string))
    "admin sees Shared, Keeper_only, and Operator_only declarations"
    [ "alice-addon"; "op-addon"; "shared-addon" ]
    (query_for admin);
  (* The package names three outputs. Only a jack the cable grammar accepts is
     offered: "report.v1" holds a '.', and "all" is the name of out.all. *)
  let shared_row =
    exec_ok ~config ~caller:admin
      {|{ patchbay { availableAddons {
        installationId outputs inPorts outPorts
        outJacks { jack signalCases { canNameActor references } }
      } } }|}
    |> gql_member "data" |> gql_member "patchbay"
    |> gql_member "availableAddons" |> gql_list
    |> List.find (fun row ->
           String.equal (gql_string (gql_member "installationId" row)) "shared-addon")
  in
  let report =
    gql_list (gql_member "outJacks" shared_row)
    |> List.find (fun row ->
           String.equal (gql_string (gql_member "jack" row)) "addon:r1/shared-addon.out.report")
    |> gql_member "signalCases" |> gql_list
  in
  Alcotest.(check bool) "an automatic report cannot identify a sender" false
    (List.exists (fun event -> gql_bool (gql_member "canNameActor" event)) report);
  Alcotest.(check (list string)) "the report carries only its published output"
    [ "ADDON_OUTPUT" ]
    (List.concat_map (fun event -> List.map gql_string (gql_list (gql_member "references" event))) report
     |> List.sort_uniq String.compare);
  let strings field = List.map gql_string (gql_list (gql_member field shared_row)) in
  Alcotest.(check (list string))
    "every declared output is listed"
    [ "all"; "report"; "report.v1" ]
    (strings "outputs");
  Alcotest.(check (list string))
    "offered in jacks"
    [ "addon:r1/shared-addon.in.refresh" ]
    (strings "inPorts");
  Alcotest.(check (list string))
    "offered out jacks leave out what the grammar refuses"
    [ "addon:r1/shared-addon.out.report"; "addon:r1/shared-addon.out.all" ]
    (strings "outPorts");
  Alcotest.(check (list string))
    "keeper alice sees Shared and own Keeper_only declaration"
    [ "alice-addon"; "shared-addon" ]
    (query_for alice);
  Alcotest.(check (list string))
    "foreign keeper mallory sees only Shared declaration"
    [ "shared-addon" ]
    (query_for mallory);
  (* With accounts on, no person bears a Keeper's name. *)
  Masc_test_rbac_fixture.with_fixture ~base_path:config.base_path @@ fun fx ->
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"alice" ~engine_name:"alice";
  Alcotest.(check (list string))
    "the owner of alice sees Shared and the declaration of their Keeper"
    [ "alice-addon"; "shared-addon" ]
    (query_for (make_named_worker (Authz_types.User_id.to_string fx.worker_user_id)));
  Alcotest.(check (list string))
    "another person sees only Shared declaration"
    [ "shared-addon" ]
    (query_for mallory)

let test_patchbay_addon_impact () =
  with_addon_visibility_workspace @@ fun ~config ->
  let module Impact = Masc.Patchbay_addon_impact in
  let module F = Patchbay_first_class in
  let config_root = Masc.Patchbay_patch_store.config_root_of config in
  let patches = Patchbay_toml.patches_dir ~config_root in
  mkdir_p patches;
  let declarations =
    Masc.Patchbay_offered_jacks.load_addon_config ~config_root ~base_path:config.base_path
  in
  let find id =
    match List.find_opt (fun (d : Masc.Lane_addon_config.declaration) ->
        String.equal id d.id) declarations.declarations with
    | Some d -> d
    | None -> Alcotest.failf "missing declaration %s" id
  in
  let declaration = find "shared-addon" in
  let owner = F.Mod_addon { run_id = declaration.run_id; installation_id = declaration.id } in
  let address = F.module_addr_to_string owner in
  let patch id body =
    write_raw (Filename.concat patches (id ^ ".toml")) ("[patch]\nname = \"Reader\"\n" ^ body)
  in
  patch "receive" (Printf.sprintf
    "[[cables]]\nid = \"start\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = %S\n"
    (F.in_jack_to_string { target = owner; port = F.In_addon_refresh }));
  patch "send" (Printf.sprintf
    "[[cables]]\nid = \"deliver\"\nfrom = %S\nto = \"keeper:alice.in.inbox\"\n"
    (F.out_jack_to_string { owner; port = F.Out_addon_output "report" }));
  patch "pinned" (Printf.sprintf
    "enabled = false\n[[bays]]\nid = \"reports\"\ntitle = \"Reports\"\nmodules = [%S]\n" address);
  patch "card" (Printf.sprintf "mounted = [%S]\n" address);
  patch "other" "mounted = [\"addon:r2/shared-addon\", \"addon:r1/alice-addon\"]\n";
  let view caller =
    Masc.Patchbay_offered_jacks.visible_declarations
      ~reader:(Masc.Lane_addon_visibility.reader_of_request caller) declarations.declarations
  in
  let operator = view (make_admin_caller ~narrowing:Auth.Unnarrowed ()) in
  let read () =
    Impact.read ~config ~visible:operator ~declaration
  in
  let ids (result : Impact.t) =
    List.map (fun (r : Impact.reference) -> r.name) result.references |> List.sort String.compare
  in
  let result = read () in
  Alcotest.(check bool) "a readable set of patches" true result.complete;
  Alcotest.(check (list string)) "both ends, mounted cards and disabled pins of this address"
    ["card"; "pinned"; "receive"; "send"] (ids result);
  let ins, outs = Impact.preview declaration.package in
  let at_address = List.map (fun port -> address ^ "." ^ port) in
  Alcotest.(check (list string)) "preview inputs are offered after installation"
    result.inputs (at_address ins);
  Alcotest.(check (list string)) "reserved and unaddressable outputs never get preview jacks"
    result.outputs (at_address outs);
  let visible = view (make_worker_caller ~narrowing:Auth.Unnarrowed ()) in
  let restricted = Impact.read ~config ~visible ~declaration in
  Alcotest.(check (list string)) "the shared input is visible" result.inputs restricted.inputs;
  Alcotest.(check (list string)) "a port does not disclose its peer" [] (ids restricted);
  Alcotest.(check bool) "restricted patch visibility is incomplete" false restricted.complete;
  let hidden = Impact.read ~config ~visible ~declaration:(find "alice-addon") in
  Alcotest.(check (list string)) "another Keeper's private ports are hidden"
    [] (hidden.inputs @ hidden.outputs);
  let edited = Fs_compat.load_file declaration.source_path ^ "\n# updated notes\n" in
  let changed = Impact.read ~config ~visible
      ~declaration:{declaration with source_revision = Agent_core_sha256.digest_string edited} in
  Alcotest.(check bool) "jacks from another revision cannot fill this inspection" true
    (not changed.complete && changed.inputs = [] && changed.outputs = []);
  patch "receive" "enabled = [";
  let partial = read () in
  Alcotest.(check bool) "a refused patch leaves the read incomplete" false partial.complete;
  Alcotest.(check (list string)) "remaining links are still available"
    ["card"; "pinned"; "send"] (ids partial)

(* A declaration directory the server cannot read is not "no add-on
   installed": the person's MCP tool masc_my_patch_jacks names it for every
   reader. An invalid declaration file is named to the operator only, since
   another reader cannot be told which add-on it would have been. *)
let test_patchbay_refused_addons_name_an_unreadable_declaration_load () =
  with_workspace @@ fun ~base_path ~config:_ ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let addons_dir = Masc.Lane_addon_config.directory ~config_root in
  let refused_for caller =
    let module Offered = Masc.Patchbay_offered_jacks in
    let module Visibility = Masc.Lane_addon_visibility in
    let reader = Visibility.reader_of_request caller in
    Offered.load_addon_config ~base_path ~config_root
    |> Offered.refused_addons ~access:reader.Visibility.access
    |> List.map (fun (refused : Offered.refused_addon) ->
           Patchbay_toml.refused_reason_to_string refused.addon_reason)
  in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  Alcotest.(check (list string))
    "no declaration directory refuses nothing" [] (refused_for admin);
  if Sys.file_exists addons_dir then Sys.rmdir addons_dir;
  Fs_compat.mkdir_p (Filename.dirname addons_dir);
  write_raw addons_dir "a file where the declaration directory goes";
  Alcotest.(check (list string))
    "the operator reads the unreadable directory" [ "io_error" ]
    (refused_for admin);
  Alcotest.(check (list string))
    "a worker reads the unreadable directory too" [ "io_error" ]
    (refused_for worker);
  Sys.remove addons_dir;
  Fs_compat.mkdir_p addons_dir;
  write_raw (Filename.concat addons_dir "broken.toml") "not = [a declaration";
  Alcotest.(check (list string))
    "the operator reads the invalid declaration" [ "invalid_schema" ]
    (refused_for admin);
  Alcotest.(check (list string))
    "a worker is not told about the invalid declaration" [] (refused_for worker)

(* Whether a jack can ring, as the rack reads it. A Gate a ringing cable
   triggers rings its out.fire, so the cable of the count-to-5 patch that
   starts from [utility:still-counting.out.fire] is produced. An add-on's
   jack rings only for an add-on the server runs: present under its own run
   id, enabled, one the reader may see, and announcing the output or taking
   actions. Inside a patch an action completes only when a cable asks for it
   from a patch with operator authority: the same patch, or another one that
   is on. *)
let test_patchbay_produced_counts_utility_outputs_and_installed_addons () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let patches_dir = Patchbay_toml.patches_dir ~config_root in
  let addons_dir = Masc.Lane_addon_config.directory ~config_root in
  (* Jacks as the cable grammar prints them. Each add-on runs under the run
     id [run_of] gives its installation unless a cable names another. *)
  let module FC = Patchbay_first_class in
  let run_of installation_id = "run-" ^ installation_id in
  let addon_at ?run_id installation_id =
    FC.Mod_addon
      {
        run_id = Option.value run_id ~default:(run_of installation_id);
        installation_id;
      }
  in
  let out_of owner port = FC.out_jack_to_string { FC.owner; port } in
  let in_of target port = FC.in_jack_to_string { FC.target; port } in
  let inbox_of keeper = in_of (FC.Mod_keeper keeper) FC.In_keeper_inbox in
  let gate_slug =
    match FC.validate_slug "still-counting" with
    | Ok slug -> slug
    | Error reason -> Alcotest.fail reason
  in
  mkdir_p patches_dir;
  Fs_compat.mkdir_p addons_dir;
  (* [acting] announces [report], keeps the exact output [grade] to itself,
     names the action tool [lane_act] and exports [lookup]. [exporting]
     announces [report] and exports [lookup] with no action tool, so every
     act it is asked for is refused. *)
  let package ~id ~contributions ~world =
    Printf.sprintf
      {|id = %S
revision = "1"
title = "Produced Fixture"
contributions = [%s]
image = "fixture/image"
command = ["fixture"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
%s|}
      id contributions world
  in
  write_raw
    (Filename.concat base_path "grade.json")
    {|{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"],"additionalProperties":false}|};
  let acting_package ~name ~world =
    let path = Filename.concat base_path (name ^ ".toml") in
    write_raw path
    (package ~id:"acting-pkg" ~contributions:{|"observe", "act"|}
       ~world:
         (Printf.sprintf
            {|[world]
exact_protocol = %d
%s[world.outputs.report]
all_lanes = true
[world.exact_outputs.grade]
schema = "grade.json"
[world.actions]
tool = "lane_act"
[world.tools]
export = ["lookup"]
|}
            Masc.Lane_addon_types.exact_protocol world));
    path
  in
  let acting = acting_package ~name:"acting" ~world:"" in
  (* Who may read a declaration follows its package and binding: one whose
     package keeps shared storage reads as the operator's alone
     ([Lane_addon_binding_visibility.declaration_desired_visibility]), and the runtime
     admits it only with operator_authority. [operator_authority] by itself
     hides nothing. *)
  let operator_only =
    acting_package ~name:"operator-only" ~world:"shared_storage = true\n"
  in
  let exporting = Filename.concat base_path "exporting.toml" in
  write_raw exporting
    (package ~id:"exporting-pkg" ~contributions:{|"observe"|}
       ~world:
         {|[world.outputs.report]
all_lanes = true
[world.tools]
export = ["lookup"]
|});
  let webhook_plugin = Filename.concat base_path "webhook-plugin.toml" in
  write_raw webhook_plugin
    (package ~id:"webhook-plugin" ~contributions:{|"observe"|}
       ~world:{|[world.tools]
export = ["publish", "lookup"]
|});
  (* Each declaration runs under its own run id. *)
  let declare ?(operator_authority = false) ?(webhook = false) ?(manifest_path = acting) ~id ~enabled ()
      =
    let binding = "[binding]\nsources = []\n" in
    let extension = if webhook then {|[[webhooks]]
id="external"
direction="outbound"
protocol="masc_v1"
identity={kind="installation"}
action_id="publish"
destination="https://receiver.example.test/events"
secret_name="signing"
|} else "" in
    write_raw
      (Filename.concat addons_dir (id ^ ".toml"))
      (Printf.sprintf
         {|id = %S
enabled = %b
operator_authority = %b
run_id = %S
manifest_path = %S
%s|}
         id enabled (operator_authority || webhook) (run_of id) manifest_path (binding ^ extension))
  in
  declare ~id:"reports" ~enabled:true ();
  declare ~id:"paused" ~enabled:false ();
  declare ~id:"guarded" ~enabled:true ~operator_authority:true ~manifest_path:operator_only ();
  declare ~id:"exporter" ~enabled:true ~manifest_path:exporting ();
  declare ~id:"webhook-plugin" ~enabled:true ~manifest_path:webhook_plugin ~webhook:true ();
  let cable ~id ~from ~to_ =
    Printf.sprintf
      "[[cables]]\nid = %S\nfrom = %S\nto = %S\nwake = \"now\"\n\
       when = \"any\"\nexclude_actor = false\n\n"
      id from to_
  in
  let patch_head ?(operator_authority = false) name =
    Printf.sprintf
      "[patch]\nname = %S\ndescription = \"\"\nenabled = true\n\
       operator_authority = %b\n\n"
      name operator_authority
  in
  write_raw
    (Filename.concat patches_dir "count-to-5.toml")
    (patch_head "Count to 5"
    ^ Printf.sprintf "[[utilities]]\nid = %S\nkind = \"gate\"\ngate = \"true\"\n\n"
        (FC.slug_to_string gate_slug)
    ^ cable ~id:"turn-to-gate" ~from:(out_of (FC.Mod_keeper "c") FC.Out_turn_closed)
        ~to_:(in_of (FC.Mod_utility gate_slug) FC.In_utility_trigger)
    ^ cable ~id:"gate-to-c" ~from:(out_of (FC.Mod_utility gate_slug) FC.Out_utility_fire)
        ~to_:(inbox_of "c"));
  write_raw
    (Filename.concat patches_dir "addon-outputs.toml")
    (patch_head "Add-on outputs"
    ^ cable ~id:"runs" ~from:(out_of (addon_at "reports") (FC.Out_addon_output "report"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"exact" ~from:(out_of (addon_at "reports") (FC.Out_addon_output "grade"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"other-run"
        ~from:
          (out_of
             (addon_at ~run_id:(run_of "paused") "reports")
             (FC.Out_addon_output "report"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"disabled"
        ~from:(out_of (addon_at "paused") (FC.Out_addon_output "report"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"not-installed"
        ~from:(out_of (addon_at "missing") (FC.Out_addon_output "report"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"operator-only"
        ~from:(out_of (addon_at "guarded") (FC.Out_addon_output "report"))
        ~to_:(inbox_of "c"));
  (* An in.act cable needs operator authority. [asker] never hears anything
     here, so no cable closes a loop. *)
  write_raw
    (Filename.concat patches_dir "addon-actions.toml")
    (patch_head ~operator_authority:true "Add-on actions"
    ^ cable ~id:"ask-reports" ~from:(out_of (FC.Mod_keeper "asker") FC.Out_turn_closed)
        ~to_:(in_of (addon_at "reports") (FC.In_addon_act "publish"))
    ^ cable ~id:"completed"
        ~from:(out_of (addon_at "reports") (FC.Out_addon_action_completed "publish"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"completed-unasked"
        ~from:(out_of (addon_at "reports") (FC.Out_addon_action_completed "archive"))
        ~to_:(inbox_of "c")
    ^ cable ~id:"ask-exporter" ~from:(out_of (FC.Mod_keeper "asker") FC.Out_turn_closed)
        ~to_:(in_of (addon_at "exporter") (FC.In_addon_act "lookup"))
    ^ cable ~id:"exporter-completed"
        ~from:(out_of (addon_at "exporter") (FC.Out_addon_action_completed "lookup"))
        ~to_:(inbox_of "c"));
  (* No cable of this patch asks for [publish]; the Add-on actions patch
     does, and the engine sends the completion to every patch it runs. *)
  write_raw
    (Filename.concat patches_dir "addon-listener.toml")
    (patch_head "Add-on listener"
    ^ cable ~id:"heard-elsewhere"
        ~from:(out_of (addon_at "reports") (FC.Out_addon_action_completed "publish"))
        ~to_:(inbox_of "c"));
  let snapshot_for caller =
    exec_ok ~config ~caller
      "{ patchbay { patches { id cables { id fromJack fromJackProduced } } \
       availableAddons { installationId inPorts outJacks { jack produced } } } }"
    |> gql_member "data" |> gql_member "patchbay"
  in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let plugin = addon_at "webhook-plugin" in
  let plugin_patch = patch_head ~operator_authority:true "Declared plugin ports"
    ^ cable ~id:"to-plugin" ~from:(out_of (FC.Mod_keeper "asker") FC.Out_turn_closed)
        ~to_:(in_of plugin (FC.In_addon_act "publish"))
    ^ cable ~id:"plugin-ack" ~from:(out_of plugin (FC.Out_addon_action_completed "publish"))
        ~to_:(inbox_of "c") in
  let variables = `Assoc ["id",`String "webhook-plugin-patch";"toml",`String plugin_patch] in
  let draft = exec_ok ~config ~caller:admin ~variables_json:variables
    {|query($id: String!, $toml: String!) {
      patchbayDraft(patchId:$id,toml:$toml) { __typename ... on PatchbayDraftView { patch { id } } }
    }|} |> gql_member "data" |> gql_member "patchbayDraft" in
  Alcotest.(check string) "the editor accepts the exact host action"
    "PatchbayDraftView" (gql_string (gql_member "__typename" draft));
  let saved = exec_ok ~config ~caller:admin ~variables_json:variables
    {|mutation($id: String!, $toml: String!) {
      savePatch(id:$id,toml:$toml,createOnly:true) { __typename ... on SavePatchSuccess { patch { id } } }
    }|} |> gql_member "data" |> gql_member "savePatch" in
  Alcotest.(check string) "the authorized host cable saves through GraphQL"
    "SavePatchSuccess" (gql_string (gql_member "__typename" saved));
  let snap = snapshot_for admin in
  let patch_in snap id =
    match
      List.find_opt
        (fun row -> String.equal (gql_string (gql_member "id" row)) id)
        (gql_list (gql_member "patches" snap))
    with
    | Some row -> row
    | None -> Alcotest.failf "patch %s is not in the snapshot" id
  in
  let patch = patch_in snap in
  let jacks rows =
    List.map
      (fun row ->
        (gql_string (gql_member "jack" row), gql_bool (gql_member "produced" row)))
      rows
  in
  let cable_produced_in patch_row cable_id =
    match
      List.find_opt
        (fun row -> String.equal (gql_string (gql_member "id" row)) cable_id)
        (gql_list (gql_member "cables" patch_row))
    with
    | Some row -> gql_bool (gql_member "fromJackProduced" row)
    | None -> Alcotest.failf "cable %s is not in the patch" cable_id
  in
  let cable_produced patch_id = cable_produced_in (patch patch_id) in
  Alcotest.(check bool)
    "a cable from the Gate's out.fire is produced" true
    (cable_produced "count-to-5" "gate-to-c");
  Alcotest.(check bool)
    "a cable from a Keeper's turn_closed is produced" true
    (cable_produced "count-to-5" "turn-to-gate");
  List.iter
    (fun (label, patch_id, cable_id, want) ->
      Alcotest.(check bool) label want (cable_produced patch_id cable_id))
    [
      ("an output of an add-on the server runs is produced", "addon-outputs", "runs", true);
      ("an exact output is not announced, so not produced", "addon-outputs", "exact", false);
      ( "an installation named under another run id is not produced",
        "addon-outputs", "other-run", false );
      ("an output of a disabled add-on is not produced", "addon-outputs", "disabled", false);
      ( "an output of an add-on nobody installed is not produced",
        "addon-outputs", "not-installed", false );
      ( "the operator sees an operator-only add-on's output as produced",
        "addon-outputs", "operator-only", true );
      ( "an action a cable asks of an add-on with an action tool completes",
        "addon-actions", "completed", true );
      ( "an action no cable asks for does not complete",
        "addon-actions", "completed-unasked", false );
      ( "an action another running patch asks for completes here too",
        "addon-listener", "heard-elsewhere", true );
      ( "the stored explicit webhook port can signal its completion",
        "webhook-plugin-patch", "plugin-ack", true );
      ( "an add-on with no action tool or webhook completes no action",
        "addon-actions", "exporter-completed", false );
    ];
  let worker_snap = snapshot_for worker in
  Alcotest.(check bool)
    "a worker who cannot see that add-on reads its output as not produced"
    false
    (cable_produced_in (patch_in worker_snap "addon-outputs") "operator-only");
  Alcotest.(check bool)
    "the worker still reads an add-on everyone sees as produced" true
    (cable_produced_in (patch_in worker_snap "addon-outputs") "runs");
  let offered installation_id =
    match
      List.find_opt
        (fun row ->
          String.equal (gql_string (gql_member "installationId" row))
            installation_id)
        (gql_list (gql_member "availableAddons" snap))
    with
    | Some row -> jacks (gql_list (gql_member "outJacks" row))
    | None -> Alcotest.failf "add-on %s is not offered" installation_id
  in
  let plugin_row = List.find (fun row ->
    String.equal (gql_string (gql_member "installationId" row)) "webhook-plugin")
    (gql_list (gql_member "availableAddons" snap)) in
  Alcotest.(check (list string)) "only the host-bound export is an input in the editor"
    [in_of plugin FC.In_addon_refresh; in_of plugin (FC.In_addon_act "publish")]
    (List.map gql_string (gql_list (gql_member "inPorts" plugin_row)));
  (* The dashboard's card drop must use the same executable inputs as
     its individual jacks. Exported tools without a host binding are not
     offered as actions by an export-only package. *)
  let dock_card ?port installation =
    let answers = match port with None -> [] | Some key ->
      [`Assoc ["fieldId",`String "in_port";"text",`String key]] in
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc ["toml",`String plugin_patch;
        "target",`Assoc ["inCard",`String (FC.module_addr_to_string (addon_at installation))];
        "answers",`List answers])
      {|query($toml:String!, $target:PatchbayDockTargetInput!, $answers:[PatchbayDockAnswerInput!]!) {
        patchbayDock(patchId:"webhook-plugin-patch",toml:$toml,
          subject:{cableFromJack:"keeper:dock-source.out.turn_closed"},target:$target,answers:$answers) {
          __typename
          ... on PatchbayDockNeedsAnswers {
            questions { __typename ... on PatchbayDockSelectQuestion { fieldId options { key } } }
          }
          ... on PatchbayDocked { patch { cables { fromJack toJack } } }
        }
      }|} |> gql_member "data" |> gql_member "patchbayDock" in
  let options result =
    Alcotest.(check string) "the actual card drop asks for its input" "PatchbayDockNeedsAnswers"
      (gql_string (gql_member "__typename" result));
    gql_member "questions" result |> gql_list
    |> List.find (fun question -> gql_string_opt (gql_member "fieldId" question)=Some "in_port")
    |> gql_member "options" |> gql_list |> List.map (fun option -> gql_string (gql_member "key" option)) in
  Alcotest.(check (list string)) "card drop offers only refresh and the bound publish action"
    ["refresh";"act:publish"] (options (dock_card "webhook-plugin"));
  Alcotest.(check (list string)) "a package with its own action tool retains its advertised actions"
    ["refresh";"act:lane_act";"act:lookup"] (options (dock_card "reports"));
  List.iter (fun (port,target_port) ->
    let docked = dock_card ~port "webhook-plugin" in
    Alcotest.(check string) ("card intake accepts " ^ port) "PatchbayDocked"
      (gql_string (gql_member "__typename" docked));
    let cables = gql_member "patch" docked |> gql_member "cables" |> gql_list in
    Alcotest.(check bool) "the selected input is wired in the returned document" true
      (List.exists (fun cable -> gql_string (gql_member "fromJack" cable)="keeper:dock-source.out.turn_closed"
        && gql_string (gql_member "toJack" cable)=in_of plugin target_port) cables);
    Alcotest.(check bool) "the already stored publish cable is preserved" true
      (List.exists (fun cable -> gql_string (gql_member "fromJack" cable)=out_of (FC.Mod_keeper "asker") FC.Out_turn_closed
        && gql_string (gql_member "toJack" cable)=in_of plugin (FC.In_addon_act "publish")) cables))
    ["refresh",FC.In_addon_refresh;"act:publish",FC.In_addon_act "publish"];
  let offered_as installation_id rows =
    List.map
      (fun (port, want) -> (out_of (addon_at installation_id) port, want))
      rows
  in
  (* The jacks an add-on of the [acting] package offers, in the order the
     snapshot lists them, and whether each rings for [reports]. Outside a
     patch no cable asks for an action yet, so any action of an add-on with
     an action tool is offered as one that can complete. *)
  let acting_rows =
    [
      (FC.Out_addon_output "report", true);
      (FC.Out_addon_exact "grade", false);
      (FC.Out_addon_action_completed "lane_act", true);
      (FC.Out_addon_action_completed "lookup", true);
      (FC.Out_all, true);
    ]
  in
  Alcotest.(check (list (pair string bool)))
    "the add-on the server runs offers its jacks as it announces and acts"
    (offered_as "reports" acting_rows)
    (offered "reports");
  Alcotest.(check (list (pair string bool)))
    "only the bound port of the export-only plugin can complete"
    (offered_as "webhook-plugin"
       [(FC.Out_addon_action_completed "lookup", false);
        (FC.Out_addon_action_completed "publish", true); (FC.Out_all, true)])
    (offered "webhook-plugin");
  Alcotest.(check (list (pair string bool)))
    "an add-on that only exports tools offers no action as completing"
    (offered_as "exporter"
       [
         (FC.Out_addon_output "report", true);
         (FC.Out_addon_action_completed "lookup", false);
         (FC.Out_all, true);
       ])
    (offered "exporter");
  Alcotest.(check (list (pair string bool)))
    "a disabled add-on offers its jacks as not produced"
    (offered_as "paused"
       (List.map (fun (port, (_ : bool)) -> (port, false)) acting_rows))
    (offered "paused");
  (* A request leaves only while no model table is written for its output. A
     table that is off keeps it too. *)
  let grade_leaves lanes =
    (match
       Runtime_exact_output_registry.publish ~cli_runtime_ids:[] ~lanes
         (Exact_output_fixture.resolver_snapshot ~source:"exact output jacks"
            [ { Exact_output_fixture.id = "only"; base_url = "http://127.0.0.1:9" } ])
     with
    | Ok (_ : Runtime_exact_output_registry.t) -> ()
    | Error error ->
        Alcotest.fail (Runtime_exact_output_registry.publication_error_to_string error));
    let reports =
      gql_list (gql_member "availableAddons" (snapshot_for admin))
      |> List.find (fun row ->
             String.equal (gql_string (gql_member "installationId" row)) "reports")
    in
    List.assoc
      (out_of (addon_at "reports") (FC.Out_addon_exact "grade"))
      (jacks (gql_list (gql_member "outJacks" reports)))
  in
  let table ~enabled : Runtime_schema.exact_output_lane_decl =
    { owner = Option.get (Runtime_schema.exact_lane_owner_of_key "reports/grade")
    ; enabled
    ; steps = Own []
    ; slot_ids = [ "only" ]
    ; max_output_tokens = None
    }
  in
  Fun.protect
    ~finally:(fun () ->
      ignore (Runtime_exact_output_registry.unpublish () : (unit, _) result))
    (fun () ->
      Alcotest.(check (list bool))
        "no table, a table, a table that is off" [ true; false; false ]
        (List.map grade_leaves
           [ []; [ table ~enabled:true ]; [ table ~enabled:false ] ]));
  (* An unsaved draft answers from the same narrowed declarations as the
     snapshot, so the worker cannot learn through a draft that an add-on it
     cannot see is installed. *)
  let draft_produced caller =
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc
           [
             ("patchId", `String "draft");
             ( "toml",
               `String
                 (patch_head "Draft"
                 ^ cable ~id:"guarded"
                     ~from:
                       (out_of (addon_at "guarded")
                          (FC.Out_addon_output "report"))
                     ~to_:(inbox_of "c")) );
           ])
      {|query($patchId: String!, $toml: String!) {
          patchbayDraft(patchId: $patchId, toml: $toml) {
            __typename
            ... on PatchbayDraftView { patch { id cables { id fromJack fromJackProduced } } }
            ... on PatchValidationFailure { reason }
          }
        }|}
    |> gql_member "data" |> gql_member "patchbayDraft" |> gql_member "patch"
    |> fun patch_row -> cable_produced_in patch_row "guarded"
  in
  Alcotest.(check bool)
    "the operator's draft reads the operator-only add-on's output as produced"
    true (draft_produced admin);
  Alcotest.(check bool)
    "the worker's draft reads the same output as not produced" false
    (draft_produced worker)

let test_patchbay_mounted_bays_and_layout () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let patch_fields =
    {|id toml mounted
      bays { bayId title modules }
      layout {
        bays { index bayId title pinned modules { address kind slotIndex } }
        cables { cableId geometry fromBay fromSlot toBay toSlot }
      }|}
  in
  let save_mutation =
    Printf.sprintf
      {|mutation($id: String!, $toml: String!) {
          savePatch(id: $id, toml: $toml) {
            __typename
            ... on SavePatchSuccess { patch { %s } }
            ... on PatchValidationFailure { reason }
            ... on PatchAuthorityDenied { reason }
          }
        }|}
      patch_fields
  in
  let run_save id toml =
    exec_ok ~config ~caller:worker ~allow_mutations:true
      ~variables_json:(`Assoc [ ("id", `String id); ("toml", `String toml) ])
      save_mutation
    |> gql_member "data" |> gql_member "savePatch"
  in
  let cable id from_jack to_jack =
    Printf.sprintf
      "\n[[cables]]\nid = \"%s\"\nfrom = \"%s\"\nto = \"%s\"\nwake = \"now\"\n\
       when = \"any\"\nexclude_actor = false\n"
      id from_jack to_jack
  in
  let has_substr ~needle text =
    let nlen = String.length needle in
    let tlen = String.length text in
    let rec loop i =
      if i > tlen - nlen then false
      else if String.equal (String.sub text i nlen) needle then true
      else loop (i + 1)
    in
    nlen = 0 || (tlen >= nlen && loop 0)
  in
  (* One pinned stage, a card with no cable, a two-way fan-out that joins
     again, and a cable back from the join to one branch. *)
  let diamond_toml =
    "[patch]\nname = \"Diamond\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\nmounted = [\"tool:masc_transition\"]\n\n\
     [[bays]]\nid = \"intake\"\ntitle = \"입구\"\nmodules = [\"domain:tasks\"]\n"
    ^ cable "f1" "domain:tasks.out.task_submitted" "keeper:a.in.inbox"
    ^ cable "f2" "domain:tasks.out.task_submitted" "keeper:b.in.inbox"
    ^ cable "j1" "keeper:a.out.task_submitted" "keeper:na.in.inbox"
    ^ cable "j2" "keeper:b.out.task_submitted" "keeper:na.in.inbox"
    ^ cable "fb" "keeper:na.out.turn_closed" "keeper:a.in.inbox"
  in
  let saved = run_save "diamond" diamond_toml in
  Alcotest.(check string)
    "patch with mounted and bays saves" "SavePatchSuccess"
    (gql_string (gql_member "__typename" saved));
  let check_patch label patch =
    Alcotest.(check (list string))
      (label ^ ": mounted") [ "tool:masc_transition" ]
      (List.map gql_string (gql_list (gql_member "mounted" patch)));
    Alcotest.(check (list (triple string string (list string))))
      (label ^ ": pinned bays")
      [ ("intake", "입구", [ "domain:tasks" ]) ]
      (List.map
         (fun bay ->
           ( gql_string (gql_member "bayId" bay),
             gql_string (gql_member "title" bay),
             List.map gql_string (gql_list (gql_member "modules" bay)) ))
         (gql_list (gql_member "bays" patch)));
    let toml = gql_string (gql_member "toml" patch) in
    Alcotest.(check bool)
      (label ^ ": toml keeps mounted") true
      (has_substr ~needle:"mounted = [\"tool:masc_transition\"]" toml);
    Alcotest.(check bool)
      (label ^ ": toml keeps the bay") true
      (has_substr ~needle:"[[bays]]\nid = \"intake\"" toml);
    let layout = gql_member "layout" patch in
    let stage bay =
      ( gql_int (gql_member "index" bay),
        gql_string (gql_member "bayId" bay),
        gql_bool (gql_member "pinned" bay) )
    in
    let cards bay =
      List.map
        (fun card ->
          ( gql_string (gql_member "address" card),
            gql_string (gql_member "kind" card),
            gql_int (gql_member "slotIndex" card) ))
        (gql_list (gql_member "modules" bay))
    in
    let bays = gql_list (gql_member "bays" layout) in
    Alcotest.(check (list (triple int string bool)))
      (label ^ ": stages left to right")
      [
        (0, "intake", true);
        (1, "stage-1", false);
        (2, "stage-2", false);
        (3, "stage-3", false);
      ]
      (List.map stage bays);
    Alcotest.(check (list (list (triple string string int))))
      (label ^ ": one card per module, top to bottom")
      [
        [ ("domain:tasks", "TASKS", 0) ];
        [ ("tool:masc_transition", "TOOL", 0) ];
        [ ("keeper:a", "KEEPER", 0); ("keeper:b", "KEEPER", 1) ];
        [ ("keeper:na", "KEEPER", 0) ];
      ]
      (List.map cards bays);
    Alcotest.(check (list (pair string (pair string (list int)))))
      (label ^ ": cable runs")
      [
        ("f1", ("FORWARD", [ 0; 0; 2; 0 ]));
        ("f2", ("FORWARD", [ 0; 0; 2; 1 ]));
        ("j1", ("FORWARD", [ 2; 0; 3; 0 ]));
        ("j2", ("FORWARD", [ 2; 1; 3; 0 ]));
        ("fb", ("FEEDBACK", [ 3; 0; 2; 0 ]));
      ]
      (List.map
         (fun routed ->
           ( gql_string (gql_member "cableId" routed),
             ( gql_string (gql_member "geometry" routed),
               List.map
                 (fun key -> gql_int (gql_member key routed))
                 [ "fromBay"; "fromSlot"; "toBay"; "toSlot" ] ) ))
         (gql_list (gql_member "cables" layout)))
  in
  check_patch "savePatch" (gql_member "patch" saved);
  let listed =
    exec_ok ~config ~allow_mutations:false
      (Printf.sprintf "{ patchbay { patches { %s } } }" patch_fields)
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list
  in
  (match listed with
  | [ patch ] -> check_patch "Query.patchbay" patch
  | other ->
      Alcotest.failf "expected one patch from Query.patchbay, got %d"
        (List.length other));
  (* A patch with neither key lays out from its cables alone. *)
  let plain =
    run_save "plain"
      ("[patch]\nname = \"Plain\"\ndescription = \"\"\nenabled = true\n\
        operator_authority = false\n"
      ^ cable "c1" "domain:tasks.out.task_submitted" "keeper:a.in.inbox")
  in
  let plain_patch = gql_member "patch" plain in
  Alcotest.(check int)
    "no mounted" 0
    (List.length (gql_list (gql_member "mounted" plain_patch)));
  Alcotest.(check int)
    "no pinned bays" 0
    (List.length (gql_list (gql_member "bays" plain_patch)));
  Alcotest.(check (list (pair string bool)))
    "two automatic stages"
    [ ("stage-1", false); ("stage-2", false) ]
    (List.map
       (fun bay ->
         (gql_string (gql_member "bayId" bay), gql_bool (gql_member "pinned" bay)))
       (gql_list (gql_member "bays" (gql_member "layout" plain_patch))));
  (* A bay that pins a module twice is refused before anything is written. *)
  let refused =
    run_save "twice"
      "[patch]\nname = \"Twice\"\n\n[[bays]]\nid = \"b1\"\nmodules = [\"keeper:a\"]\n\n\
       [[bays]]\nid = \"b2\"\nmodules = [\"keeper:a\"]\n"
  in
  Alcotest.(check string)
    "a module pinned in two bays is refused" "PatchValidationFailure"
    (gql_string (gql_member "__typename" refused))

let test_patchbay_out_jacks_produced () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let groups_dir = Filename.concat config_root "groups" in
  let patches_dir = Filename.concat config_root "patches" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p groups_dir;
  mkdir_p patches_dir;
  mkdir_p keepers_dir;
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "alice.toml")
    "[keeper]\nname = \"alice\"\ngroup = \"reviewers\"\ninstructions = \"hi\"\n";
  write_raw (Filename.concat patches_dir "prod-check.toml")
    "[patch]\nname = \"Producer Check\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-live\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alice.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-dead\"\nfrom = \"tool:masc_transition.out.called\"\n\
     to = \"keeper:alice.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  (* RFC §7.9: PatchbayOutJack is not a Node and must not carry an id field. *)
  let type_json =
    exec_ok ~config ~allow_mutations:false
      {|{ __type(name: "PatchbayOutJack") { fields { name } } }|}
    |> gql_member "data" |> gql_member "__type"
  in
  let field_names =
    gql_list (gql_member "fields" type_json)
    |> List.map (fun f -> gql_string (gql_member "name" f))
  in
  Alcotest.(check bool) "an offered jack has no Node id" false
    (List.exists (String.equal "id") field_names);
  let snap =
    exec_ok ~config ~allow_mutations:false
      {|{
          patchbay {
            outJacks { jack produced exampleInput signalCases { canNameActor filters references } }
            groups { id outJacks { jack produced } }
            localSignals { output signalCases { canNameActor filters references } }
            patches { id cables { id fromJack fromJackProduced } }
          }
        }|}
    |> gql_member "data" |> gql_member "patchbay"
  in
  let jack_row rows target =
    match
      List.find_opt
        (fun r -> String.equal (gql_string (gql_member "jack" r)) target)
        rows
    with
    | Some r -> r
    | None -> Alcotest.failf "missing outJack %s" target
  in
  let out_jacks = gql_list (gql_member "outJacks" snap) in
  let example jack = jack_row out_jacks jack |> gql_member "exampleInput" |> gql_string_opt in
  Alcotest.(check (option string)) "a request from a team requires a member"
    (Some "MEMBER_APPROVAL") (example "group:reviewers.out.approval_requested");
  Alcotest.(check (option string)) "a personal request already binds the sender"
    (Some "APPROVAL") (example "keeper:alice.out.approval_requested");
  Alcotest.(check (option string)) "a workspace decision takes a producer"
    (Some "VERDICT") (example "domain:verifier.out.verdict_stopped");
  Alcotest.(check (option string)) "a submission takes an actor"
    (Some "TASK") (example "domain:tasks.out.task_submitted");
  Alcotest.(check (option string)) "an entire stream cannot choose an event for the user"
    None (example "domain:verifier.out.all");
  let fields jack = jack_row out_jacks jack |> gql_member "signalCases" |> gql_list in
  let local output =
    gql_list (gql_member "localSignals" snap)
    |> List.find (fun r -> String.equal (gql_string (gql_member "output" r)) output)
    |> gql_member "signalCases" |> gql_list
  in
  let carries field item row =
    gql_member field row |> gql_list
    |> List.exists (fun v -> String.equal item (gql_string v))
  in
  let supports rows field item = List.exists (carries field item) rows in
  let can_exclude = List.exists (fun row -> gql_member "canNameActor" row |> gql_bool) in
  let group = fields "group:reviewers.out.all" in
  let rejected = List.filter (carries "filters" "VERDICT_REJECTED") group in
  Alcotest.(check bool) "some events heard by a group can identify an actor"
    true (can_exclude group);
  Alcotest.(check bool) "the rejection branch still carries a verification receipt"
    true (supports rejected "references" "VERIFICATION");
  Alcotest.(check bool) "filtering to rejections drops the submission actor"
    false (can_exclude rejected);
  Alcotest.(check bool) "a check run does not pass a verdict filter"
    false (supports rejected "references" "CHECK");
  let submitted = fields "domain:tasks.out.task_submitted" in
  Alcotest.(check bool) "a contract can go to a reviewer other than its submitter"
    true (can_exclude submitted);
  Alcotest.(check bool) "a submission can carry the review receipt"
    true (supports submitted "references" "VERIFICATION");
  Alcotest.(check bool) "the receipt is absent on creation"
    false (supports (fields "domain:tasks.out.task_created") "references" "VERIFICATION");
  Alcotest.(check bool) "all task events include those with a linked goal"
    true (supports (fields "domain:tasks.out.all") "filters" "GOAL_ID");
  Alcotest.(check bool) "a task stream does not carry verifier decisions"
    false (supports (fields "domain:tasks.out.all") "filters" "VERDICT_APPROVED");
  let stopped = fields "domain:verifier.out.verdict_stopped" in
  Alcotest.(check bool) "a stalled revision is a rejection"
    true (supports stopped "filters" "VERDICT_REJECTED");
  Alcotest.(check bool) "a stalled revision cannot be an approval"
    false (supports stopped "filters" "VERDICT_APPROVED");
  Alcotest.(check bool) "a verdict about Alice's work does not make her the deciding actor"
    false (can_exclude (fields "keeper:alice.out.verdict_rejected"));
  Alcotest.(check bool) "neither decision on the verifier stream can exclude the producer"
    false (can_exclude (fields "domain:verifier.out.all"));
  let approval = fields "keeper:alice.out.approval_requested" in
  Alcotest.(check bool) "a tool approval can be restricted by tool"
    true (supports approval "filters" "TOOL_NAME");
  Alcotest.(check bool) "approval for a task can name its goal"
    true (supports approval "filters" "GOAL_ID");
  let result = fields "tool:masc_transition.out.succeeded" in
  Alcotest.(check bool) "even a task tool's result has no task reference"
    false (supports result "references" "TASK");
  Alcotest.(check bool) "only the check result carries its run, not an idle notice"
    true (supports (fields "group:reviewers.out.check_failed") "references" "CHECK"
          && not (supports (fields "group:reviewers.out.all_idle") "references" "CHECK"));
  Alcotest.(check bool) "a criterion review records no Keeper as actor"
    false (can_exclude (fields "domain:goals.out.criterion_reviewed"));
  Alcotest.(check bool) "a Keeper can change a goal phase"
    true (can_exclude (fields "domain:goals.out.phase_changed"));
  Alcotest.(check bool) "the original post accompanies a board comment"
    true (supports (fields "domain:board.out.comment_published") "references" "BOARD_POST");
  Alcotest.(check bool) "a new panel's evidence can be required before saving it"
    true (supports (local "PANEL_SETTLED") "references" "PANEL_RUN");
  Alcotest.(check bool) "an answered walk can have an answer attachment"
    true (supports (local "WALK_ANSWERED") "references" "WALK_RESULT");
  Alcotest.(check bool) "a blocked walk has no answer attachment"
    false (supports (local "WALK_BLOCKED") "references" "WALK_RESULT");
  let produced target = jack_row out_jacks target |> gql_member "produced" |> gql_bool in
  Alcotest.(check bool)
    "domain:tasks.out.task_submitted produced" true
    (produced "domain:tasks.out.task_submitted");
  Alcotest.(check bool)
    "keeper:alice.out.turn_closed produced" true
    (produced "keeper:alice.out.turn_closed");
  Alcotest.(check bool)
    "the removed Artifacts source is absent from the catalog" false
    (List.exists (fun row -> String.equal (gql_string (gql_member "jack" row))
       "domain:artifacts.out.artifact_published") out_jacks);
  Alcotest.(check bool)
    "tool:masc_transition.out.succeeded produced" true
    (produced "tool:masc_transition.out.succeeded");
  Alcotest.(check bool)
    "tool:masc_transition.out.called unproduced" false
    (produced "tool:masc_transition.out.called");
  let cables =
    gql_list (gql_member "patches" snap)
    |> List.hd |> gql_member "cables" |> gql_list
  in
  let cable_produced cid =
    cables
    |> List.find (fun c -> String.equal (gql_string (gql_member "id" c)) cid)
    |> gql_member "fromJackProduced" |> gql_bool
  in
  Alcotest.(check bool) "c-live fromJackProduced" true (cable_produced "c-live");
  Alcotest.(check bool) "c-dead fromJackProduced" false (cable_produced "c-dead");
  (* The person's MCP tool masc_my_patch_jacks names its jacks from the same
     reading (RFC a-persons-patch-reaches-their-own-keepers 2.5). *)
  let module Offered = Masc.Patchbay_offered_jacks in
  let module In_jacks = Masc.Patchbay_offered_in_jacks in
  let offer =
    let caller = Masc_test_deps.operator_caller () in
    Offered.load ~config
      ~reader:(Masc.Lane_addon_visibility.reader_of_request caller)
  in
  Alcotest.(check (list (pair string bool)))
    "the snapshot's out jacks are the offer's, in order"
    (List.map
       (fun (view : Offered.out_jack_view) ->
         (Patchbay_first_class.out_jack_to_string view.jack, view.produced))
       offer.out_jacks)
    (List.map
       (fun row -> (gql_string (gql_member "jack" row), gql_bool (gql_member "produced" row)))
       out_jacks);
  let jacks_at address =
    match Patchbay_first_class.parse_module_addr address with
    | Error reason -> Alcotest.fail reason
    | Ok target -> (
        match In_jacks.jacks_at offer target with
        | Some jacks -> jacks
        | None -> Alcotest.failf "%s is not offered" address)
  in
  let in_jacks address =
    List.map
      (fun (view : In_jacks.in_jack_view) ->
        ( Patchbay_first_class.in_jack_to_string view.in_jack,
          match view.authority with
          | Patchbay_first_class.Any_patch -> "any patch"
          | Patchbay_first_class.Vouching_patch -> "a patch that vouches for the Keeper"
          | Patchbay_first_class.Operator_patch -> "an operator's patch" ))
      (jacks_at address).In_jacks.in_jacks
  in
  Alcotest.(check (list (pair string string)))
    "a Keeper takes an event from anyone, and its guest path from a patch that vouches for it"
    [
      ("keeper:alice.in.inbox", "any patch");
      ("keeper:alice.in.connector_turn", "a patch that vouches for the Keeper");
      ("keeper:alice.in.connector_reply", "a patch that vouches for the Keeper");
      ("keeper:alice.in.tool_run", "an operator's patch");
    ]
    (in_jacks "keeper:alice");
  Alcotest.(check (option string))
    "a group's dispatch is an in jack" (Some "any patch")
    (List.assoc_opt "group:reviewers.in.dispatch_one" (in_jacks "group:reviewers"));
  match (jacks_at "group:reviewers").In_jacks.in_jack_forms with
  | [ form ] ->
      let text = In_jacks.in_jack_form_to_string form in
      Alcotest.(check string)
        "the group's quorum is a form" "group:reviewers.in.quorum:<k>" text;
      let filled =
        match String.split_on_char '<' text with
        | [ jack; "k>" ] -> jack ^ "3"
        | _ -> Alcotest.failf "no <k> at the end of %s" text
      in
      Alcotest.(check bool)
        "with a number in place of <k>, the grammar reads that quorum of the group"
        true
        (match Patchbay_first_class.parse_in_jack filled with
         | Ok
             {
               Patchbay_first_class.target = Patchbay_first_class.Mod_group group;
               port = Patchbay_first_class.In_group_quorum 3;
             } ->
             String.equal (Patchbay_first_class.slug_to_string group) "reviewers"
         | Ok _ | Error _ -> false)
  | forms ->
      Alcotest.failf "one form for the one group, got %s"
        (String.concat ", " (List.map In_jacks.in_jack_form_to_string forms))

let suites =
  let open Alcotest in
  [ ( "patchbay view"
    , [ test_case "Query.patchbay snapshot, unresolved statuses, tools"
            `Quick test_patchbay_query
      ; test_case "a passage line names the originating channel or verification"
            `Quick test_patchbay_passage_names_its_source_record
      ; test_case "patchbay reads a replaced tool at the same registry size"
            `Quick test_patchbay_same_count_replacement
      ; test_case "Query.patchbay availableAddons visibility"
            `Quick test_patchbay_available_addons_visibility
      ; test_case "Add-on previews and saved references follow the offered installation"
            `Quick test_patchbay_addon_impact
      ; test_case
            "Query.patchbay produced counts utility outputs and installed add-ons"
            `Quick test_patchbay_produced_counts_utility_outputs_and_installed_addons
      ; test_case "an unreadable declaration load is named to every reader"
            `Quick test_patchbay_refused_addons_name_an_unreadable_declaration_load
      ; test_case "patch mounted, pinned bays and stage layout"
            `Quick test_patchbay_mounted_bays_and_layout
      ; test_case "PatchbayOutJack produced flags and cable fromJackProduced"
            `Quick test_patchbay_out_jacks_produced
      ] )
  ]
