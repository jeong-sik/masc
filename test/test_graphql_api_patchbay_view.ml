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

(* The record keeps the channel of a post that called the owner, so its line
   can say which channel it came from. *)
let test_patchbay_passage_names_the_channel () =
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
    ; cable_id = "owner-called"
    ; ends
    ; envelope =
        Patchbay_connector_path.owner_mention_event ~keeper_name:"desk"
          ~channel_id:"C0123456789" ~event_id:"post-1"
    ; receiver =
        Patchbay_passage.Keeper
          { name = "desk"; wake = Patchbay_first_class.Wake_now }
    ; outcome = Patchbay_passage.Delivered { row_id = None }
    }
  in
  ok_or_fail "append"
    (Masc.Patchbay_passage_store.append ~masc_root:(Workspace.masc_dir config) line);
  let newest =
    exec_ok ~config
      {|{
          patchbayCablePassages(patchId: "calls", cableId: "owner-called",
            fromJack: "keeper:desk.out.owner_mention", toJack: "keeper:desk.in.inbox", limit: 5) {
            ... on PatchbayCablePassageLines { newest { subjectKey channelId } }
          }
        }|}
    |> member "data" |> member "patchbayCablePassages" |> member "newest" |> to_list
  in
  Alcotest.(check (list (pair string (option string))))
    "the post and its channel"
    [ ("post-1", Some "C0123456789") ]
    (List.map
       (fun row ->
         ( row |> member "subjectKey" |> to_string
         , row |> member "channelId" |> to_string_option ))
       newest)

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
          goalThroughput {
            activeGoalCount patchedGroupCount idleVoiceCount busyVoiceCount
            activeCableCount linkedGoalIds
          }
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
  let tp = gql_member "goalThroughput" snap in
  Alcotest.(check int) "patchedGroupCount" 1 (gql_int (gql_member "patchedGroupCount" tp));
  Alcotest.(check int) "idleVoiceCount" 0 (gql_int (gql_member "idleVoiceCount" tp));
  Alcotest.(check int) "busyVoiceCount" 0 (gql_int (gql_member "busyVoiceCount" tp));
  Alcotest.(check int) "activeCableCount" 1 (gql_int (gql_member "activeCableCount" tp));
  Alcotest.(check (list string))
    "linkedGoalIds" [ "goal-alpha" ]
    (List.map gql_string (gql_list (gql_member "linkedGoalIds" tp)))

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
      "{ patchbay { availableAddons { installationId outputs inPorts outPorts } } }"
    |> gql_member "data" |> gql_member "patchbay"
    |> gql_member "availableAddons" |> gql_list
    |> List.find (fun row ->
           String.equal (gql_string (gql_member "installationId" row)) "shared-addon")
  in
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
   installed": the snapshot names it in [refusedAddons] for every reader. An
   invalid declaration file is named to the operator only, since another
   reader cannot be told which add-on it would have been. *)
let test_patchbay_refused_addons_name_an_unreadable_declaration_load () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let addons_dir = Masc.Lane_addon_config.directory ~config_root in
  let refused_for caller =
    exec_ok ~config ~caller "{ patchbay { refusedAddons { idOrFile reason } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "refusedAddons"
    |> gql_list
    |> List.map (fun row -> gql_string (gql_member "reason" row))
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
   triggers rings its out.fire, so the count-to-5 patch's
   [utility:still-counting.out.fire] is produced on the utility and on the
   cable that starts from it. An add-on's jack rings only for an add-on the
   server runs: present under its own run id, enabled, one the reader may
   see, and announcing the output or taking actions. Inside a patch an
   action completes only when a cable asks for it from a patch with operator
   authority: the same patch, or another one that is on. *)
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
      "{ patchbay { patches { id utilities { id outJacks { jack produced } } \
       cables { id fromJack fromJackProduced } } \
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
  let still_counting =
    match gql_list (gql_member "utilities" (patch "count-to-5")) with
    | [ utility ] -> utility
    | utilities ->
        Alcotest.failf "count-to-5 has %d utilities" (List.length utilities)
  in
  Alcotest.(check (list (pair string bool)))
    "the Gate offers its out.fire as produced"
    [ ((out_of (FC.Mod_utility gate_slug) FC.Out_utility_fire), true) ]
    (jacks (gql_list (gql_member "outJacks" still_counting)));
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
      (FC.Out_addon_output "grade", false);
      (FC.Out_addon_output "report", true);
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

(* The rack shows what an Add-on does from the package's own
   [interface.presentation] description; a package that writes none answers
   null, not an empty string. *)
let test_patchbay_available_addons_carry_package_description () =
  with_workspace @@ fun ~base_path ~config ->
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let addons_dir = Filename.concat config_root "lane-addons" in
  Fs_compat.mkdir_p addons_dir;
  let package ~id ~interface =
    Printf.sprintf
      {|id = %S
revision = "1"
title = "Description Fixture"
contributions = ["observe"]
image = "fixture/image"
command = ["fixture"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
[world.outputs.report]
all_lanes = true
%s|}
      id interface
  in
  let described_manifest = Filename.concat base_path "described.toml" in
  write_raw described_manifest
    (package ~id:"gql-described-pkg"
       ~interface:
         {|[interface]
presentation = '''{"description":"Summarizes the run reports"}'''
|});
  let plain_manifest = Filename.concat base_path "plain.toml" in
  write_raw plain_manifest (package ~id:"gql-plain-pkg" ~interface:"");
  let declare ~id ~manifest_path =
    write_raw
      (Filename.concat addons_dir (id ^ ".toml"))
      (Printf.sprintf
         {|id = %S
enabled = false
run_id = "r1"
manifest_path = %S
[binding]
sources = []
|}
         id manifest_path)
  in
  declare ~id:"described-addon" ~manifest_path:described_manifest;
  declare ~id:"plain-addon" ~manifest_path:plain_manifest;
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let rows =
    exec_ok ~config ~caller:admin
      "{ patchbay { availableAddons { installationId description } } }"
    |> gql_member "data" |> gql_member "patchbay"
    |> gql_member "availableAddons" |> gql_list
    |> List.map (fun row ->
           ( gql_string (gql_member "installationId" row),
             gql_string_opt (gql_member "description" row) ))
  in
  Alcotest.(check (list (pair string (option string))))
    "the described package's text, null for the one that writes none"
    [
      ("described-addon", Some "Summarizes the run reports");
      ("plain-addon", None);
    ]
    rows

let gql_float_opt = function
  | `Null -> None
  | `Float f -> Some f
  | `Int n -> Some (float_of_int n)
  | other ->
      Alcotest.failf "expected JSON float/int/null, got %s"
        (Yojson.Safe.to_string other)

(* Query.patchbay shows why the Goal ledger producer does not read on: null
   while it reads, a ledger it could not read, a pass that raised, or that
   its file cannot be read. *)
let test_patchbay_goal_producer_hold () =
  with_workspace @@ fun ~base_path ~config ->
  let path =
    Masc.Patchbay_runtime.goal_producer_file_path
      ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path)
  in
  Fs_compat.mkdir_p (Filename.dirname path);
  let hold () =
    exec_ok ~config ~allow_mutations:false
      {|{ patchbay { goalProducerHold { __typename
          ... on PatchbayGoalProducerLedgerUnreadable { detail since }
          ... on PatchbayGoalProducerPassRaised { detail since }
          ... on PatchbayGoalProducerFileUnreadable { detail } } } }|}
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "goalProducerHold"
  in
  (match hold () with
   | `Null -> ()
   | other -> Alcotest.failf "expected null without a file, got %s" (Yojson.Safe.to_string other));
  write_raw path
    {|{"cursor":{"kind":"start_of_file"},"goals":{},"held":null}|};
  (match hold () with
   | `Null -> ()
   | other -> Alcotest.failf "expected null while reading, got %s" (Yojson.Safe.to_string other));
  List.iter
    (fun (kind, typename) ->
      write_raw path
        (Printf.sprintf
           {|{"cursor":{"kind":"start_of_file"},"goals":{},"held":{"kind":"%s","detail":"why","since":1700000001.0}}|}
           kind);
      let stop = hold () in
      Alcotest.(check string) kind typename (gql_string (gql_member "__typename" stop));
      Alcotest.(check string) (kind ^ " detail") "why" (gql_string (gql_member "detail" stop));
      Alcotest.(check (option (float 0.))) (kind ^ " since") (Some 1700000001.0)
        (gql_float_opt (gql_member "since" stop)))
    [ ("ledger_unreadable", "PatchbayGoalProducerLedgerUnreadable")
    ; ("pass_raised", "PatchbayGoalProducerPassRaised") ];
  write_raw path "not json";
  let unreadable = hold () in
  Alcotest.(check string) "an unreadable file" "PatchbayGoalProducerFileUnreadable"
    (gql_string (gql_member "__typename" unreadable));
  Alcotest.(check bool) "with why" true
    (Option.is_some (gql_string_opt (gql_member "detail" unreadable)))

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
  Alcotest.(check (list string))
    "PatchbayOutJack fields omit id" [ "jack"; "produced"; "parts" ] field_names;
  let snap =
    exec_ok ~config ~allow_mutations:false
      {|{
          patchbay {
            outJacks { jack produced }
            groups { id outJacks { jack produced } }
            availableTools { toolName outJacks { jack produced } }
            patches { id cables { id fromJack fromJackProduced } }
          }
        }|}
    |> gql_member "data" |> gql_member "patchbay"
  in
  let find_jack rows target =
    match
      List.find_opt
        (fun r -> String.equal (gql_string (gql_member "jack" r)) target)
        rows
    with
    | Some r -> gql_bool (gql_member "produced" r)
    | None -> Alcotest.failf "missing outJack %s" target
  in
  let out_jacks = gql_list (gql_member "outJacks" snap) in
  Alcotest.(check bool)
    "domain:tasks.out.task_submitted produced" true
    (find_jack out_jacks "domain:tasks.out.task_submitted");
  Alcotest.(check bool)
    "keeper:alice.out.turn_closed produced" true
    (find_jack out_jacks "keeper:alice.out.turn_closed");
  Alcotest.(check bool)
    "the removed Artifacts source is absent from the catalog" false
    (List.exists (fun row -> String.equal (gql_string (gql_member "jack" row))
       "domain:artifacts.out.artifact_published") out_jacks);
  let tool_row =
    gql_list (gql_member "availableTools" snap)
    |> List.find (fun r ->
           String.equal (gql_string (gql_member "toolName" r)) "masc_transition")
  in
  let tool_jacks = gql_list (gql_member "outJacks" tool_row) in
  Alcotest.(check bool)
    "tool:masc_transition.out.succeeded produced" true
    (find_jack tool_jacks "tool:masc_transition.out.succeeded");
  Alcotest.(check bool)
    "tool:masc_transition.out.called unproduced" false
    (find_jack tool_jacks "tool:masc_transition.out.called");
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

(* A cable's two ends and every offered out jack carry the grammar's own
   parse, so the dashboard reads the module, port and argument instead of
   splitting [fromJack] and [toJack]. *)
let test_patchbay_jack_parts () =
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
  write_raw (Filename.concat patches_dir "goal-quorum.toml")
    "[patch]\nname = \"Goal Quorum\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-goal\"\nfrom = \"goal:g-1.out.executing\"\n\
     to = \"group:reviewers.in.quorum:2\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-inbox\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alice.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let snap =
    exec_ok ~config ~allow_mutations:false
      {|{
          patchbay {
            outJacks {
              jack
              parts { module { kind address name runId installationId } port argument }
            }
            refusedPatches { idOrFile reason detail }
            patches {
              id
              cables {
                id
                from { module { kind address name runId installationId } port argument }
                to { module { kind address name runId installationId } port argument quorum }
              }
            }
          }
        }|}
    |> gql_member "data" |> gql_member "patchbay"
  in
  let cables =
    match
      List.find_opt
        (fun p -> String.equal (gql_string (gql_member "id" p)) "goal-quorum")
        (gql_list (gql_member "patches" snap))
    with
    | Some p -> gql_list (gql_member "cables" p)
    | None ->
        Alcotest.failf "patch goal-quorum not loaded; refused: %s"
          (Yojson.Safe.to_string (gql_member "refusedPatches" snap))
  in
  let cable cid =
    List.find (fun c -> String.equal (gql_string (gql_member "id" c)) cid) cables
  in
  let check_module ~what ~kind ~address ?name m =
    Alcotest.(check string) (what ^ " kind") kind (gql_string (gql_member "kind" m));
    Alcotest.(check string)
      (what ^ " address") address
      (gql_string (gql_member "address" m));
    Alcotest.(check (option string))
      (what ^ " name") name
      (gql_string_opt (gql_member "name" m));
    Alcotest.(check (option string))
      (what ^ " runId") None
      (gql_string_opt (gql_member "runId" m));
    Alcotest.(check (option string))
      (what ^ " installationId") None
      (gql_string_opt (gql_member "installationId" m))
  in
  let goal_from = gql_member "from" (cable "c-goal") in
  check_module ~what:"c-goal from" ~kind:"GOAL" ~address:"goal:g-1" ~name:"g-1"
    (gql_member "module" goal_from);
  Alcotest.(check string)
    "c-goal from port" "GOAL_EXECUTING"
    (gql_string (gql_member "port" goal_from));
  Alcotest.(check (option string))
    "c-goal from argument" None
    (gql_string_opt (gql_member "argument" goal_from));
  let goal_to = gql_member "to" (cable "c-goal") in
  check_module ~what:"c-goal to" ~kind:"GROUP" ~address:"group:reviewers"
    ~name:"reviewers" (gql_member "module" goal_to);
  Alcotest.(check string)
    "c-goal to port" "GROUP_QUORUM"
    (gql_string (gql_member "port" goal_to));
  Alcotest.(check int) "c-goal to quorum" 2 (gql_int (gql_member "quorum" goal_to));
  let inbox_from = gql_member "from" (cable "c-inbox") in
  check_module ~what:"c-inbox from" ~kind:"TASKS" ~address:"domain:tasks"
    (gql_member "module" inbox_from);
  Alcotest.(check string)
    "c-inbox from port" "TASK_SUBMITTED"
    (gql_string (gql_member "port" inbox_from));
  let inbox_to = gql_member "to" (cable "c-inbox") in
  check_module ~what:"c-inbox to" ~kind:"KEEPER" ~address:"keeper:alice"
    ~name:"alice" (gql_member "module" inbox_to);
  Alcotest.(check string)
    "c-inbox to port" "KEEPER_INBOX"
    (gql_string (gql_member "port" inbox_to));
  Alcotest.(check bool)
    "c-inbox to quorum" true
    (gql_member "quorum" inbox_to = `Null);
  (* Every offered out jack: the parts are the grammar's parse of [jack]. *)
  let out_jacks = gql_list (gql_member "outJacks" snap) in
  Alcotest.(check bool) "outJacks offered" true (out_jacks <> []);
  List.iter
    (fun row ->
      let raw = gql_string (gql_member "jack" row) in
      let parts = gql_member "parts" row in
      let m = gql_member "module" parts in
      match Patchbay_first_class.parse_out_jack raw with
      | Error e -> Alcotest.failf "offered %s does not parse: %s" raw e
      | Ok jack ->
          let module P = Masc.Graphql_patchbay_jack_parts in
          Alcotest.(check string)
            (raw ^ " kind")
            (P.module_kind_name (P.module_kind_of_addr jack.Patchbay_first_class.owner))
            (gql_string (gql_member "kind" m));
          Alcotest.(check string)
            (raw ^ " address")
            (Patchbay_first_class.module_addr_to_string jack.Patchbay_first_class.owner)
            (gql_string (gql_member "address" m));
          Alcotest.(check (option string))
            (raw ^ " name") (P.module_name jack.Patchbay_first_class.owner)
            (gql_string_opt (gql_member "name" m));
          Alcotest.(check string)
            (raw ^ " port")
            (P.out_port_kind_name (P.out_port_kind jack.Patchbay_first_class.port))
            (gql_string (gql_member "port" parts));
          Alcotest.(check (option string))
            (raw ^ " argument")
            (P.out_port_argument jack.Patchbay_first_class.port)
            (gql_string_opt (gql_member "argument" parts)))
    out_jacks

let suites =
  let open Alcotest in
  [ ( "patchbay view"
    , [ test_case "Query.patchbay snapshot, unresolved statuses, tools"
            `Quick test_patchbay_query
      ; test_case "a passage line names the channel of the post that called the owner"
            `Quick test_patchbay_passage_names_the_channel
      ; test_case "patchbay reads a replaced tool at the same registry size"
            `Quick test_patchbay_same_count_replacement
      ; test_case "patchbay goalProducerHold shows why the Goal producer stopped"
            `Quick test_patchbay_goal_producer_hold
      ; test_case "Query.patchbay availableAddons visibility"
            `Quick test_patchbay_available_addons_visibility
      ; test_case "Add-on previews and saved references follow the offered installation"
            `Quick test_patchbay_addon_impact
      ; test_case
            "Query.patchbay produced counts utility outputs and installed add-ons"
            `Quick test_patchbay_produced_counts_utility_outputs_and_installed_addons
      ; test_case
            "Query.patchbay refusedAddons names an unreadable declaration load"
            `Quick test_patchbay_refused_addons_name_an_unreadable_declaration_load
      ; test_case "Query.patchbay availableAddons carry the package description"
            `Quick test_patchbay_available_addons_carry_package_description
      ; test_case "patch mounted, pinned bays and stage layout"
            `Quick test_patchbay_mounted_bays_and_layout
      ; test_case "PatchbayOutJack produced flags and cable fromJackProduced"
            `Quick test_patchbay_out_jacks_produced
      ; test_case "cable ends and offered out jacks carry the grammar's parse"
            `Quick test_patchbay_jack_parts
      ] )
  ]
