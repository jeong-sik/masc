open Test_graphql_api_fixture

module Graphql_field_permissions = Masc.Graphql_field_permissions


module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate

(* Whoever may change a Keeper's Slack guests is told that no patch opens the
   Keeper to them, and nobody else is. *)
let test_patchbay_shut_guest_paths () =
  let module F = Masc_test_rbac_fixture in
  with_workspace @@ fun ~base_path ~config ->
  F.with_fixture ~base_path ~operator_keepers:[ "luna"; "without-guests"; "removed" ]
  @@ fun fx ->
  F.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"nova-keeper"
    ~engine_name:"nova";
  mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path);
  List.iter
    (fun keeper ->
      write_raw
        (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper)
        "[keeper]\ninstructions = \"Answers.\"\n")
    [ "luna"; "without-guests"; "nova" ];
  let told = ref 0 in
  let stop_telling =
    Masc.Patchbay_connector_gate.subscribe_connector_paths_changed (fun () -> incr told)
  in
  let previous = Env_config_slack.connector_state () in
  Fun.protect
    ~finally:(fun () ->
      stop_telling ();
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  (* An open rack reads again only when it is told. *)
  let tells label change =
    let before = !told in
    let answer = change () in
    Alcotest.(check bool) (label ^ " is told") true (!told > before);
    answer
  in
  let team = "T0TEAM1" in
  let install keeper_name app_id =
    let bot : Slack_app.bot_identity =
      { bot_user_id = "U" ^ app_id; bot_app_id = app_id; team_id = team
      ; bot_name = None; team_name = None }
    in
    Slack_apps.upsert_keeper_app ~keeper_name
      (Slack_apps.Starting { bot_token = "xoxb-" ^ keeper_name });
    match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some app_id) with
    | Ok () -> ()
    | Error _ -> Alcotest.failf "%s failed to open" keeper_name
  in
  let register ~keeper ~owner ~user ~app_id =
    install keeper app_id;
    tells ("owner of " ^ keeper) (fun () ->
        F.register_slack_owner fx ~keeper ~owner ~team ~user ~app_id)
  in
  let luna_link = register ~keeper:"luna" ~owner:fx.admin_user_id ~user:"UADMIN" ~app_id:"ALUNA" in
  ignore (register ~keeper:"removed" ~owner:fx.admin_user_id ~user:"UADMIN" ~app_id:"AOLD");
  ignore (register ~keeper:"nova" ~owner:fx.worker_user_id ~user:"UWORKER" ~app_id:"ANOVA");
  let let_in author keeper =
    tells ("a guest of " ^ keeper) (fun () ->
        Authz_slack_guest.grant fx.zone ~author
          ~engine_name:(id_or_fail keeper (Authz_types.Engine_name.of_string keeper))
          ~subject:
            (Authz_slack_guest_event.By_code
               { owner_link = F.slack_owner_link fx ~keeper
               ; team_id = id_or_fail "team" (Authz_types.Slack_team_id.of_string team)
               ; slack_user_id = id_or_fail "user" (Authz_types.Slack_user_id.of_string "U0GUEST1")
               })
          ~draw:(fun () -> "guest-of-" ^ keeper)
        |> Result.map_error Authz_write.error_to_string
        |> ok_or_fail "a guest")
  in
  let (_ : Authz_types.Slack_guest_grant_id.t) = let_in fx.admin_user_id "luna" in
  let (_ : Authz_types.Slack_guest_grant_id.t) = let_in fx.admin_user_id "removed" in
  let guest_of_nova = let_in fx.worker_user_id "nova" in
  let signed_in user_id (caller : Auth_gate.authenticated) =
    { caller with Auth_gate.principal = Authz_types.Principal.Human user_id }
  in
  let admin = signed_in fx.admin_user_id (make_admin_caller ~narrowing:Auth.Unnarrowed ()) in
  let owner = signed_in fx.worker_user_id (make_worker_caller ~narrowing:Auth.Unnarrowed ()) in
  let another = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let shut caller =
    exec_ok ~config ~caller
      "{ patchbay { shutGuestPaths { keeperName reason patchId } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "shutGuestPaths"
    |> gql_list
    |> List.map (fun path ->
           String.concat " "
             [ gql_string (gql_member "keeperName" path)
             ; gql_string (gql_member "reason" path)
             ; Option.value ~default:"-" (gql_string_opt (gql_member "patchId" path))
             ])
  in
  let path ?(selection = "any") ~enabled ~vouched keeper =
    Printf.sprintf
      "[patch]\nname = \"Guests\"\nenabled = %b\n%s\n\n\
       [[cables]]\nid = \"in\"\nfrom = \"keeper:%s.out.connector_message\"\n\
       to = \"keeper:%s.in.connector_turn\"\nwhen = %S\n\n\
       [[cables]]\nid = \"out\"\nfrom = \"keeper:%s.out.connector_answer\"\n\
       to = \"keeper:%s.in.connector_reply\"\nreview = \"\"\n"
      enabled vouched keeper keeper selection keeper keeper
  in
  let save ~caller ~keeper ~enabled ~operator =
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc
          [ ("id", `String (keeper ^ "-guests"))
          ; ( "toml",
              `String
                (path ~enabled
                   ~selection:(if operator then "writer:guest;slack_mention:C123:U0PARTNER" else "any")
                   ~vouched:(Printf.sprintf "operator_authority = %b" operator) keeper) )
          ])
      {|mutation($id: String!, $toml: String!) { savePatch(id: $id, toml: $toml) { __typename } }|}
    |> gql_member "data" |> gql_member "savePatch" |> gql_member "__typename"
    |> gql_string
    |> Alcotest.(check string) (keeper ^ "'s path is saved") "SavePatchSuccess"
  in
  Alcotest.(check (list string)) "an admin reads the operator's Keeper that has a file"
    [ "luna NOT_WIRED -" ] (shut admin);
  Alcotest.(check (list string)) "a person reads their own"
    [ "nova NOT_WIRED -" ] (shut owner);
  Alcotest.(check (list string)) "another person reads none" [] (shut another);
  let reads_guest_patch ~caller =
    exec_ok ~config ~caller "{ patchbay { patches { id toml cables { whenFilter } } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "patches"
    |> gql_list |> List.exists (fun row -> gql_member "id" row = `String "luna-guests")
  in
  List.iter (fun enabled ->
    save ~caller:admin ~keeper:"luna" ~enabled ~operator:true;
    Alcotest.(check bool) "the operator can edit the Slack member list" true
      (reads_guest_patch ~caller:admin);
    Alcotest.(check bool) "another reader gets neither the TOML nor the member IDs" false
      (reads_guest_patch ~caller:owner))
    [ false; true ];
  save ~caller:owner ~keeper:"nova" ~enabled:false ~operator:false;
  Alcotest.(check (list string)) "a path that is on is not listed" [] (shut admin);
  Alcotest.(check (list string)) "one that is off names its patch"
    [ "nova TURNED_OFF nova-guests" ] (shut owner);
  (* A save refuses a person's patch on an operator's Keeper. One that is
     stored all the same opens nothing. *)
  write_raw
    (Filename.concat
       (Patchbay_toml.patches_dir
          ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path))
       "luna-guests.toml")
    (path ~enabled:true "luna"
       ~vouched:
         (Printf.sprintf "owner = %S" (Authz_types.User_id.to_string fx.worker_user_id)));
  Alcotest.(check (list string)) "one that may not open the Keeper names its patch"
    [ "luna NOT_VOUCHED luna-guests" ] (shut admin);
  install "luna" "AREPLACEMENT";
  Alcotest.(check (list string)) "another app has no guests" [] (shut admin);
  install "luna" "ALUNA";
  Alcotest.(check (list string)) "the original app retains its guests"
    [ "luna NOT_VOUCHED luna-guests" ] (shut admin);
  tells "owner unlinked" (fun () ->
      Authz_slack_link.unlink fx.zone ~person:fx.admin_user_id luna_link
      |> Result.map_error Authz_write.error_to_string
      |> ok_or_fail "the owner unlinks Slack");
  Alcotest.(check (list string)) "an unlinked owner has no guest path" [] (shut admin);
  let read_only =
    Authz_permission_set.create
      fx.zone
      ~admin:fx.admin_user_id
      ~draw:(fun () -> "guest-paths-set")
      { Authz_permission_set_event.name =
          Authz_permission_set_event.Name.of_string "read only"
          |> Result.map_error Authz_permission_set_event.Name.error_to_string
          |> ok_or_fail "the name of the set"
      ; permissions =
          Authz_permission_set_event.Permissions.of_list [ Masc_domain.CanReadState ]
      ; scope =
          { Authz_permission_set_event.runtimes = Authz_types.Runtime_scope.all
          ; allowed_effects = Authz_types.Effect_scope.all
          }
      }
    |> Result.map_error Authz_write.error_to_string
    |> ok_or_fail "a permission set"
  in
  (* An attachment that is made again lets a person act again. *)
  tells "a permission set attached" (fun () ->
      Authz_permission_set.attach
        fx.zone
        ~admin:fx.admin_user_id
        ~user_id:fx.worker_user_id
        read_only
      |> Result.map_error Authz_write.error_to_string
      |> ok_or_fail "the set is attached");
  tells "a guest let out" (fun () ->
      Authz_slack_guest.revoke fx.zone ~author:fx.worker_user_id guest_of_nova
      |> Result.map_error Authz_write.error_to_string
      |> ok_or_fail "the guest is let out");
  Alcotest.(check (list string)) "a Keeper with no guest left is not listed" []
    (shut owner)

(* 16. Mutation.saveKeeperGroup / deleteKeeperGroup require CanAdmin and
       enforce GroupHasMembers reference protection. *)
let test_patchbay_keeper_group_mutations () =
  with_workspace @@ fun ~base_path ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  (* A group names only goals the Goal store holds (#58025). *)
  ignore (measurement_goal config ~id:"goal-1" ~condition:"First goal");
  ignore (measurement_goal config ~id:"goal-2" ~condition:"Second goal");
  let save_group_mut =
    {|mutation SaveGroup(
        $id: String!,
        $name: String!,
        $description: String!,
        $instructions: String!,
        $goals: [String!]!,
        $createOnly: Boolean
      ) {
        saveKeeperGroup(
          id: $id,
          name: $name,
          description: $description,
          instructions: $instructions,
          goals: $goals,
          createOnly: $createOnly
        ) {
          __typename
          ... on SaveKeeperGroupSuccess {
            group { id name description instructions goals }
          }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let delete_group_mut =
    {|mutation DeleteGroup($id: String!) {
        deleteKeeperGroup(id: $id) {
          __typename
          ... on DeleteKeeperGroupSuccess { id }
          ... on GroupHasMembers { id members }
          ... on KeeperGroupNotFound { id }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let group_vars =
    [ ("id", `String "builders")
    ; ("name", `String "Builders")
    ; ("description", `String "Feature builders")
    ; ("instructions", `String "Ship cleanly")
    ; ("goals", `List [ `String "goal-1"; `String "goal-2" ])
    ]
  in
  let vars = `Assoc group_vars in
  let denied = exec_ok ~config ~caller:worker ~variables_json:vars save_group_mut in
  Alcotest.(check bool)
    "worker denied saveKeeperGroup (requires CanAdmin)" true
    (List.length (gql_list (gql_member "errors" denied)) >= 1);
  let create () =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc (("createOnly", `Bool true) :: group_vars)) save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  let saved = create () in
  Alcotest.(check string)
    "admin saves group" "SaveKeeperGroupSuccess"
    (gql_string (gql_member "__typename" saved));
  Alcotest.(check string)
    "a second create cannot replace the group" "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" (create ())));
  let edited =
    exec_ok ~config ~caller:admin ~variables_json:vars save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  Alcotest.(check string) "omitted createOnly allows an edit" "SaveKeeperGroupSuccess"
    (gql_string (gql_member "__typename" edited));
  let grp = gql_member "group" saved in
  Alcotest.(check string) "group id" "builders" (gql_string (gql_member "id" grp));
  Alcotest.(check (list string))
    "group goals" [ "goal-1"; "goal-2" ]
    (List.map gql_string (gql_list (gql_member "goals" grp)));
  let bad_group =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc
          [ ("id", `String "builders")
          ; ("name", `String "   ")
          ; ("description", `String "")
          ; ("instructions", `String "")
          ; ("goals", `List [])
          ])
      save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  Alcotest.(check string)
    "blank group name fails validation" "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" bad_group));
  (* Add referencing keeper to trigger GroupHasMembers. *)
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p keepers_dir;
  let keeper_path = Filename.concat keepers_dir "builder-1.toml" in
  write_raw keeper_path
    "[keeper]\nname = \"builder-1\"\ngroup = \"builders\"\ninstructions = \"ok\"\n";
  let conflict =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("id", `String "builders") ])
      delete_group_mut
    |> gql_member "data" |> gql_member "deleteKeeperGroup"
  in
  Alcotest.(check string)
    "delete blocked by referencing keeper" "GroupHasMembers"
    (gql_string (gql_member "__typename" conflict));
  Alcotest.(check (list string))
    "conflict members list" [ "builder-1" ]
    (List.map gql_string (gql_list (gql_member "members" conflict)));
  Unix.unlink keeper_path;
  let deleted =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("id", `String "builders") ])
      delete_group_mut
    |> gql_member "data" |> gql_member "deleteKeeperGroup"
  in
  Alcotest.(check string)
    "delete succeeds once unreferenced" "DeleteKeeperGroupSuccess"
    (gql_string (gql_member "__typename" deleted));
  let missing =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("id", `String "builders") ])
      delete_group_mut
    |> gql_member "data" |> gql_member "deleteKeeperGroup"
  in
  Alcotest.(check string)
    "second delete returns KeeperGroupNotFound" "KeeperGroupNotFound"
    (gql_string (gql_member "__typename" missing))

(* 16a. uploadCheckHarness and cancelCheckRun are the operator's. An upload
        lands in the config folder under its digest, where the check service
        reads it; a cancel needs a running check service. *)
let test_check_harness_and_cancel_mutations () =
  with_workspace @@ fun ~base_path ~config ->
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let upload_mut =
    {|mutation Upload($content: String!) {
        uploadCheckHarness(contentBase64: $content) { sha256 } }|}
  in
  let cancel_mut = {|mutation Cancel($runId: String!) { cancelCheckRun(runId: $runId) }|} in
  let upload ~caller content =
    exec_ok ~config ~caller ~variables_json:(`Assoc [ ("content", `String content) ]) upload_mut
  in
  let cancel ~caller =
    exec_ok ~config ~caller ~variables_json:(`Assoc [ ("runId", `String "run-x") ]) cancel_mut
  in
  let error_messages json =
    List.map (fun e -> gql_string (gql_member "message" e)) (gql_list (gql_member "errors" json))
  in
  let refused what json =
    Alcotest.(check bool) what true (error_messages json <> [])
  in
  (* A field missing from the permission table fails for every caller, so
     the worker's refusal must carry the code a CanAdmin denial gives. *)
  let forbidden what json =
    Alcotest.(check (list (option string))) what [ Some "FORBIDDEN" ]
      (List.map
         (fun e ->
           match gql_member "extensions" e with
           | `Null -> None
           | ext -> Some (gql_string (gql_member "code" ext)))
         (gql_list (gql_member "errors" json)))
  in
  let bundle = "HARNESS\000BYTES" in
  forbidden "a worker cannot upload a harness" (upload ~caller:worker (Base64.encode_string bundle));
  forbidden "a worker cannot cancel a check run" (cancel ~caller:worker);
  let uploaded =
    upload ~caller:admin (Base64.encode_string bundle)
    |> gql_member "data" |> gql_member "uploadCheckHarness"
  in
  let sha256 = gql_string (gql_member "sha256" uploaded) in
  (* A read refuses bytes that hash to another name, so reading the bundle
     back under the answered digest shows that the digest is its name. *)
  Alcotest.(check (option string)) "the check service reads it back by its digest" (Some bundle)
    (match
       Masc.Keeper_check_harness_store.read
         ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path) ~sha256
     with
     | Ok bytes -> bytes
     | Error error -> Alcotest.fail (Masc.Keeper_check_harness_store.read_error_to_string error));
  refused "text that is not base64 is refused" (upload ~caller:admin "not base64!");
  refused "an empty bundle is refused" (upload ~caller:admin "");
  Alcotest.(check bool) "no check service, no cancel" true
    (List.exists
       (fun message -> String.starts_with ~prefix:"check_runs_unavailable" message)
       (error_messages (cancel ~caller:admin)));
  Alcotest.(check string) "a group to read runs of" "SaveKeeperGroupSuccess"
    (exec_ok ~config ~caller:admin
       {|mutation { saveKeeperGroup(id: "page-desk", name: "Page desk", description: "",
           instructions: "", goals: [],
           checks: [{ name: "page", argv: ["sh", "harness/check.sh"], steps: ["render"] }]) { __typename } }|}
     |> gql_member "data" |> gql_member "saveKeeperGroup" |> gql_member "__typename"
     |> gql_string);
  let read_groups ~caller ~reads_keeper =
    exec_ok ~config ~caller ~reads_keeper
      {|{ patchbay { groups { id checkRuns {
          __typename
          ... on PatchbayCheckRunsUnavailable { reason }
          ... on PatchbayCheckRunsListing {
            unreadableRows
            endVerified
            runs { id artifacts status {
              __typename
              ... on PatchbayCheckRunRunning { stopRequestedBy }
              ... on PatchbayCheckRunEnded { endedAt ending failedSteps progress sentence } } } } } } } }|}
  in
  let page_desk_runs answer =
    answer
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "groups" |> gql_list
    |> List.find (fun g -> gql_string (gql_member "id" g) = "page-desk")
    |> gql_member "checkRuns"
  in
  let check_runs () =
    page_desk_runs (read_groups ~caller:admin ~reads_keeper:(Fun.const true))
  in
  let unavailable = check_runs () in
  Alcotest.(check string) "no check service, no runs to read" "PatchbayCheckRunsUnavailable"
    (gql_string (gql_member "__typename" unavailable));
  Alcotest.(check string) "it says why" Masc.Keeper_check_run_service.not_installed
    (gql_string (gql_member "reason" unavailable));
  (* The server installs the service once per process; this test is the
     only one here that does. *)
  let service =
    match
      Masc.Keeper_check_run_service.boot ~base_path ~on_change:ignore
        ~publish_end:(fun ~happened_at:(_ : float) (_ : Patchbay_producer.check_finish) -> Ok ())
    with
    | Ok service -> service
    | Error `Already_installed -> Alcotest.fail "a check service was already installed"
  in
  Alcotest.(check string) "a run no one started" "UNKNOWN_RUN"
    (gql_string (cancel ~caller:admin |> gql_member "data" |> gql_member "cancelCheckRun"));
  let record = Masc.Keeper_check_run_service.record service in
  let channel =
    match Keeper_continuation_channel.dashboard ~thread_id:"thread-1" with
    | Ok channel -> channel
    | Error error -> Alcotest.fail error
  in
  let written = function Ok () -> () | Error error -> Alcotest.fail error in
  let slug raw =
    match Patchbay_first_class.validate_slug raw with
    | Ok slug -> slug
    | Error reason -> Alcotest.fail reason
  in
  let page = "<h1>hi</h1>" in
  let deliverable_sha256 =
    match Masc.Keeper_check_deliverable.pack [ "index.html", page ] with
    | Ok archive -> Agent_core_sha256.hex archive
    | Error error -> Alcotest.fail (Masc.Keeper_check_deliverable.error_to_string error)
  in
  let register ?(artifacts = [ "index.html" ]) ~group started_at =
    let run_id = Masc.Keeper_check_box_run.fresh_run_id () in
    written
      (Masc.Keeper_check_run_record.register record ~run_id ~started_at
         { keeper = "keeper-a"
         ; group = slug group
         ; check = slug "page"
         ; definition_sha256 = String.make 64 'b'
         ; runner = "web-checker"
         ; place = { host = "checker.example"; user = "masc"; port = 22; run_root = "/srv/run" }
         ; timeout_sec = 10
         ; task = "task-1"
         ; artifacts
         ; deliverable_sha256
         ; channel
         });
    Masc.Keeper_check_box_run.run_id_to_string run_id
  in
  let ended = register ~group:"page-desk" 2. in
  written
    (Masc.Keeper_check_run_record.complete record ~run_id:ended
       (fun (_ : Masc.Keeper_check_run_record.completion option) ->
         { ended_at = 3.
         ; outcome =
             Judged
               { verdict =
                   Failed { steps = Failure_progress_laws.Items ("render", []); progress = First }
               ; status = Unix.WEXITED 1
               }
         ; cleanup = Removed
         ; notice = Queued
         ; signal = Routed
         }));
  let running = register ~group:"page-desk" 4. in
  let (_ : string) = register ~group:"other-desk" 5. in
  let listing = check_runs () in
  Alcotest.(check string) "the runs are read" "PatchbayCheckRunsListing"
    (gql_string (gql_member "__typename" listing));
  Alcotest.(check int) "every row read" 0 (gql_int (gql_member "unreadableRows" listing));
  Alcotest.(check bool) "to the end of the record" true (gql_bool (gql_member "endVerified" listing));
  let runs = gql_list (gql_member "runs" listing) in
  Alcotest.(check (list string)) "the group's runs, newest first" [ running; ended ]
    (List.map (fun run -> gql_string (gql_member "id" run)) runs);
  let status id =
    gql_member "status" (List.find (fun run -> gql_string (gql_member "id" run) = id) runs)
  in
  Alcotest.(check string) "a running run" "PatchbayCheckRunRunning"
    (gql_string (gql_member "__typename" (status running)));
  Alcotest.(check bool) "that no one asked to stop" true
    (gql_member "stopRequestedBy" (status running) = `Null);
  Alcotest.(check string) "an ended run" "PatchbayCheckRunEnded"
    (gql_string (gql_member "__typename" (status ended)));
  Alcotest.(check string) "its ending" "FAILED" (gql_string (gql_member "ending" (status ended)));
  Alcotest.(check (float 0.)) "when it ended" 3.
    (match gql_member "endedAt" (status ended) with
     | `Float f -> f
     | `Int n -> float_of_int n
     | other -> Alcotest.failf "expected a number, got %s" (Yojson.Safe.to_string other));
  Alcotest.(check (list string)) "its failed steps" [ "render" ]
    (List.map gql_string (gql_list (gql_member "failedSteps" (status ended))));
  Alcotest.(check string) "its progress" "FIRST"
    (gql_string (gql_member "progress" (status ended)));
  Alcotest.(check bool) "the sentence its Keeper reads" true
    (String.ends_with ~suffix:"failed at render."
       (gql_string (gql_member "sentence" (status ended))));
  written
    (Masc.Keeper_check_run_record.complete record ~run_id:running
       (fun (_ : Masc.Keeper_check_run_record.completion option) ->
         { ended_at = 6.
         ; outcome =
             Judged
               { verdict =
                   Stopped
                     (Not_shrinking
                        { previous = Failure_progress_laws.Items ("render", [])
                        ; current = Failure_progress_laws.Items ("schema", [ "render" ])
                        })
               ; status = Unix.WEXITED 1
               }
         ; cleanup = Removed
         ; notice = Queued
         ; signal = Routed
         }));
  (match gql_list (gql_member "runs" (check_runs ())) with
  | [ run ] ->
      Alcotest.(check string) "the check's last ended run" running
        (gql_string (gql_member "id" run));
      let status = gql_member "status" run in
      Alcotest.(check string) "a failure that did not shrink" "STOPPED"
        (gql_string (gql_member "ending" status));
      Alcotest.(check (list string)) "the steps it failed at, not the earlier ones"
        [ "schema"; "render" ]
        (List.map gql_string (gql_list (gql_member "failedSteps" status)));
      Alcotest.(check string) "its progress" "NOT_SHRINKING"
        (gql_string (gql_member "progress" status))
  | runs -> Alcotest.failf "expected one run, got %d" (List.length runs));
  (* The paths a Keeper gave a check and the output its sentence quotes go to
     whoever may read that Keeper. That it ran a check, and how the check
     ended, goes to every reader of the rack. *)
  let submitted_path = "notes/heron-at-four.html" in
  let last_line = "the osprey left at nine" in
  let quoting = register ~artifacts:[ submitted_path ] ~group:"page-desk" 7. in
  written
    (Masc.Keeper_check_run_record.complete record ~run_id:quoting
       (fun (_ : Masc.Keeper_check_run_record.completion option) ->
         { ended_at = 8.
         ; outcome = Not_judged { reason = last_line; status = Unix.WEXITED 0 }
         ; cleanup = Removed
         ; notice = Queued
         ; signal = Routed
         }));
  List.iter
    (fun (reader, reads_keeper, shown) ->
      let answer = read_groups ~caller:worker ~reads_keeper in
      let text = Yojson.Safe.to_string answer in
      Alcotest.(check (list bool)) (reader ^ " finds the path and the quoted output")
        [ shown; shown ]
        (List.map (String_util.contains_substring text) [ submitted_path; last_line ]);
      let run =
        List.find
          (fun run -> gql_string (gql_member "id" run) = quoting)
          (gql_list (gql_member "runs" (page_desk_runs answer)))
      in
      let status = gql_member "status" run in
      Alcotest.(check (list bool)) (reader ^ " gets null for what is withheld")
        [ not shown; not shown ]
        [ gql_member "artifacts" run = `Null; gql_member "sentence" status = `Null ];
      Alcotest.(check string) (reader ^ " sees how the run ended") "NO_VERDICT"
        (gql_string (gql_member "ending" status)))
    [ ("a Member who may read its Keeper", String.equal "keeper-a", true)
    ; ("a Member who may read another Keeper", String.equal "keeper-b", false)
    ];
  (* Submissions that name the run. It saw [index.html]. *)
  Masc_test_deps.declare_fixture_keeper ~base_path
    ~sandbox_profile:(Some Masc.Keeper_types_profile.Docker) ~sandbox_image:"base" "keeper-a";
  let task =
    let id =
      match
        Workspace.add_task_with_result config ~title:"the page" ~priority:2 ~description:""
      with
      | Ok created -> created.Workspace.task_id
      | Error error -> Alcotest.fail (Workspace.add_task_error_to_string error)
    in
    List.find
      (fun (task : Masc_domain.task) -> String.equal task.id id)
      (Workspace.get_tasks_safe config)
  in
  let submitted ?(after_capture = ignore) verification_id artifacts =
    written
      (Result.bind
         (Masc.Verification_protocol.prepare_submit_request ~config ~task_id:task.id
            ~assignee:"keeper-a" ~verification_id
            ~claim:
              (Masc_domain.Completion_evidence { evidence_refs = ("check:" ^ ended) :: artifacts }))
         (fun write_request -> write_request ~task));
    after_capture ();
    let query = Printf.sprintf
      {|{ verificationEvidence(taskId: "%s", verificationId: "%s") { access {
           __typename
           ... on VerificationEvidenceAvailable { items {
             __typename
             ... on VerificationEvidenceArtifact { reference bytes sha256 }
             ... on VerificationEvidenceCheck {
               reference run submittedFiles uncheckedFiles
               uncomparedFile { reference reason } } } } } } }|}
      task.id verification_id in
    let denied = exec_ok ~config ~caller:worker query in
    Alcotest.(check (list string)) "a worker cannot read the actual submitted evidence"
      [ "FORBIDDEN" ]
      (denied |> gql_member "errors" |> gql_list
       |> List.map (fun error -> error |> gql_member "extensions" |> gql_member "code" |> gql_string));
    Alcotest.(check bool) "no evidence is returned with the denial" true
      (gql_member "data" denied = `Null);
    let items =
      exec_ok ~config ~caller:admin query
      |> gql_member "data" |> gql_member "verificationEvidence" |> gql_member "access"
      |> gql_member "items" |> gql_list
    in
    match
      List.filter
        (fun item ->
          String.equal (gql_string (gql_member "__typename" item)) "VerificationEvidenceCheck")
        items
    with
    | [ item ] -> item, List.filter_map (fun file ->
        if gql_string (gql_member "__typename" file) = "VerificationEvidenceArtifact"
        then Some (gql_string (gql_member "reference" file), gql_string (gql_member "sha256" file))
        else None) items
    | found -> Alcotest.failf "expected one check run, got %d" (List.length found)
  in
  let unchecked item = List.map gql_string (gql_list (gql_member "uncheckedFiles" item)) in
  let without_the_file, missing = submitted "vrf-1" [ "artifact:index.html" ] in
  Alcotest.(check (list (pair string string))) "missing files have no digest" [] missing;
  Alcotest.(check string) "the run the submission names" ("check:" ^ ended)
    (gql_string (gql_member "reference" without_the_file));
  Alcotest.(check string) "its record, as a JSON object" ended
    (Yojson.Safe.from_string (gql_string (gql_member "run" without_the_file))
     |> gql_member "run_id" |> gql_string);
  Alcotest.(check string) "the producer has no such file: not known to be the same" "NOT_COMPARED"
    (gql_string (gql_member "submittedFiles" without_the_file));
  let uncompared = gql_member "uncomparedFile" without_the_file in
  Alcotest.(check (pair string string)) "the file that left it open"
    ("artifact:index.html", "missing")
    ( gql_string (gql_member "reference" uncompared)
    , gql_string (gql_member "reason" uncompared) );
  Alcotest.(check (list string)) "no other file is named" [] (unchecked without_the_file);
  let producer_root =
    match Masc.Verification_producer.resolve ~config ~producer:"keeper-a" with
    | Ok (Masc.Verification_producer.Host (host, _)) ->
        Workspace_verification_store.bound_host_root host
    | Ok (Masc.Verification_producer.Endpoint _) ->
        Alcotest.fail "a Docker Keeper's files are on the host"
    | Error error -> Alcotest.fail error
  in
  Fs_compat.mkdir_p producer_root;
  List.iter
    (fun (name, content) -> Fs_compat.save_file (Filename.concat producer_root name) content)
    [ "index.html", page; "notes.txt", "what changed" ];
  let after_capture () =
    Fs_compat.save_file (Filename.concat producer_root "index.html") "<h1>v2</h1>";
    Unix.unlink (Filename.concat producer_root "notes.txt")
  in
  let with_another, captured =
    submitted ~after_capture "vrf-2" [ "artifact:index.html"; "artifact:notes.txt" ]
  in
  Alcotest.(check (list (pair string string))) "digests identify the submitted bytes after edits"
    [ "artifact:index.html", Agent_core_sha256.hex page
    ; "artifact:notes.txt", Agent_core_sha256.hex "what changed" ]
    (List.sort Stdlib.compare captured);
  Alcotest.(check string) "the file the run saw, and one it did not" "PARTLY_CHECKED"
    (gql_string (gql_member "submittedFiles" with_another));
  Alcotest.(check (list string)) "the file it did not see" [ "artifact:notes.txt" ]
    (unchecked with_another);
  Alcotest.(check bool) "no file is left uncompared" true
    (gql_member "uncomparedFile" with_another = `Null)

(* 16b. RFC keeper-group-is-a-config-file-that-names-its-goals D4: saving a
        group refuses a goal id the Goal store does not hold. A refused save
        leaves the stored group as it was, so the rack never shows the
        unknown id as one of the group's goals (#58025). *)
let test_patchbay_save_keeper_group_refuses_unknown_goal () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let known = measurement_goal config ~id:"goal-known" ~condition:"Ship it" in
  let save_group_mut =
    {|mutation SaveGroup($id: String!, $name: String!, $description: String!,
                         $instructions: String!, $goals: [String!]!) {
        saveKeeperGroup(id: $id, name: $name, description: $description,
                        instructions: $instructions, goals: $goals) {
          __typename
          ... on SaveKeeperGroupSuccess { group { id goals } }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let save ?(id = "builders") goals =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc
          [ ("id", `String id)
          ; ("name", `String "Builders")
          ; ("description", `String "")
          ; ("instructions", `String "")
          ; ("goals", `List (List.map (fun g -> `String g) goals))
          ])
      save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  let accepted = save [ known.id ] in
  Alcotest.(check string)
    "a goal the store holds is accepted" "SaveKeeperGroupSuccess"
    (gql_string (gql_member "__typename" accepted));
  let refused = save [ known.id; "goal-does-not-exist" ] in
  Alcotest.(check string)
    "a goal id the store does not hold is refused"
    "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" refused));
  let stored_goals =
    exec_ok ~config ~caller:admin "{ patchbay { groups { id goals } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "groups"
    |> gql_list
    |> List.find (fun g -> gql_string (gql_member "id" g) = "builders")
    |> gql_member "goals" |> gql_list |> List.map gql_string
  in
  Alcotest.(check (list string))
    "the refused save leaves the stored goals unchanged" [ known.id ]
    stored_goals;
  (* A Goal store that cannot be read refuses the save, because nothing then
     shows the ids exist. A save that names no goal does not read it. *)
  write_raw (Goal_store.goals_path config) "{not valid json";
  let unverifiable = save [ known.id ] in
  Alcotest.(check string)
    "an unreadable Goal store refuses a save that names a goal"
    "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" unverifiable));
  let empty = save ~id:"empty-group" [] in
  Alcotest.(check string)
    "a save that names no goal does not read the Goal store"
    "SaveKeeperGroupSuccess"
    (gql_string (gql_member "__typename" empty))

(* 16c. RFC a-production-template-brings-qualified-desks-and-typed-checks D2:
        a group names the identity services a member should be connected to.
        A declared id is stored, an undeclared one is refused, a save that
        passes no list keeps the stored one, and [] clears it. *)
let test_patchbay_save_keeper_group_requires_identities () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let save_group_mut =
    {|mutation SaveGroup($id: String!, $name: String!, $description: String!,
                         $instructions: String!, $goals: [String!]!,
                         $requiredIdentities: [String!]) {
        saveKeeperGroup(id: $id, name: $name, description: $description,
                        instructions: $instructions, goals: $goals,
                        requiredIdentities: $requiredIdentities) {
          __typename
          ... on SaveKeeperGroupSuccess { group { id requiredIdentities } }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let save ?(name = "Publish") requires =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc
          [ ("id", `String "publish")
          ; ("name", `String name)
          ; ("description", `String "")
          ; ("instructions", `String "")
          ; ("goals", `List [])
          ; ( "requiredIdentities",
              match requires with
              | None -> `Null
              | Some ids -> `List (List.map (fun id -> `String id) ids) )
          ])
      save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  let stored () =
    exec_ok ~config ~caller:admin "{ patchbay { groups { id requiredIdentities } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "groups"
    |> gql_list
    |> List.find (fun g -> gql_string (gql_member "id" g) = "publish")
    |> gql_member "requiredIdentities" |> gql_list |> List.map gql_string
  in
  let typename result = gql_string (gql_member "__typename" result) in
  Alcotest.(check string)
    "declared services are accepted" "SaveKeeperGroupSuccess"
    (typename (save (Some [ "cloudflare"; "github" ])));
  Alcotest.(check (list string))
    "the group reads back what it asks for" [ "cloudflare"; "github" ] (stored ());
  let refused = save (Some [ "cloudflare"; "no-such-service" ]) in
  Alcotest.(check string)
    "an undeclared service id is refused" "KeeperGroupValidationFailure"
    (typename refused);
  Alcotest.(check string)
    "the refusal names the undeclared id"
    "[requires].identity names services that are not declared: no-such-service"
    (gql_string (gql_member "reason" refused));
  Alcotest.(check (list string))
    "the refused save leaves the stored list unchanged" [ "cloudflare"; "github" ]
    (stored ());
  Alcotest.(check string)
    "a save that passes no list is accepted" "SaveKeeperGroupSuccess"
    (typename (save ~name:"Publish renamed" None));
  Alcotest.(check (list string))
    "a save that passes no list keeps the stored one" [ "cloudflare"; "github" ]
    (stored ());
  Alcotest.(check string)
    "an empty list is accepted" "SaveKeeperGroupSuccess" (typename (save (Some [])));
  Alcotest.(check (list string)) "an empty list clears it" [] (stored ())

(* 16d. RFC a-production-template-brings-qualified-desks-and-typed-checks D3:
        a group's named checks are stored as [check.<name>] tables. A save
        that passes no list keeps them, so an edit of the instructions does
        not erase them; [] clears them; a definition the group file rule
        refuses is refused here too. *)
let test_patchbay_save_keeper_group_checks () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let save_group_mut =
    {|mutation SaveGroup($id: String!, $name: String!, $description: String!,
                         $instructions: String!, $goals: [String!]!,
                         $checks: [PatchbayGroupCheckInput!]) {
        saveKeeperGroup(id: $id, name: $name, description: $description,
                        instructions: $instructions, goals: $goals,
                        checks: $checks) {
          __typename
          ... on SaveKeeperGroupSuccess { group { id checks { name } } }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let harness = String.make 64 'b' in
  let check ?(name = "page") ?(steps = [ "schema"; "render" ]) ?(runner = Some "web-checker")
      ?(harness = Some harness) ?(timeout = Some 600) () =
    let optional = function Some v -> `String v | None -> `Null in
    `Assoc
      [ ("name", `String name)
      ; ("runner", optional runner)
      ; ("harnessSha256", optional harness)
      ; ("timeoutSec", match timeout with Some s -> `Int s | None -> `Null)
      ; ("argv", `List [ `String "sh"; `String "harness/check.sh" ])
      ; ("steps", `List (List.map (fun s -> `String s) steps))
      ]
  in
  let save ?(instructions = "") checks =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc
          [ ("id", `String "page-desk")
          ; ("name", `String "Page desk")
          ; ("description", `String "")
          ; ("instructions", `String instructions)
          ; ("goals", `List [])
          ; ("checks", match checks with None -> `Null | Some l -> `List l)
          ])
      save_group_mut
    |> gql_member "data" |> gql_member "saveKeeperGroup"
  in
  let optional_string = function `Null -> None | value -> Some (gql_string value) in
  let stored () =
    exec_ok ~config ~caller:admin
      "{ patchbay { groups { id checks { name runner harnessSha256 timeoutSec argv steps } } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "groups"
    |> gql_list
    |> List.find (fun g -> gql_string (gql_member "id" g) = "page-desk")
    |> gql_member "checks" |> gql_list
    |> List.map (fun c ->
           ( gql_string (gql_member "name" c),
             ( optional_string (gql_member "runner" c),
               ( optional_string (gql_member "harnessSha256" c),
                 ( (match gql_member "timeoutSec" c with
                    | `Null -> None
                    | seconds -> Some (gql_int seconds)),
                   ( List.map gql_string (gql_list (gql_member "argv" c)),
                     List.map gql_string (gql_list (gql_member "steps" c)) ) ) ) ) ))
  in
  let definitions =
    Alcotest.(
      list
        (pair string
           (pair (option string)
              (pair (option string)
                 (pair (option int) (pair (list string) (list string)))))))
  in
  let page =
    ( "page",
      ( Some "web-checker",
        (Some harness, (Some 600, ([ "sh"; "harness/check.sh" ], [ "schema"; "render" ]))) ) )
  in
  let links =
    ("links", (None, (None, (None, ([ "sh"; "harness/check.sh" ], [ "links" ])))))
  in
  let typename result = gql_string (gql_member "__typename" result) in
  Alcotest.(check string)
    "two definitions are accepted" "SaveKeeperGroupSuccess"
    (typename
       (save
          (Some
             [ check ();
               check ~name:"links" ~steps:[ "links" ] ~runner:None ~harness:None ~timeout:None ()
             ])));
  Alcotest.check definitions
    "the group reads back both in order, the one with no box, harness or limit as null"
    [ page; links ]
    (stored ());
  let refused = save (Some [ check ~steps:[] () ]) in
  Alcotest.(check string)
    "a definition with no steps is refused" "KeeperGroupValidationFailure"
    (typename refused);
  Alcotest.(check string)
    "the refusal names the table" "[check.page].steps must name at least one step"
    (gql_string (gql_member "reason" refused));
  Alcotest.(check string)
    "a zero time limit is refused" "[check.page].timeout_sec must be at least 1 second, got 0"
    (gql_string (gql_member "reason" (save (Some [ check ~timeout:(Some 0) () ]))));
  Alcotest.(check string)
    "a check named twice is refused" "[check.page] is defined twice"
    (gql_string (gql_member "reason" (save (Some [ check (); check () ]))));
  Alcotest.check definitions "the refused saves leave the stored checks" [ page; links ]
    (stored ());
  Alcotest.(check string)
    "an edit that passes no checks is accepted" "SaveKeeperGroupSuccess"
    (typename (save ~instructions:"Check before you submit." None));
  Alcotest.check definitions "an edit that passes no checks keeps them" [ page; links ]
    (stored ());
  Alcotest.(check string)
    "an empty list is accepted" "SaveKeeperGroupSuccess" (typename (save (Some [])));
  Alcotest.check definitions "an empty list clears them" [] (stored ());
  (* The two saves edit different lists. In either order both edits hold. *)
  let ask_for_identity () =
    exec_ok ~config ~caller:admin
      {|mutation {
          saveKeeperGroup(id: "page-desk", name: "Page desk", description: "",
                          instructions: "", goals: [], requiredIdentities: ["github"]) {
            __typename
          }
        }|}
    |> gql_member "data" |> gql_member "saveKeeperGroup" |> typename
  in
  let set_check () = typename (save (Some [ check () ])) in
  let asked, checked = Eio.Fiber.pair ask_for_identity set_check in
  Alcotest.(check string) "identities saved" "SaveKeeperGroupSuccess" asked;
  Alcotest.(check string) "checks saved" "SaveKeeperGroupSuccess" checked;
  Alcotest.check definitions "the edit of identities kept the checks" [ page ] (stored ());
  let identities =
    exec_ok ~config ~caller:admin "{ patchbay { groups { id requiredIdentities } } }"
    |> gql_member "data" |> gql_member "patchbay" |> gql_member "groups"
    |> gql_list
    |> List.find (fun g -> gql_string (gql_member "id" g) = "page-desk")
    |> gql_member "requiredIdentities" |> gql_list |> List.map gql_string
  in
  Alcotest.(check (list string))
    "the edit of checks kept the identities" [ "github" ] identities

(* 17. Patchbay field_permissions, RBAC narrowing, and GET mutation rejection. *)
let test_patchbay_rbac_and_get_mutation_rejection () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let has_perm parent field perm =
    List.exists
      (fun (p, f, pr) ->
         p = parent && f = field && pr = Graphql_field_permissions.Holds perm)
      Graphql_field_permissions.field_permissions
  in
  Alcotest.(check bool)
    "field_permissions declares patchbay query and mutations" true
    (has_perm "Query" "patchbay" Masc_domain.CanReadState
     && has_perm "Mutation" "savePatch" Masc_domain.CanBroadcast
     && has_perm "Mutation" "deletePatch" Masc_domain.CanBroadcast
     && has_perm "Mutation" "saveKeeperGroup" Masc_domain.CanAdmin
     && has_perm "Mutation" "deleteKeeperGroup" Masc_domain.CanAdmin
     && has_perm "Mutation" "setKeeperGroup" Masc_domain.CanAdmin
     && has_perm "Mutation" "generateLaneCover" Masc_domain.CanAdmin);
  let ps_id =
    id_or_fail "ps_id"
      (Authz_types.Permission_set_id.of_string "ps-read-only-patchbay")
  in
  let read_only_worker =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           {
             permission_set_id = ps_id;
             name = "read-only";
             permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanReadState ];
           })
      ()
  in
  let player = { read_only_worker with Auth_gate.role = Masc_domain.Player; narrowing = Auth.Unnarrowed } in
  let denied_read =
    exec_ok ~config ~caller:player "{ patchbay { groups { id } } }"
  in
  Alcotest.(check bool)
    "player denied Query.patchbay" true
    (List.length (gql_list (gql_member "errors" denied_read)) >= 1);
  let denied_write =
    exec_ok ~config ~caller:read_only_worker
      {|mutation { deletePatch(id: "x") { __typename } }|}
  in
  Alcotest.(check bool)
    "read-only narrowed worker denied Mutation.deletePatch" true
    (List.length (gql_list (gql_member "errors" denied_write)) >= 1);
  let get_mut =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false
      ~query:{|mutation { savePatch(id: "x", toml: "") { __typename } }|} ()
  in
  Alcotest.(check bool)
    "GET rejects Mutation.savePatch with Bad_request" true
    (get_mut.status = `Bad_request);
  let unknown_mut =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:true
      ~query:"mutation { bogusMutation { __typename } }" ()
  in
  Alcotest.(check bool)
    "unknown Mutation field rejected pre-execution" true
    (unknown_mut.status = `Bad_request)

(* 18. PatchbaySnapshot.configuredKeeperNames and Mutation.setKeeperGroup
       (assign, unassign, missing group/profile, validation, CanAdmin RBAC,
       GET rejection). *)
let test_patchbay_configured_keepers_and_set_keeper_group () =
  with_workspace @@ fun ~base_path ~config ->
  Alcotest.(check bool)
    "field_permissions declares Mutation.setKeeperGroup with CanAdmin" true
    (List.exists
       (fun (p, f, pr) ->
         p = "Mutation" && f = "setKeeperGroup"
         && pr = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
       Graphql_field_permissions.field_permissions);
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p groups_dir;
  mkdir_p keepers_dir;
  write_raw (Filename.concat groups_dir "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  let keeper_path = Filename.concat keepers_dir "dev-one.toml" in
  write_raw keeper_path
    "[keeper]\nname = \"dev-one\"\ninstructions = \"Build cleanly\"\n";
  let read_q =
    "{ patchbay { configuredKeeperNames groups { id members { name } } } }"
  in
  let snap1 =
    exec_ok ~config ~allow_mutations:false read_q
    |> gql_member "data" |> gql_member "patchbay"
  in
  Alcotest.(check (list string))
    "configuredKeeperNames exposed on PatchbaySnapshot" [ "dev-one" ]
    (List.map gql_string (gql_list (gql_member "configuredKeeperNames" snap1)));
  (* Mutation.setKeeperGroup *)
  let set_mut =
    {|mutation SetKeeperGroup($keeperName: String!, $groupId: String) {
        setKeeperGroup(keeperName: $keeperName, groupId: $groupId) {
          __typename
          ... on SetKeeperGroupSuccess { keeperName groupId }
          ... on KeeperGroupNotFound { id }
          ... on KeeperProfileNotFound { keeperName }
          ... on KeeperGroupValidationFailure { reason }
        }
      }|}
  in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let run_set ~caller ~keeper_name ~group_id =
    let gid_json =
      match group_id with None -> `Null | Some s -> `String s
    in
    exec_ok ~config ~caller
      ~variables_json:
        (`Assoc [ ("keeperName", `String keeper_name); ("groupId", gid_json) ])
      set_mut
  in
  let denied =
    run_set ~caller:worker ~keeper_name:"dev-one" ~group_id:(Some "builders")
  in
  Alcotest.(check bool)
    "worker denied setKeeperGroup" true
    (List.length (gql_list (gql_member "errors" denied)) >= 1);
  let get_rej =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false
      ~query:
        {|mutation { setKeeperGroup(keeperName: "dev-one", groupId: "builders") { __typename } }|}
      ()
  in
  Alcotest.(check bool)
    "GET rejects setKeeperGroup" true (get_rej.status = `Bad_request);
  let bad_traversal =
    run_set ~caller:admin ~keeper_name:"../escape" ~group_id:(Some "builders")
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "traversal keeperName rejected" "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" bad_traversal));
  let blank_gid =
    run_set ~caller:admin ~keeper_name:"dev-one" ~group_id:(Some "   ")
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "blank groupId rejected" "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" blank_gid));
  let missing_profile =
    run_set ~caller:admin ~keeper_name:"ghost-keeper" ~group_id:(Some "builders")
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "missing keeper profile" "KeeperProfileNotFound"
    (gql_string (gql_member "__typename" missing_profile));
  let missing_group =
    run_set ~caller:admin ~keeper_name:"dev-one" ~group_id:(Some "no-such-group")
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "missing target group" "KeeperGroupNotFound"
    (gql_string (gql_member "__typename" missing_group));
  let assigned =
    run_set ~caller:admin ~keeper_name:"dev-one" ~group_id:(Some "builders")
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "admin assigns keeper group" "SetKeeperGroupSuccess"
    (gql_string (gql_member "__typename" assigned));
  Alcotest.(check (option string))
    "assigned groupId" (Some "builders")
    (gql_string_opt (gql_member "groupId" assigned));
  let snap2 =
    exec_ok ~config ~allow_mutations:false read_q
    |> gql_member "data" |> gql_member "patchbay"
  in
  let members2 =
    gql_list (gql_member "groups" snap2)
    |> List.hd |> gql_member "members" |> gql_list
    |> List.map (fun m -> gql_string (gql_member "name" m))
  in
  Alcotest.(check (list string))
    "snapshot cache invalidated immediately on assign" [ "dev-one" ] members2;
  let unassigned =
    run_set ~caller:admin ~keeper_name:"dev-one" ~group_id:None
    |> gql_member "data" |> gql_member "setKeeperGroup"
  in
  Alcotest.(check string)
    "admin unassigns keeper group" "SetKeeperGroupSuccess"
    (gql_string (gql_member "__typename" unassigned));
  Alcotest.(check (option string))
    "unassigned groupId is null" None
    (gql_string_opt (gql_member "groupId" unassigned));
  let snap3 =
    exec_ok ~config ~allow_mutations:false read_q
    |> gql_member "data" |> gql_member "patchbay"
  in
  let members3 =
    gql_list (gql_member "groups" snap3)
    |> List.hd |> gql_member "members" |> gql_list
  in
  Alcotest.(check int)
    "snapshot reflects unassign immediately" 0 (List.length members3)

(* 18b. setKeeperGroup, deleteKeeperGroup and the dashboard config patch
        wait for the locks the other group and Keeper writers hold. The
        test holds a lock, starts the write, and checks after
        [group_lock_wait_sec] that the write has not acted yet. Without the
        lock the write finishes well inside that window. *)
let group_lock_wait_sec = 0.3

let test_patchbay_group_membership_waits_for_locks () =
  with_workspace @@ fun ~base_path ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p groups_dir;
  mkdir_p keepers_dir;
  let group_path = Filename.concat groups_dir "builders.toml" in
  let write_group () =
    write_raw group_path
      "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n"
  in
  let keeper_path = Filename.concat keepers_dir "dev-one.toml" in
  let keeper_text ?group instructions =
    let group_line =
      match group with None -> "" | Some id -> Printf.sprintf "group = %S\n" id
    in
    Printf.sprintf "[keeper]\nname = \"dev-one\"\n%sinstructions = %S\n"
      group_line instructions
  in
  let write_keeper ?group instructions =
    write_raw keeper_path (keeper_text ?group instructions)
  in
  let declared_group () =
    let snap = Masc.Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
    match Masc.Keeper_types_profile.snapshot_keeper_declaration snap "dev-one" with
    | Ok decl -> decl.Masc.Keeper_types_profile.declared_group
    | Error _ -> Alcotest.fail "dev-one declaration is unreadable"
  in
  let declared_instructions () =
    let snap = Masc.Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
    match Masc.Keeper_types_profile.snapshot_profile_defaults snap "dev-one" with
    | Ok defaults -> defaults.Masc.Keeper_types_profile.instructions
    | Error error ->
        Alcotest.fail (Masc.Keeper_types_profile.keeper_toml_load_error_to_string error)
  in
  let typename field response =
    response |> gql_member "data" |> gql_member field
    |> gql_member "__typename" |> gql_string
  in
  let delete_group () =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("id", `String "builders") ])
      {|mutation($id: String!) { deleteKeeperGroup(id: $id) { __typename } }|}
    |> typename "deleteKeeperGroup"
  in
  let assign_group () =
    exec_ok ~config ~caller:admin
      ~variables_json:
        (`Assoc
          [ ("keeperName", `String "dev-one"); ("groupId", `String "builders") ])
      {|mutation($keeperName: String!, $groupId: String) {
          setKeeperGroup(keeperName: $keeperName, groupId: $groupId) {
            __typename
          }
        }|}
    |> typename "setKeeperGroup"
  in
  let group_lock = Config_dir_resolver.config_patch_lock_path ~base_path in
  mkdir_p (Filename.dirname group_lock);
  let holding lock_path body =
    match File_lock_eio.with_durable_lock_observed ~lock_path body with
    | File_lock_eio.Lock_not_acquired error ->
        Alcotest.failf "lock %s: %s" lock_path
          (File_lock_eio.durable_lock_error_to_string error)
    | File_lock_eio.Body_completed { value; _ } -> value
  in
  let holding_group_lock body = holding group_lock body in
  (* Only the Keeper manifest lock, not the runtime config lock taken after
     it, so the phase pins the manifest lock. *)
  let holding_keeper_lock body =
    holding (File_lock_eio.lock_file_path keeper_path) body
  in
  (* Start [mutation] while [hold] holds its lock, wait, run [meanwhile] still
     holding it, then let the mutation finish. *)
  let while_held hold mutation ~meanwhile =
    Eio.Switch.run @@ fun sw ->
    hold (fun () ->
        let pending = Eio.Fiber.fork_promise ~sw mutation in
        Eio_unix.sleep group_lock_wait_sec;
        meanwhile ();
        pending)
    |> Eio.Promise.await_exn
  in
  (* A delete waits for the group lock and sees the Keeper that joined. *)
  write_group ();
  write_keeper "Build cleanly";
  let deleted =
    while_held holding_group_lock delete_group ~meanwhile:(fun () ->
        Alcotest.(check bool) "delete waits for the group lock" true
          (Sys.file_exists group_path);
        write_keeper ~group:"builders" "Build cleanly")
  in
  Alcotest.(check string) "delete sees the Keeper that joined meanwhile"
    "GroupHasMembers" deleted;
  Alcotest.(check bool) "the group stays" true (Sys.file_exists group_path);
  (* An assignment waits for the group lock and sees the group deleted. *)
  write_keeper "Build cleanly";
  let assigned_to_deleted =
    while_held holding_group_lock assign_group ~meanwhile:(fun () ->
        Alcotest.(check (option string)) "assignment waits for the group lock"
          None (declared_group ());
        Unix.unlink group_path)
  in
  Alcotest.(check string) "assignment sees the group deleted meanwhile"
    "KeeperGroupNotFound" assigned_to_deleted;
  Alcotest.(check (option string)) "the Keeper joins no deleted group" None
    (declared_group ());
  (* An assignment waits for the Keeper manifest lock and edits the Keeper
     file as written meanwhile. *)
  write_group ();
  let assigned =
    while_held holding_keeper_lock assign_group ~meanwhile:(fun () ->
        Alcotest.(check (option string))
          "assignment waits for the Keeper manifest lock" None
          (declared_group ());
        write_keeper "Changed meanwhile")
  in
  Alcotest.(check string) "assignment lands after the other write"
    "SetKeeperGroupSuccess" assigned;
  Alcotest.(check (option string)) "the Keeper joins the group"
    (Some "builders") (declared_group ());
  Alcotest.(check (option string)) "the write made meanwhile is kept"
    (Some "Changed meanwhile") (declared_instructions ());
  (* A dashboard config patch of the Keeper file waits for the Keeper
     manifest lock too, and reads the file as written meanwhile. It names
     the hash of that file, so it lands only when it read the file after the
     other write. *)
  write_keeper "Build cleanly";
  let patch_group () =
    Server_dashboard_http_candle_config.config_patch_json ~config
      ~actor:"group-lock-test" ~caller:None
      ~body_str:
        (Yojson.Safe.to_string
           (`Assoc
             [ ( "target",
                 `Assoc
                   [ ("kind", `String "keeper"); ("keeper", `String "dev-one") ] );
               ("dry_run", `Bool false);
               ( "expected_sha256",
                 `String
                   (Server_dashboard_http_v2_envelope.sha256_hex
                      (keeper_text "Changed meanwhile")) );
               ( "changes",
                 `List
                   [ `Assoc
                       [ ("op", `String "set_scalar");
                         ("table", `String "keeper");
                         ("key", `String "group");
                         ("value", `String "builders") ] ] ) ]))
      ()
  in
  let patched =
    while_held holding_keeper_lock patch_group ~meanwhile:(fun () ->
        Alcotest.(check (option string))
          "the config patch waits for the Keeper manifest lock" None
          (declared_group ());
        write_keeper "Changed meanwhile")
  in
  (match patched with
   | Ok _ -> ()
   | Error (_, body) ->
       Alcotest.failf "the config patch was refused: %s"
         (Yojson.Safe.to_string body));
  Alcotest.(check (option string)) "the patch joins the group"
    (Some "builders") (declared_group ());
  Alcotest.(check (option string)) "the patch keeps the write made meanwhile"
    (Some "Changed meanwhile") (declared_instructions ())

(* 18c. deleteKeeperGroup refuses while a Keeper config journal awaits
        recovery. Recovery writes the journal's before-image back on
        restart, and that file names the group although no Keeper file does
        now. Once the journal is cleared, the same delete goes through. *)
let test_delete_keeper_group_waits_for_config_recovery () =
  with_workspace @@ fun ~base_path ~config ->
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let config_root =
    Config_dir_resolver.config_root_path_for_base_path ~base_path
  in
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  mkdir_p groups_dir;
  mkdir_p keepers_dir;
  let group_path = Filename.concat groups_dir "builders.toml" in
  write_raw group_path
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  let keeper_path = Filename.concat keepers_dir "dev-one.toml" in
  write_raw keeper_path "[keeper]\nname = \"dev-one\"\ninstructions = \"after\"\n";
  let record =
    { Keeper_config_journal.tx_id = "tx-group-delete-fixture"
    ; keeper_name = "dev-one"
    ; manifest_before =
        Keeper_config_journal.Manifest_bytes
          "[keeper]\nname = \"dev-one\"\ngroup = \"builders\"\ninstructions = \"before\"\n"
    ; runtime_before = None
    ; manifest_path = keeper_path
    ; runtime_path = None
    ; started_at_unix = 0.0
    ; phase = Keeper_config_journal.Manifest_committed
    }
  in
  (match Keeper_config_journal.stage ~base_path record with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let delete_group () =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("id", `String "builders") ])
      {|mutation($id: String!) {
          deleteKeeperGroup(id: $id) {
            __typename
            ... on KeeperGroupValidationFailure { reason }
          }
        }|}
    |> gql_member "data" |> gql_member "deleteKeeperGroup"
  in
  let refused = delete_group () in
  Alcotest.(check string) "a pending journal refuses the delete"
    "KeeperGroupValidationFailure"
    (gql_string (gql_member "__typename" refused));
  Alcotest.(check bool) "the refusal names the pending journal" true
    (Astring.String.is_infix ~affix:"awaits recovery (tx=tx-group-delete-fixture"
       (gql_string (gql_member "reason" refused)));
  Alcotest.(check bool) "the group file stays" true (Sys.file_exists group_path);
  (match
     Keeper_config_journal.clear
       ~journal_path:(Keeper_config_journal.journal_path_for_base_path ~base_path)
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check string) "the delete goes through once the journal is cleared"
    "DeleteKeeperGroupSuccess"
    (gql_string (gql_member "__typename" (delete_group ())));
  Alcotest.(check bool) "the group file is gone" false
    (Sys.file_exists group_path)

(* 18d. A settings patch of a group reads the file as the group's members do.
        They refuse a link and a group without a name, so the patch refuses
        both before it writes, even when its edit would give the name. *)
let test_settings_patch_refuses_an_unreadable_group_file () =
  with_workspace @@ fun ~base_path ~config ->
  let groups_dir =
    Filename.concat
      (Config_dir_resolver.config_root_path_for_base_path ~base_path)
      "groups"
  in
  mkdir_p groups_dir;
  let group_path id = Filename.concat groups_dir (id ^ ".toml") in
  let text = "# kept\n[group]\nname = \"Builders\"\n" in
  let rename ?(text = text) ~dry_run id =
    Server_dashboard_http_candle_config.config_patch_json ~config
      ~actor:"group-link-test" ~caller:None
      ~body_str:
        (Yojson.Safe.to_string
           (`Assoc
             [ ("target", `String ("group:" ^ id));
               ("dry_run", `Bool dry_run);
               ( "expected_sha256",
                 `String (Server_dashboard_http_v2_envelope.sha256_hex text) );
               ( "changes",
                 `List
                   [ `Assoc
                       [ ("op", `String "set_scalar");
                         ("table", `String "group");
                         ("key", `String "name");
                         ("value", `String "Makers") ] ] ) ]))
      ()
  in
  write_raw (group_path "builders") text;
  (match rename ~dry_run:false "builders" with
   | Ok _ -> ()
   | Error (_, body) ->
       Alcotest.failf "the patch of a regular file was refused: %s"
         (Yojson.Safe.to_string body));
  Alcotest.(check string) "a regular group file takes the new name"
    "# kept\n[group]\nname = \"Makers\"\n"
    (Fs_compat.load_file (group_path "builders"));
  let shared = Filename.concat base_path "shared-group.toml" in
  write_raw shared text;
  Unix.symlink shared (group_path "linked");
  List.iter
    (fun dry_run ->
      match rename ~dry_run "linked" with
      | Ok _ -> Alcotest.failf "a linked group file was patched (dry_run=%b)" dry_run
      | Error (_, body) ->
          Alcotest.(check string) "the group file does not read" "store_unavailable"
            (gql_string (gql_member "code" (gql_member "error" body))))
    [ true; false ];
  Alcotest.(check bool) "the link is still a link" true
    ((Unix.lstat (group_path "linked")).Unix.st_kind = Unix.S_LNK);
  Alcotest.(check string) "the file it points to is unchanged" text
    (Fs_compat.load_file shared);
  let nameless = "[group]\nname = \"\"\n" in
  write_raw (group_path "nameless") nameless;
  List.iter
    (fun dry_run ->
      match rename ~text:nameless ~dry_run "nameless" with
      | Ok _ -> Alcotest.failf "a nameless group was patched (dry_run=%b)" dry_run
      | Error (_, body) ->
          Alcotest.(check string) "the stored group does not parse"
            "validation_failed"
            (gql_string (gql_member "code" (gql_member "error" body))))
    [ true; false ];
  Alcotest.(check string) "the nameless group is unchanged" nameless
    (Fs_compat.load_file (group_path "nameless"))

let suites =
  let open Alcotest in
  [ ( "patchbay groups"
    , [ test_case "saveKeeperGroup and deleteKeeperGroup CanAdmin and GroupHasMembers"
            `Quick test_patchbay_keeper_group_mutations
      ; test_case "uploadCheckHarness, cancelCheckRun and a group's checkRuns"
            `Quick test_check_harness_and_cancel_mutations
      ; test_case "saveKeeperGroup refuses a goal id the Goal store does not hold"
            `Quick test_patchbay_save_keeper_group_refuses_unknown_goal
      ; test_case "saveKeeperGroup stores, refuses, keeps and clears requires"
            `Quick test_patchbay_save_keeper_group_requires_identities
      ; test_case "saveKeeperGroup stores, refuses, keeps and clears checks"
            `Quick test_patchbay_save_keeper_group_checks
      ; test_case "shutGuestPaths tells whoever may change the guests"
            `Quick test_patchbay_shut_guest_paths
      ; test_case "patchbay field_permissions, RBAC narrowing, GET mutation rejection"
            `Quick test_patchbay_rbac_and_get_mutation_rejection
      ; test_case "configuredKeeperNames, setKeeperGroup"
            `Quick test_patchbay_configured_keepers_and_set_keeper_group
      ; test_case "setKeeperGroup and deleteKeeperGroup wait for group and Keeper locks"
            `Quick test_patchbay_group_membership_waits_for_locks
      ; test_case "deleteKeeperGroup refuses while a config journal awaits recovery"
            `Quick test_delete_keeper_group_waits_for_config_recovery
      ; test_case "a settings patch refuses a group file its members cannot read"
            `Quick test_settings_patch_refuses_an_unreadable_group_file
      ] )
  ]
