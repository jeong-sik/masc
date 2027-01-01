(** Tests for standalone [Graphql_keepers] ([Query.keepers], [Query.keeperTurns]). *)

open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_keepers_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with Unix.Unix_error _ | Sys_error _ -> ()

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let id_or_fail label = function
  | Ok v -> v
  | Error err -> Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)

(* A row shows the runtime its Keeper runs on, so the rows need a loaded
   catalog. *)
let test_runtime_toml =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}

let runtime_initialized = ref false

let ensure_runtime () =
  if not !runtime_initialized then begin
    let path = Filename.temp_file "test-graphql-keepers-runtime-" ".toml" in
    Fun.protect
      ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
      (fun () ->
        Out_channel.with_open_bin path (fun oc ->
          output_string oc test_runtime_toml);
        match Runtime.init_default ~config_path:path with
        | Ok () -> runtime_initialized := true
        | Error err -> Alcotest.failf "Runtime.init_default failed: %s" err)
  end

let with_pending_confirm_read_result value f =
  let previous = Atomic.get Workspace_hooks.operator_pending_confirm_read_result_fn in
  Atomic.set Workspace_hooks.operator_pending_confirm_read_result_fn (fun _ -> value);
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.operator_pending_confirm_read_result_fn previous)
    f

let with_workspace_env f =
  Config_dir_resolver.reset ();
  Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ensure_runtime ();
  ignore (Workspace.init config ~agent_name:None);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Keeper_registry.For_testing.clear ();
      Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
      Keeper_runtime.reset_test_state base_path;
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      cleanup_dir base_path)
    (fun () -> f ~env ~base_path ~config)

let with_workspace_clock f =
  with_workspace_env (fun ~env -> f ~clock:(Eio.Stdenv.clock env))

let with_workspace f = with_workspace_clock (fun ~clock:_ -> f)

(* A roster row is judged for its reader. The one here reads every Keeper,
   unless a test says which ones. *)
let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ())
    ?keeper_costs ?models_metrics ?(reads_keeper = Fun.const true) ?keeper_turn_census ?authz_state
    ?observer_instance_id ?variables_json query =
  let resp =
    Masc_test_graphql.handle_query ~config ~caller ?keeper_costs ?models_metrics ~reads_keeper
      ?keeper_turn_census
      ?authz_state
      ?observer_instance_id ?variables_json ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body

let error_messages json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with
  | `Null -> []
  | errs -> List.map (fun e -> e |> member "message" |> to_string) (to_list errs)

let seed_declaration ~base_path ?group name =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name in
  let group_line =
    match group with
    | Some g -> Printf.sprintf "group = %S\n" g
    | None -> ""
  in
  write_file path
    (Printf.sprintf
       "[keeper]\n\
        activation_mode = \"manual\"\n\
        sandbox_profile = \"docker\"\n\
        sandbox_image = \"base\"\n\
        instructions = \"Test keeper.\"\n\
        %s"
       group_line)

let seed_persisted_snapshot ~config name =
  let meta =
    ok_or_fail ("meta fixture " ^ name)
      (Masc_test_deps.meta_of_json_fixture (`Assoc [ ("name", `String name) ]))
  in
  ok_or_fail ("replace_snapshot " ^ name)
    (Keeper_meta_store.replace_snapshot config meta)

let seed_persisted_keeper ~base_path ~config ?group name =
  seed_declaration ~base_path ?group name;
  seed_persisted_snapshot ~config name

let test_roster_receipt_and_live_action () =
  with_workspace @@ fun ~base_path ~config ->
  let name = "receipt-action" in
  seed_persisted_keeper ~base_path ~config name;
  let meta = ok_or_fail "roster meta"
      (Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String name])) in
  ignore (Keeper_registry.For_testing.register ~base_path name meta);
  Keeper_registry.set_failure_reason ~base_path name
    (Some (Keeper_registry.Turn_effect_review
       { reason = Terminal_effect_failed; code = "opaque"; runtime_id = None; detail = "fixture" }));
  let receipt = Keeper_types_support.keeper_execution_receipt_store config name in
  let append reason =
    Dated_jsonl.append receipt
      (`Assoc [ "trace_id", `String "prior"; "turn_count", `Int 42
              ; "ended_at", `String "2026-10-20T00:00:00Z"
              ; "operator_disposition", `String "retry_later"
              ; "operator_disposition_reason", `String reason
              ; "runtime", `Assoc [ "lane_evidence", `Null ] ])
  in
  let open Yojson.Safe.Util in
  let observation () =
    let result = exec_ok ~config
      {|query { keepers(fresh: true, name: "receipt-action") {
           members { observation { ... on KeeperRosterReady {
             operatorDisposition operatorDispositionReason receiptDisposition { kind reason }
             attention { state summary }
           } } }
         } }|} in
    Alcotest.(check (list string)) "query resolves" [] (error_messages result);
    result |> member "data" |> member "keepers" |> member "members" |> index 0
      |> member "observation"
  in
  let read ~review () =
    let row = observation () in
    Alcotest.(check (option string)) "current review"
      (if review then Some "effect_review_required" else None)
      (row |> member "operatorDisposition" |> to_string_option);
    Alcotest.(check (option string)) "current reason"
      (if review then Some "terminal_effect_failed" else None)
      (row |> member "operatorDispositionReason" |> to_string_option);
    row |> member "receiptDisposition"
  in
  Alcotest.(check bool) "no recorded action" true (read ~review:true () = `Null);
  append "provider_runtime_error";
  let recorded = read ~review:true () in
  Alcotest.(check string) "recorded kind" "RETRY_LATER" (member "kind" recorded |> to_string);
  Alcotest.(check string) "recorded reason" "PROVIDER_RUNTIME_ERROR"
    (member "reason" recorded |> to_string);
  Keeper_registry.set_failure_reason ~base_path name None;
  Alcotest.(check bool) "the old receipt remains history when the current failure clears"
    true (read ~review:false () = recorded);
  append "healthy";
  Alcotest.(check bool) "contradictory evidence" true (read ~review:false () = `Null);
  Dated_jsonl.append receipt
    (`Assoc [ "trace_id", `String (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
            ; "turn_count", `Int 43; "ended_at", `String "2026-10-20T00:00:01Z"
            ; "operator_disposition", `String "pass"; "operator_disposition_reason", `String "healthy" ]);
  let action row = row |> member "operatorDisposition" |> to_string_option in
  Alcotest.(check (option string)) "verified pass" (Some "pass") (action (observation ()));
  let decisions = Keeper_types_support.keeper_decision_log_path config name in
  mkdir_p decisions;
  let partial = observation () in
  Alcotest.(check (option string)) "unverified pass" None (action partial);
  Alcotest.(check string) "receipt history stays intact" "PASS"
    (partial |> member "receiptDisposition" |> member "kind" |> to_string);
  Alcotest.(check string) "attention distinguishes a read failure" "BLOCKED"
    (partial |> member "attention" |> member "state" |> to_string);
  Alcotest.(check bool) "the read failure has a summary" true
    (Option.is_some (partial |> member "attention" |> member "summary" |> to_string_option));
  Unix.rmdir decisions;
  Alcotest.(check (option string)) "verified on repair" (Some "pass") (action (observation ()))

let test_field_permissions_and_denied_callers () =
  with_workspace @@ fun ~base_path:_ ~config ->
  Alcotest.(check bool)
    "field_permissions declares Query.keepers with CanReadState"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "keepers"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  Alcotest.(check bool)
    "field_permissions declares Query.keeperTurns with CanReadState"
    true
    (List.exists
       (fun (parent, field, perm) ->
         parent = "Query" && field = "keeperTurns"
         && perm = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  let ps_read_only =
    id_or_fail "ps_read_only"
      (Authz_types.Permission_set_id.of_string "ps-keepers-read-only")
  in
  let read_only_worker =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    ; narrowing =
        Auth.Narrowed_by
          { permission_set_id = ps_read_only
          ; name = "read-only"
          ; permissions =
              Authz_permission_set_event.Permissions.of_list
                [ Masc_domain.CanReadState ]
          }
    }
  in
  let ps_broadcast_only =
    id_or_fail "ps_broadcast_only"
      (Authz_types.Permission_set_id.of_string "ps-keepers-broadcast-only")
  in
  let broadcast_only_worker =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    ; narrowing =
        Auth.Narrowed_by
          { permission_set_id = ps_broadcast_only
          ; name = "broadcast-only"
          ; permissions =
              Authz_permission_set_event.Permissions.of_list
                [ Masc_domain.CanBroadcast ]
          }
    }
  in
  let player =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Player
    ; narrowing = Auth.Unnarrowed
    }
  in
  let only_error json =
    let open Yojson.Safe.Util in
    match json |> member "errors" |> to_list with
    | [ error ] -> error
    | _ -> Alcotest.failf "expected one error, got %s" (Yojson.Safe.to_string json)
  in
  let check_forbidden label json =
    let open Yojson.Safe.Util in
    Alcotest.(check string) label "FORBIDDEN"
      (only_error json |> member "extensions" |> member "code" |> to_string)
  in
  (* Query.keepers requires CanReadState: a read-only narrowed worker lists the
     Keepers; one who may only broadcast and a Player are refused. *)
  List.iter
    (fun (label, caller) ->
      check_forbidden (label ^ " denied Query.keepers")
        (exec_ok ~config ~caller "{ keepers { total } }"))
    [ ("broadcast-only worker", broadcast_only_worker); ("player", player) ];
  Alcotest.(check (list string))
    "read-only worker allowed Query.keepers" []
    (error_messages
       (exec_ok ~config ~caller:read_only_worker "{ keepers { total } }"));
  (* Query.keeperTurns requires CanReadState: broadcast-only narrowed workers
     and Players are refused; read-only callers are admitted. *)
  List.iter
    (fun (label, caller) ->
      check_forbidden (label ^ " denied Query.keeperTurns")
        (exec_ok ~config ~caller ~reads_keeper:(fun _ -> true)
           "{ keeperTurns { observerInstanceId } }"))
    [ ("broadcast-only worker", broadcast_only_worker); ("player", player) ];
  with_pending_confirm_read_result (Ok []) (fun () ->
    Alcotest.(check (list string))
      "read-only worker allowed Query.keeperTurns" []
      (error_messages
         (exec_ok ~config ~caller:read_only_worker ~reads_keeper:(fun _ -> true)
            "{ keeperTurns { observerInstanceId } }")))

(* [node(id:)] for a Keeper reads the same roster, so it fails as
   [Query.keepers] does: same message, same [KEEPER_ROSTER_UNAVAILABLE] code,
   which a client reads to keep the Keeper it has. *)
let test_keeper_roster_read_error () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let read () = exec_ok ~config "{ keepers { total } }" in
  let alpha_id =
    match Keeper_id.Keeper_name.of_string "alpha" with
    | Ok name -> Graphql_node_ref.encode (Graphql_node_ref.Keeper name)
    | Error reason -> Alcotest.fail reason
  in
  let read_node () =
    exec_ok ~config ~variables_json:(`Assoc [ ("id", `String alpha_id) ])
      "query Q($id: ID!) { node(id: $id) { id } }"
  in
  let only_error json =
    match json |> member "errors" |> to_list with
    | [ error ] -> error
    | _ -> Alcotest.fail "expected one roster error"
  in
  Alcotest.(check (list string)) "initial roster" [] (error_messages (read ()));
  Alcotest.(check (list string)) "initial node" [] (error_messages (read_node ()));
  let path = Workspace.keepers_runtime_dir config in
  let saved = path ^ ".fixture-retained" in
  Unix.rename path saved;
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists path then Sys.remove path;
      Unix.rename saved path)
    (fun () ->
      Out_channel.with_open_bin path (fun out -> output_string out "not a directory");
      let unavailable = read () in
      let error = only_error unavailable in
      Alcotest.(check bool) "no roster payload" true (member "data" unavailable = `Null);
      Alcotest.(check (list string)) "root field" [ "keepers" ]
        (error |> member "path" |> to_list |> List.map to_string);
      Alcotest.(check string) "typed census failure" "KEEPER_ROSTER_UNAVAILABLE"
        (error |> member "extensions" |> member "code" |> to_string);
      let node_error = only_error (read_node ()) in
      Alcotest.(check (list string)) "node field" [ "node" ]
        (node_error |> member "path" |> to_list |> List.map to_string);
      Alcotest.(check string) "node fails with the root's message"
        (error |> member "message" |> to_string)
        (node_error |> member "message" |> to_string);
      Alcotest.(check string) "node fails with the root's code" "KEEPER_ROSTER_UNAVAILABLE"
        (node_error |> member "extensions" |> member "code" |> to_string));
  Alcotest.(check (list string)) "roster recovers" [] (error_messages (read ()));
  Alcotest.(check (list string)) "node recovers" [] (error_messages (read_node ()))

(* The Keepers a page lists, and what the roster observed of each. *)
let members page = Yojson.Safe.Util.(page |> member "members" |> to_list)
let observations page = List.map (Yojson.Safe.Util.member "observation") (members page)

let find_member name page =
  match
    List.find_opt
      (fun keeper -> Yojson.Safe.Util.member "name" keeper = `String name)
      (members page)
  with
  | Some keeper -> keeper
  | None -> Alcotest.failf "missing Keeper %s" name

let test_keepers_roster_rows_ownership_pagination_and_admin_candle_gate () =
  with_workspace @@ fun ~base_path ~config ->
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ "alpha" ]
  @@ fun fx ->
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"beta" ~engine_name:"beta";
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  let admin_pat_caller =
    let req : Auth_gate.request =
      { credentials =
          { authorization =
              [ "Bearer " ^ Authz_credential_token.Pat.to_string fx.admin_pat ]
          ; internal_token = []
          ; session_cookies = []
          ; query_credential = false
          }
      ; method_ = Authz_browser_request.Safe
      ; origin = Authz_browser_request.No_origin
      ; csrf = None
      }
    in
    match
      Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) Route_access.Read_auth req
    with
    | Ok (Auth_gate.Authenticated caller) -> caller
    | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
        Alcotest.fail "fixture admin PAT refused by Auth_gate"
  in
  seed_persisted_keeper ~base_path ~config ~group:"ops" "alpha";
  seed_persisted_keeper ~base_path ~config "beta";
  seed_declaration ~base_path ~group:"lab" "gamma";
  (* The snapshot cannot answer either configuration question. The TOML
     answers one even though the missing sandbox prevents admission. *)
  let delta_path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "delta" in
  write_file delta_path
    "[keeper]\nactivation_mode = \"manual\"\ninstructions = \"Missing sandbox profile\"\n";
  seed_persisted_snapshot ~config "delta";
  let open Yojson.Safe.Util in
  let query =
    {|query Keepers($limit: Int, $offset: Int, $name: String, $fresh: Boolean) {
        keepers(limit: $limit, offset: $offset, name: $name, fresh: $fresh) {
          observerInstanceId
          total
          limit
          truncated
          offset
          nextOffset
          rosterRevision
          name
          candle {
            __typename
            ... on KeeperCandleOff { status }
            ... on KeeperCandleDisabled { status reason }
            ... on KeeperCandleReady { status issuedMilli burnedMilli circulatingMilli }
          }
          members { name observation {
            __typename
            ... on KeeperRosterReady {
              group
              ownership { kind ownerAccountId }
              meta { sandboxProfile }
              status
              phase
              health
              paused
              keepaliveRunning
              activationMode
              runtimeId
              attention { state summary }
              runtimePathRest { status runtimeId }
              context { provenance contextRatio }
              portrait {
                __typename
                ... on KeeperPortraitReady {
                  equipment { face neck head hand base back }
                  style
                  body {
                    wax halfWidth halfHeight corner
                    drips { x length width }
                    flame flameSize flameLean twinFlame
                    horns hornColour hornLength
                    eyes mouth blush
                  }
                }
                ... on KeeperPortraitUnavailable { reason }
              }
              candleBalanceMilli
              candleAccountRevision
            }
            ... on KeeperRosterDeclared {
              group
              ownership { kind ownerAccountId }
              status
              phase
              keepaliveRunning
              attention { state }
              preparationRequirements
              portrait { __typename }
              candleBalanceMilli
              candleAccountRevision
            }
            ... on KeeperRosterUnreadable {
              ownership { kind ownerAccountId }
              effectiveMetaError { message }
              persistedMeta { sandboxProfile }
              persistedActivationMode
              portrait { __typename }
              candleBalanceMilli
              candleAccountRevision
            }
          } }
        }
      }|}
  in
  let admin_json =
    exec_ok ~config ~authz_state ~observer_instance_id:"inst-test.42"
      ~variables_json:(`Assoc [ ("fresh", `Bool true) ])
      query
  in
  Alcotest.(check (list string)) "admin keepers has no errors" []
    (error_messages admin_json);
  let page = admin_json |> member "data" |> member "keepers" in
  Alcotest.(check string) "observerInstanceId echoes workspace scope instance"
    "inst-test.42"
    (page |> member "observerInstanceId" |> to_string);
  Alcotest.(check int) "total" 4 (page |> member "total" |> to_int);
  Alcotest.(check bool) "truncated" false (page |> member "truncated" |> to_bool);
  Alcotest.(check string) "admin session receives Candle observation"
    "KeeperCandleOff"
    (page |> member "candle" |> member "__typename" |> to_string);
  let find_row name = find_member name page |> member "observation" in
  let alpha = find_row "alpha" in
  Alcotest.(check string) "alpha typename" "KeeperRosterReady"
    (alpha |> member "__typename" |> to_string);
  Alcotest.(check (option string)) "alpha group" (Some "ops")
    (alpha |> member "group" |> to_string_option);
  Alcotest.(check string) "alpha ownership kind" "OPERATOR"
    (alpha |> member "ownership" |> member "kind" |> to_string);
  Alcotest.(check string) "alpha portrait typename" "KeeperPortraitReady"
    (alpha |> member "portrait" |> member "__typename" |> to_string);
  let drawn = alpha |> member "portrait" |> member "body" in
  let (body : Keeper_portrait_look.body) =
    Keeper_portrait_look.body_of_name "alpha"
  in
  Alcotest.(check string) "alpha is painted in the style of its name"
    (String.uppercase_ascii
       (Keeper_portrait_style.to_string (Keeper_portrait_style.of_name "alpha")))
    (alpha |> member "portrait" |> member "style" |> to_string);
  let measures names json =
    List.map (fun name -> json |> member name |> to_float) names
  in
  Alcotest.(check (list (float 0.)))
    "alpha has the candle its portrait is drawn from"
    [ body.half_width; body.half_height; body.corner; body.flame_size
    ; body.flame_lean; body.horn_length
    ]
    (measures
       [ "halfWidth"; "halfHeight"; "corner"; "flameSize"; "flameLean"
       ; "hornLength"
       ]
       drawn);
  Alcotest.(check (list (list (float 0.)))) "and every drip of it"
    (List.map
       (fun (drip : Keeper_portrait_look.drip) ->
         [ drip.drip_x; drip.drip_length; drip.drip_width ])
       body.drips)
    (drawn |> member "drips" |> to_list
     |> List.map (measures [ "x"; "length"; "width" ]));
  Alcotest.(check (pair bool bool)) "with its wicks and its blush"
    (body.twin_flame, body.blush)
    ( drawn |> member "twinFlame" |> to_bool
    , drawn |> member "blush" |> to_bool );
  let beta = find_row "beta" in
  Alcotest.(check string) "beta typename" "KeeperRosterReady"
    (beta |> member "__typename" |> to_string);
  Alcotest.(check string) "beta ownership kind" "PERSON"
    (beta |> member "ownership" |> member "kind" |> to_string);
  Alcotest.(check (option string)) "beta ownerAccountId"
    (Some (Authz_types.User_id.to_string fx.worker_user_id))
    (beta |> member "ownership" |> member "ownerAccountId" |> to_string_option);
  let gamma = find_row "gamma" in
  Alcotest.(check string) "gamma typename" "KeeperRosterDeclared"
    (gamma |> member "__typename" |> to_string);
  Alcotest.(check string) "gamma status" "unbooted"
    (gamma |> member "status" |> to_string);
  Alcotest.(check (list string)) "gamma preparationRequirements"
    [ "RUNTIME_CHECK_REQUIRED"; "SANDBOX_CHECK_REQUIRED" ]
    (gamma |> member "preparationRequirements" |> to_list |> List.map to_string);
  let delta = find_row "delta" in
  Alcotest.(check string) "delta typename" "KeeperRosterUnreadable"
    (delta |> member "__typename" |> to_string);
  Alcotest.(check bool) "delta says why it cannot be read" true
    (delta |> member "effectiveMetaError" |> member "message" |> to_string <> "");
  Alcotest.(check bool) "a missing profile is not a Docker declaration" true
    (delta |> member "persistedMeta" = `Null);
  Alcotest.(check string) "the explicit activation is still known" "manual"
    (delta |> member "persistedActivationMode" |> to_string);
  (* One Keeper read by its name or its id gives the row the roster gives,
     whether it has started ([alpha]) or is only declared ([gamma]). *)
  List.iter
    (fun name ->
      let named =
        exec_ok ~config ~authz_state ~observer_instance_id:"inst-test.42"
          ~variables_json:(`Assoc [ ("name", `String name) ])
          query
      in
      Alcotest.(check (list string)) (name ^ " read by name")
        [ Yojson.Safe.to_string (find_member name page) ]
        (named |> member "data" |> member "keepers" |> members
         |> List.map Yojson.Safe.to_string);
      let id =
        match Keeper_id.Keeper_name.of_string name with
        | Ok keeper -> Graphql_node_ref.encode (Graphql_node_ref.Keeper keeper)
        | Error reason -> Alcotest.fail reason
      in
      let node =
        exec_ok ~config ~authz_state
          ~variables_json:(`Assoc [ ("id", `String id) ])
          {|query Q($id: ID!) {
              node(id: $id) { ... on Keeper { observation { __typename } } }
            }|}
      in
      Alcotest.(check string) (name ^ " read by id")
        (find_row name |> member "__typename" |> to_string)
        (node |> member "data" |> member "node" |> member "observation"
         |> member "__typename" |> to_string))
    [ "alpha"; "gamma" ];
  (* Worker session AND Admin PAT receive roster + ownership, NEVER Candle data. *)
  let worker =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    }
  in
  List.iter
    (fun (label, caller) ->
      let resp_json =
        exec_ok ~config ~caller ~authz_state
          ~variables_json:(`Assoc [ ("fresh", `Bool true) ])
          query
      in
      Alcotest.(check (list string)) (label ^ " keepers has no errors") []
        (error_messages resp_json);
      let cpage = resp_json |> member "data" |> member "keepers" in
      Alcotest.(check int) (label ^ " sees all 4 keepers") 4
        (cpage |> member "total" |> to_int);
      Alcotest.(check bool) (label ^ " candle is null") true
        (cpage |> member "candle" = `Null);
      List.iter
        (fun r ->
          Alcotest.(check bool) (label ^ " row candleBalanceMilli is null") true
            (r |> member "candleBalanceMilli" = `Null);
          Alcotest.(check bool) (label ^ " row candleAccountRevision is null")
            true
            (r |> member "candleAccountRevision" = `Null))
        (observations cpage))
    [ ("worker", worker); ("admin PAT", admin_pat_caller) ];
  (* Pagination, observer-instance epoch binding, and authz_head binding *)
  let page1 =
    exec_ok ~config ~authz_state ~observer_instance_id:"inst-test.42"
      ~variables_json:(`Assoc [ ("limit", `Int 2); ("offset", `Int 0) ])
      query
    |> member "data" |> member "keepers"
  in
  Alcotest.(check int) "page1 lists two Keepers" 2 (List.length (members page1));
  Alcotest.(check int) "page1 total" 4 (page1 |> member "total" |> to_int);
  Alcotest.(check bool) "page1 truncated" true
    (page1 |> member "truncated" |> to_bool);
  Alcotest.(check (option int)) "page1 nextOffset" (Some 2)
    (page1 |> member "nextOffset" |> to_int_option);
  let rev1 =
    match page1 |> member "rosterRevision" |> to_string_option with
    | Some rev -> rev
    | None -> Alcotest.fail "page1 rosterRevision must be present"
  in
  let page1_next_epoch =
    exec_ok ~config ~authz_state ~observer_instance_id:"inst-test.43"
      ~variables_json:(`Assoc [ ("limit", `Int 2); ("offset", `Int 0) ])
      query
    |> member "data" |> member "keepers"
  in
  Alcotest.(check string) "new epoch observerInstanceId" "inst-test.43"
    (page1_next_epoch |> member "observerInstanceId" |> to_string);
  let rev_next_epoch =
    match page1_next_epoch |> member "rosterRevision" |> to_string_option with
    | Some rev -> rev
    | None -> Alcotest.fail "page1_next_epoch rosterRevision must be present"
  in
  Alcotest.(check bool) "workspace scope epoch change rotates rosterRevision"
    true
    (not (String.equal rev1 rev_next_epoch));
  (* Mutating ownership in authz_zone advances authz_head and rotates rosterRevision. *)
  Masc_test_rbac_fixture.register_operator_keeper fx "gamma";
  let updated_authz_state =
    match Authz_zone.read fx.zone with
    | Ok snap -> (snap :> Authz_zone.snapshot).Authz_zone.state
    | Error _ -> Alcotest.fail "Authz_zone.read failed after ownership update"
  in
  let page1_after_authz =
    exec_ok ~config ~authz_state:updated_authz_state
      ~observer_instance_id:"inst-test.42"
      ~variables_json:(`Assoc [ ("limit", `Int 2); ("offset", `Int 0) ])
      query
    |> member "data" |> member "keepers"
  in
  let rev_after_authz =
    match page1_after_authz |> member "rosterRevision" |> to_string_option with
    | Some rev -> rev
    | None -> Alcotest.fail "page1_after_authz rosterRevision must be present"
  in
  Alcotest.(check bool) "authz_head advance rotates rosterRevision" true
    (not (String.equal rev1 rev_after_authz));
  let page2 =
    exec_ok ~config ~authz_state
      ~variables_json:(`Assoc [ ("limit", `Int 2); ("offset", `Int 2) ])
      query
    |> member "data" |> member "keepers"
  in
  Alcotest.(check int) "page2 lists two Keepers" 2 (List.length (members page2));
  Alcotest.(check bool) "page2 truncated" false
    (page2 |> member "truncated" |> to_bool);
  Alcotest.(check (option int)) "page2 nextOffset" None
    (page2 |> member "nextOffset" |> to_int_option);
  (* Named single-keeper read *)
  let named =
    exec_ok ~config ~authz_state
      ~variables_json:(`Assoc [ ("name", `String "alpha") ])
      query
    |> member "data" |> member "keepers"
  in
  Alcotest.(check (option string)) "named echo" (Some "alpha")
    (named |> member "name" |> to_string_option);
  (* Invalid arguments fail closed *)
  Alcotest.(check bool) "name + offset rejected" true
    (List.length
       (error_messages
          (exec_ok ~config ~authz_state
             ~variables_json:
               (`Assoc [ ("name", `String "alpha"); ("offset", `Int 0) ])
             query))
     >= 1);
  Alcotest.(check bool) "negative offset rejected" true
    (List.length
       (error_messages
          (exec_ok ~config ~authz_state
             ~variables_json:(`Assoc [ ("offset", `Int (-1)) ])
             query))
     >= 1);
  Alcotest.(check bool) "invalid keeper name rejected" true
    (List.length
       (error_messages
          (exec_ok ~config ~authz_state
             ~variables_json:(`Assoc [ ("name", `String "bad name!") ])
             query))
     >= 1);
  let read_delta () =
    let response =
      exec_ok ~config ~authz_state
        ~variables_json:(`Assoc [ "fresh", `Bool true ]) query
    in
    Alcotest.(check (list string)) "fresh roster has no query errors" []
      (error_messages response);
    response |> member "data" |> member "keepers" |> find_member "delta"
    |> member "observation"
  in
  write_file delta_path
    "[keeper]\n\
     activation_mode = \"invalid\"\n\
     sandbox_profile = \"docker\"\n\
     sandbox_image = \"base\"\n\
     instructions = \"Test keeper.\"\n";
  let invalid = read_delta () in
  Alcotest.(check string) "an invalid declaration still has an error row" "KeeperRosterUnreadable"
    (invalid |> member "__typename" |> to_string);
  Alcotest.(check bool) "unreadable TOML has no saved activation or sandbox" true
    (invalid |> member "persistedActivationMode" = `Null
     && invalid |> member "persistedMeta" = `Null);
  seed_declaration ~base_path "delta";
  let repaired = read_delta () in
  Alcotest.(check string) "the same snapshot is ready after a TOML repair" "KeeperRosterReady"
    (repaired |> member "__typename" |> to_string);
  Alcotest.(check string) "repaired activation" "manual"
    (repaired |> member "activationMode" |> to_string);
  Alcotest.(check string) "repaired sandbox" "docker"
    (repaired |> member "meta" |> member "sandboxProfile" |> to_string)

let test_keeper_turns_filtering_and_owner_states () =
  with_workspace @@ fun ~base_path ~config ->
  seed_persisted_keeper ~base_path ~config "alpha";
  seed_persisted_keeper ~base_path ~config "beta";
  let open Yojson.Safe.Util in
  let query =
    {|{
        keeperTurns {
          observerInstanceId
          waitingErrors { source waitingOn }
          keepers {
            __typename
            ... on KeeperTurnReady {
              keeperName
              chatControlToken
              turn { lane interruptToken }
              waiting {
                state
                waitingCount
                stateHoldingCount
                sources { source count }
                waitingHeads { source what nextAction }
              }
            }
            ... on KeeperTurnUnavailable {
              keeperName
              detail
              waiting {
                state
                waitingCount
                sources { source count }
              }
            }
          }
        }
      }|}
  in
  with_pending_confirm_read_result (Ok []) @@ fun () ->
  (* Before owners are installed: visible keeper reports KeeperTurnUnavailable,
     reads_keeper hides unreadable keepers, and per-keeper owner read errors
     surface as waiting.state = WAITING with read_error rows. *)
  let before_json =
    exec_ok ~config ~reads_keeper:(fun k -> String.equal k "alpha")
      ~observer_instance_id:"inst-turns.7" query
  in
  Alcotest.(check (list string)) "no GraphQL errors before owners" []
    (error_messages before_json);
  let before = before_json |> member "data" |> member "keeperTurns" in
  Alcotest.(check string) "observerInstanceId echoes workspace scope instance"
    "inst-turns.7"
    (before |> member "observerInstanceId" |> to_string);
  Alcotest.(check int) "no global waitingErrors before owners" 0
    (List.length (before |> member "waitingErrors" |> to_list));
  let row0 =
    match before |> member "keepers" |> to_list with
    | [ row ] -> row
    | rows ->
        Alcotest.failf "reads_keeper must yield exactly 1 row, got %d"
          (List.length rows)
  in
  Alcotest.(check string) "only alpha visible" "alpha"
    (row0 |> member "keeperName" |> to_string);
  Alcotest.(check string) "uninstalled owner is KeeperTurnUnavailable"
    "KeeperTurnUnavailable"
    (row0 |> member "__typename" |> to_string);
  Alcotest.(check bool) "unavailable detail non-empty" true
    (String.length (row0 |> member "detail" |> to_string) > 0);
  Alcotest.(check string) "uninstalled owner waiting state WAITING" "WAITING"
    (row0 |> member "waiting" |> member "state" |> to_string);
  Alcotest.(check bool) "uninstalled owner waitingCount >= 1" true
    (row0 |> member "waiting" |> member "waitingCount" |> to_int >= 1);
  (* After owners are installed: rows resolve as KeeperTurnReady with live
     chatControlToken, idle turn = null, and waiting.state = IDLE. *)
  Eio.Switch.run @@ fun sw ->
  (match
     Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config
   with
   | Ok count -> Alcotest.(check int) "installed 2 owners" 2 count
   | Error err ->
       Alcotest.fail (Keeper_owner_registry.install_error_to_string err));
  let after_json = exec_ok ~config ~reads_keeper:(fun _ -> true) query in
  Alcotest.(check (list string)) "no GraphQL errors after owners" []
    (error_messages after_json);
  let after = after_json |> member "data" |> member "keeperTurns" in
  Alcotest.(check int) "no waitingErrors" 0
    (List.length (after |> member "waitingErrors" |> to_list));
  let after_rows = after |> member "keepers" |> to_list in
  Alcotest.(check (list string)) "sorted keeper names" [ "alpha"; "beta" ]
    (List.map (fun r -> r |> member "keeperName" |> to_string) after_rows);
  List.iter
    (fun r ->
      Alcotest.(check string) "ready typename" "KeeperTurnReady"
        (r |> member "__typename" |> to_string);
      Alcotest.(check bool) "chatControlToken non-empty" true
        (String.length (r |> member "chatControlToken" |> to_string) > 0);
      Alcotest.(check bool) "idle turn is null" true (r |> member "turn" = `Null);
      Alcotest.(check string) "waiting state IDLE" "IDLE"
        (r |> member "waiting" |> member "state" |> to_string);
      Alcotest.(check int) "waitingCount 0" 0
        (r |> member "waiting" |> member "waitingCount" |> to_int))
    after_rows;
  (* Fleet waiting read failure surfaces in waitingErrors while keeping rows
     with waiting = null. *)
  with_pending_confirm_read_result (Error "pending-confirm store offline")
  @@ fun () ->
  let degraded_json = exec_ok ~config ~reads_keeper:(fun _ -> true) query in
  Alcotest.(check (list string)) "no GraphQL errors on waitingErrors" []
    (error_messages degraded_json);
  let degraded = degraded_json |> member "data" |> member "keeperTurns" in
  let waiting_errors = degraded |> member "waitingErrors" |> to_list in
  Alcotest.(check bool) "waitingErrors reports pending confirm store failure"
    true
    (List.exists
       (fun e ->
         String.equal (e |> member "source" |> to_string) "read_error"
         && String.equal
              (e |> member "waitingOn" |> to_string)
              "operator_pending_confirm_store")
       waiting_errors);
  List.iter
    (fun r ->
      Alcotest.(check bool) "degraded row waiting is null" true
        (r |> member "waiting" = `Null))
    (degraded |> member "keepers" |> to_list)

let test_startup_wait_requires_opt_in () =
  with_workspace @@ fun ~base_path ~config ->
  let keeper_name = "alpha" in
  seed_persisted_keeper ~base_path ~config keeper_name;
  seed_persisted_keeper ~base_path ~config "beta";
  with_pending_confirm_read_result (Ok []) @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (Keeper_owner_registry.install_error_to_string e));
  let owner = match Keeper_owner_registry.get ~base_path ~keeper_name with
    | Ok owner -> owner
    | Error e -> Alcotest.fail (Keeper_owner_registry.lookup_error_to_string e)
  in
  let read () =
    exec_ok ~config ~reads_keeper:(fun _ -> true)
      {|{ keeperTurns { keepers { ... on KeeperTurnReady {
        keeperName
        turn { preview {
          activity
          preparation { phase state }
          original: preparation(includeAddonStartWait: false) { phase state }
          detailed: preparation(includeAddonStartWait: true) { phase state }
        } }
      } } } }|}
  in
  let inspect phase =
    let writer = Keeper_turn_preview.reset ~base_path ~keeper_name ~execution_scope:None
        ~turn_ref:None ~now:1. ~redaction:Keeper_secret_redaction.empty in
    Keeper_turn_preview.with_preparation ~writer:(Some writer) ~turn_ref:None ~phase read
  in
  let wait, context =
    match Keeper_owner.run_autonomous_turn owner (fun () ->
      let wait = inspect Addon_start_wait in
      wait, inspect Context_preparation) with
    | Ok (`Ran pair) -> pair
    | Ok (`Busy _ | `Interrupted) | Error _ -> Alcotest.fail "could not hold a turn"
  in
  let open Yojson.Safe.Util in
  let preview json =
    Alcotest.(check (list string)) "both selections are readable" [] (error_messages json);
    match json |> member "data" |> member "keeperTurns" |> member "keepers" |> to_list with
    | [a; b] ->
      Alcotest.(check string) "unrelated Keeper is still present" "beta"
        (b |> member "keeperName" |> to_string);
      a |> member "turn" |> member "preview"
    | _ -> Alcotest.fail "expected both Keepers"
  in
  let wait = preview wait in
  Alcotest.(check string) "current activity remains visible" "PREPARING"
    (wait |> member "activity" |> to_string);
  List.iter (fun key ->
    Alcotest.(check bool) "no new phase without opt-in" true (member key wait = `Null))
    ["preparation"; "original"];
  Alcotest.(check string) "opt-in gets the real phase" "ADDON_START_WAIT"
    (wait |> member "detailed" |> member "phase" |> to_string);
  Alcotest.(check string) "opt-in gets the real state" "ACTIVE"
    (wait |> member "detailed" |> member "state" |> to_string);
  let context = preview context in
  List.iter (fun key ->
    Alcotest.(check string) "ordinary phases reach both versions" "CONTEXT"
      (context |> member key |> member "phase" |> to_string))
    ["preparation"; "original"; "detailed"]

(* An operation whose roots are all Keeper queries is resolved, down to
   [activeTurn], on a pool domain, and the answer is the one the caller's domain
   gives. One more root of another kind keeps the whole operation on the
   caller. [activeTurn]'s resolver asks [reads_keeper] on the domain it runs on.
   The list asks too, for each row, and always reads on a pool domain. *)
let test_keeper_queries_execute_on_the_pool () =
  with_workspace_env @@ fun ~env ~base_path ~config ->
  seed_persisted_keeper ~base_path ~config "alpha";
  seed_persisted_keeper ~base_path ~config "beta";
  with_pending_confirm_read_result (Ok []) @@ fun () ->
  let roster = "keepers { members { name activeTurn { __typename } } }" in
  let run query =
    let asked = Atomic.make [] in
    let rec note question =
      let seen = Atomic.get asked in
      if not (Atomic.compare_and_set asked seen (question :: seen)) then note question
    in
    let json =
      exec_ok ~config ~reads_keeper:(fun keeper -> note (keeper, Domain.self ()); true)
        query
    in
    Alcotest.(check (list string)) "no GraphQL errors" [] (error_messages json);
    let keepers, domains = List.split (Atomic.get asked) in
    Alcotest.(check (list string)) "it asked who reads each Keeper" [ "alpha"; "beta" ]
      (List.sort_uniq String.compare keepers);
    Yojson.Safe.to_string json, domains
  in
  let caller = Domain.self () in
  let expected, _ = run ("{ " ^ roster ^ " }") in
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let answered, asked_on = run ("{ " ^ roster ^ " }") in
  Alcotest.(check string) "the pool gives the same answer" expected answered;
  Alcotest.(check bool) "no resolver ran on the caller's domain" false
    (List.mem caller asked_on);
  let _, asked_on =
    run ("{ " ^ roster ^ " node(id: \"invalid\") { __typename } }")
  in
  Alcotest.(check bool) "a root of another kind keeps the caller's domain" true
    (List.mem caller asked_on)

(* The other roots an operation executes on the pool for. One root of another
   kind keeps a whole operation on the caller, so the domain [reads_keeper]
   sees beside each root is the domain that root is resolved on. *)
let test_other_roots_execute_on_the_pool () =
  with_workspace_env @@ fun ~env ~base_path ~config ->
  seed_persisted_keeper ~base_path ~config "alpha";
  let claim = "The primary port is 8935" in
  let world_scope = "workspace" in
  let fact_id =
    match World_memory_types.scope_of_string world_scope with
    | Ok scope -> World_memory_types.fact_id_of_claim ~scope ~claim
    | Error detail -> Alcotest.fail detail
  in
  (match
     World_memory_facts.put ~base_path ~now:100. ~actor:"alpha" ~fact_id ~claim
       ~category:Keeper_memory_os_types.Fact ~facets:[ "ops" ] ~scope:world_scope
       ~provenance:
         (World_memory_types.Proposed_by { keeper_id = "alpha"; source_fact_ids = []; board_threads = [] })
       ~lifecycle:World_memory_types.Canonical
   with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (World_memory_db.error_to_string error));
  with_pending_confirm_read_result (Ok []) @@ fun () ->
  Fun.protect ~finally:Lane_addon_runtime.For_testing.reset @@ fun () ->
  let roots =
    [ "patchbay { patches { id revision authority { __typename editable } } templates { templateId } }"
    ; "laneAddons { __typename ... on LaneAddonsSnapshot { instances { instanceId } rows { rowId } } }"
    ; "scheduledAutomation { __typename ... on ScheduledAutomationPage { requestCount } }"
    ; "worldMemory { state claims { claimId claim facets supportingKeepers } writers { errorCount } }"
    ; "runtimeResolved { runtimes { runtimeId credentialState } lanes { laneId runtimeIds } exactLanes { __typename } assignments { keeper resolved { __typename } } }"
    ; "keeperMemoryHealthFleet { keeperName ageBins factsByHour { facts } alerts { code } }"
    ; "keeperMemoryHealth(keeper: \"alpha\") { keeperName ageBins factsByHour { facts } alerts { code } }"
    ]
  in
  let answers () =
    List.map
      (fun root ->
        let asked_on = Atomic.make None in
        let json =
          exec_ok ~config
            ~reads_keeper:(fun _ -> Atomic.set asked_on (Some (Domain.self ())); true)
            ("{ " ^ root ^ " keepers { members { name activeTurn { __typename } } } }")
        in
        Alcotest.(check (list string)) "no GraphQL errors" [] (error_messages json);
        Yojson.Safe.to_string json, Atomic.get asked_on)
      roots
  in
  let expected = List.map fst (answers ()) in
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let answered = answers () in
  Alcotest.(check (list string)) "the pool gives the same answers" expected
    (List.map fst answered);
  let caller = Domain.self () in
  List.iter2
    (fun root (_, asked_on) ->
      match asked_on with
      | None -> Alcotest.failf "no Keeper's turn was asked for beside %s" root
      | Some domain ->
        Alcotest.(check bool) ("resolved off the caller's domain: " ^ root) true
          (domain <> caller))
    roots answered

let pool_jobs name =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane ->
    lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.equal name (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

let graphql_pool_jobs () = pool_jobs "Graphql_api.execute"

(* [modelsMetrics] may wait for a read that other callers share, so the
   request's own fiber makes it, once, and the pool job renders what it
   answered. A pool job that waited there would keep its worker from other
   reads. *)
let test_models_metrics_are_read_before_the_pool_job () =
  with_workspace_env @@ fun ~env ~base_path:_ ~config ->
  let aggregate window_minutes : Model_inference_metrics.aggregate =
    { window_minutes
    ; bucket_minutes = 0
    ; models = []
    ; total_entries = 4
    ; total_error_entries = 1
    ; latency_buckets = []
    ; cost_read =
        Ok { malformed_rows = 0; schema_violation_rows = 0; identity_conflict_rows = 0 }
    }
  in
  let refusal = "the window is out of bounds" in
  let run ?variables_json query =
    let read_on = Atomic.make [] in
    let rec note read =
      let seen = Atomic.get read_on in
      if not (Atomic.compare_and_set read_on seen (read :: seen)) then note read
    in
    let models_metrics ~window_minutes ~bucket_minutes:_ =
      note (window_minutes, Domain.self ());
      if window_minutes > 60 then Error refusal else Ok (aggregate window_minutes)
    in
    let jobs = graphql_pool_jobs () in
    let json = exec_ok ~config ~models_metrics ?variables_json query in
    json, List.sort compare (Atomic.get read_on), graphql_pool_jobs () - jobs
  in
  let read_by_caller label windows read_on =
    Alcotest.(check (list int)) (label ^ ": each window is read once") windows
      (List.map fst read_on);
    Alcotest.(check bool) (label ^ ": on the caller's domain") true
      (List.for_all (fun (_, domain) -> domain = Domain.self ()) read_on)
  in
  let selection = "{ windowMinutes totalEntries }" in
  let one = "{ modelsMetrics(windowMinutes: 60) " ^ selection ^ " }" in
  let without_a_pool, read_on, _ = run one in
  read_by_caller "without a pool" [ 60 ] read_on;
  let expected = Yojson.Safe.to_string without_a_pool in
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let answered, read_on, jobs = run one in
  Alcotest.(check string) "the pool gives the same answer" expected
    (Yojson.Safe.to_string answered);
  read_by_caller "with a pool" [ 60 ] read_on;
  Alcotest.(check int) "one pool job renders the answer" 1 jobs;
  let both, read_on, jobs =
    run
      ("{ hour: modelsMetrics(windowMinutes: 60) " ^ selection
       ^ " half: modelsMetrics(windowMinutes: 30) " ^ selection ^ " }")
  in
  Alcotest.(check (list string)) "two windows, no error" [] (error_messages both);
  read_by_caller "two windows" [ 30; 60 ] read_on;
  Alcotest.(check int) "two windows are one pool job" 1 jobs;
  (* The document that reads first keeps the operation's variables and
     directives, and another pool root beside it is left to the job. *)
  let chosen, read_on, jobs =
    run
      ~variables_json:(`Assoc [ ("window", `Int 60); ("skipped", `Bool true) ])
      ("query Chosen($window: Int!, $skipped: Boolean!) {"
       ^ " modelsMetrics(windowMinutes: $window) " ^ selection
       ^ " half: modelsMetrics(windowMinutes: 30) @skip(if: $skipped) " ^ selection
       ^ " keepers { members { name } } }")
  in
  Alcotest.(check (list string)) "variables and a directive, no error" []
    (error_messages chosen);
  let data = Yojson.Safe.Util.member "data" in
  Alcotest.(check string) "the variable's window is answered"
    (Yojson.Safe.to_string (without_a_pool |> data |> Yojson.Safe.Util.member "modelsMetrics"))
    (Yojson.Safe.to_string (chosen |> data |> Yojson.Safe.Util.member "modelsMetrics"));
  read_by_caller "a skipped window is not read" [ 60 ] read_on;
  Alcotest.(check int) "both roots are one pool job" 1 jobs;
  (* A draft is drawn for its reader, so its root asks whether they may save
     it. The job still renders what the caller read. *)
  let drafted, read_on, jobs =
    run
      ~variables_json:(`Assoc [ ("toml", `String "[patch]\nname = \"Draft\"\n") ])
      ("query Drafted($toml: String!) {"
       ^ " patchbayDraft(patchId: \"draft\", toml: $toml) { __typename }"
       ^ " modelsMetrics(windowMinutes: 60) " ^ selection ^ " }")
  in
  Alcotest.(check (list string)) "a draft before the metrics, no error" []
    (error_messages drafted);
  read_by_caller "a draft before the metrics" [ 60 ] read_on;
  Alcotest.(check int) "the draft and the metrics are one pool job" 1 jobs;
  let refused, read_on, jobs =
    run ("{ modelsMetrics(windowMinutes: 90) " ^ selection ^ " }")
  in
  Alcotest.(check (list string)) "the read's refusal is the answer's error" [ refusal ]
    (error_messages refused);
  read_by_caller "a refused window" [ 90 ] read_on;
  Alcotest.(check int) "a refusal is rendered by the pool job" 1 jobs;
  let spread, read_on, jobs =
    run
      ("{ ...Metrics } fragment Metrics on Query { modelsMetrics(windowMinutes: 60) "
       ^ selection ^ " }")
  in
  Alcotest.(check string) "a fragment gives the same answer" expected
    (Yojson.Safe.to_string spread);
  read_by_caller "a fragment" [ 60 ] read_on;
  Alcotest.(check int) "a root in a fragment stays with the caller" 0 jobs

(* The first read of a Keeper's Memory health parses its stores. The request's
   own fiber has that done for the whole fleet, once, and the job that answers
   takes the rows from there. *)
let test_memory_health_is_read_before_the_pool_job () =
  with_workspace_env @@ fun ~env ~base_path ~config ->
  seed_persisted_keeper ~base_path ~config "alpha";
  let answer () =
    let json =
      exec_ok ~config ~reads_keeper:(fun _ -> true)
        "{ first: keeperMemoryHealthFleet { keeperName facts } \
         second: keeperMemoryHealthFleet { keeperName alerts { code } } }"
    in
    Alcotest.(check (list string)) "no GraphQL errors" [] (error_messages json);
    Yojson.Safe.to_string json
  in
  let expected = answer () in
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let reads = pool_jobs "Graphql_api.keeper_memory_health" in
  let answers = graphql_pool_jobs () in
  Alcotest.(check string) "a worker gives the same answer" expected (answer ());
  Alcotest.(check int) "the fleet is read once" 1
    (pool_jobs "Graphql_api.keeper_memory_health" - reads);
  Alcotest.(check int) "one job makes the answer" 1 (graphql_pool_jobs () - answers)

let test_keeper_context_observation_measured_estimated_and_missing () =
  with_workspace @@ fun ~base_path ~config ->
  let seed_with_trace name =
    seed_declaration ~base_path name;
    let meta =
      ok_or_fail ("meta fixture " ^ name)
        (Masc_test_deps.meta_of_json_fixture (`Assoc [ ("name", `String name) ]))
    in
    ok_or_fail ("replace_snapshot " ^ name)
      (Keeper_meta_store.replace_snapshot config meta);
    Keeper_id.Trace_id.to_string meta.runtime.trace_id
  in
  let alpha_trace = seed_with_trace "alpha" in
  let beta_trace = seed_with_trace "beta" in
  let _gamma_trace = seed_with_trace "gamma" in
  let record_ts = 1_781_200_000.0 in
  let append_turn ~keeper ~trace_id ~absolute_turn ~input_provenance =
    let record : Turn_record.t =
      { request_observations = []
      ; execution_ids = []
      ; keeper
      ; agent_name = keeper ^ "-agent"
      ; turn_kind = Turn_record.Direct
      ; trace_id
      ; absolute_turn
      ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn
      ; blocks =
          [ { Turn_record.block = Prompt_block_id.Keeper_instructions
            ; bytes = 4
            ; digest = String.make 64 'a'
            }
          ]
      ; input_components =
          Some [ { component = Turn_record.Tool_schemas; bytes = 8192 } ]
      ; tool_surface_ref = None
      ; runtime_profile = "test_provider.test_model"
      ; selected_model = Some "test-model"
      ; finish_reason = Some "completed"
      ; context_window = Some 200_000
      ; provider_context_window = None
      ; price_input_per_million = None
      ; price_output_per_million = None
      ; request_latency_ms = Some 500
      ; ttfrc_ms = None
      ; request_wire_observation =
          Some { runtime_profile = "test_provider.test_model"; body_bytes = 4096 }
      ; model_input_window = None
      ; response_observed_model_input = None
      ; refused_model_input = None
      ; raw_trace_run_ref = None
      ; sampling =
          { temperature = None
          ; top_p = None
          ; max_tokens = None
          ; enable_thinking = Some true
          }
      ; usage =
          { input_tokens = Some 40_000
          ; output_tokens = Some 412
          ; cache_creation_input_tokens = None
          ; cache_read_input_tokens = Some 15_000
          ; scope = Runtime_usage_scope.Per_request
          ; input_provenance
          }
      ; turn_output_tokens = None
      ; causal_origin = None
      ; ts = record_ts
      }
    in
    Dated_jsonl.append
      (Keeper_types_support.keeper_turn_record_store config keeper)
      (Turn_record.to_json record)
  in
  append_turn ~keeper:"alpha" ~trace_id:alpha_trace ~absolute_turn:7
    ~input_provenance:(Some Turn_input_provenance.Measured_request);
  append_turn ~keeper:"beta" ~trace_id:beta_trace ~absolute_turn:3
    ~input_provenance:(Some Turn_input_provenance.Context_estimate);
  let open Yojson.Safe.Util in
  let query =
    {|{
        keepers(fresh: true) {
          members { name observation {
            __typename
            ... on KeeperRosterReady {
              context {
                contextRatio
                contextTokens
                contextMax
                provenance
                estimatedContextRatio
                metricsUnavailableReason
                observedAt
                absoluteTurn
              }
            }
          } }
        }
      }|}
  in
  let resp = exec_ok ~config query in
  Alcotest.(check (list string)) "no GraphQL errors" [] (error_messages resp);
  let page = resp |> member "data" |> member "keepers" in
  let context_of name =
    let row = find_member name page |> member "observation" in
    Alcotest.(check string) (name ^ " typename") "KeeperRosterReady"
      (row |> member "__typename" |> to_string);
    row |> member "context"
  in
  let alpha = context_of "alpha" in
  Alcotest.(check string) "alpha provenance MEASURED" "MEASURED"
    (alpha |> member "provenance" |> to_string);
  Alcotest.(check (option (float 1e-9))) "alpha contextRatio" (Some 0.2)
    (alpha |> member "contextRatio" |> to_float_option);
  Alcotest.(check (option int)) "alpha contextTokens" (Some 40_000)
    (alpha |> member "contextTokens" |> to_int_option);
  Alcotest.(check (option int)) "alpha contextMax" (Some 200_000)
    (alpha |> member "contextMax" |> to_int_option);
  Alcotest.(check (option string)) "alpha metricsUnavailableReason null" None
    (alpha |> member "metricsUnavailableReason" |> to_string_option);
  Alcotest.(check (option string)) "alpha observedAt matches RFC3339 record_ts"
    (Some (Masc_domain.iso8601_of_unix_seconds record_ts))
    (alpha |> member "observedAt" |> to_string_option);
  Alcotest.(check (option int)) "alpha absoluteTurn = 7" (Some 7)
    (alpha |> member "absoluteTurn" |> to_int_option);
  let beta = context_of "beta" in
  Alcotest.(check string) "beta provenance ESTIMATED" "ESTIMATED"
    (beta |> member "provenance" |> to_string);
  Alcotest.(check (option (float 1e-9))) "beta estimatedContextRatio" (Some 0.2)
    (beta |> member "estimatedContextRatio" |> to_float_option);
  Alcotest.(check (option string)) "beta metricsUnavailableReason"
    (Some "context_input_estimate")
    (beta |> member "metricsUnavailableReason" |> to_string_option);
  Alcotest.(check (option string)) "beta observedAt null" None
    (beta |> member "observedAt" |> to_string_option);
  Alcotest.(check (option int)) "beta absoluteTurn null" None
    (beta |> member "absoluteTurn" |> to_int_option);
  let gamma = context_of "gamma" in
  Alcotest.(check string) "gamma provenance UNAVAILABLE" "UNAVAILABLE"
    (gamma |> member "provenance" |> to_string);
  Alcotest.(check (option string)) "gamma metricsUnavailableReason"
    (Some "context_measurement_missing")
    (gamma |> member "metricsUnavailableReason" |> to_string_option);
  Alcotest.(check (option string)) "gamma observedAt null" None
    (gamma |> member "observedAt" |> to_string_option);
  Alcotest.(check (option int)) "gamma absoluteTurn null" None
    (gamma |> member "absoluteTurn" |> to_int_option)

(* --- Edges to a Keeper: Task holders and Goal.linkedKeepers ---------------- *)

let keeper_global_id name =
  match Keeper_id.Keeper_name.of_string name with
  | Ok name -> Graphql_node_ref.encode (Graphql_node_ref.Keeper name)
  | Error reason -> Alcotest.fail reason

(* One Goal whose Tasks are held by two Keepers, a caller with a Keeper-shaped
   name that is no Keeper, and a caller whose name no Keeper can have. *)
let seed_held_tasks ~base_path ~config =
  List.iter (seed_persisted_keeper ~base_path ~config) [ "alpha"; "beta"; "idle" ];
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "condition" (Goal_measure.make_label "Holders resolve"))
  in
  (match
     Goal_store.upsert_goal_with_events config
       ~actor:(Goal_event_row.Person "tester") ~id:"goal-held" ~title:"Held Goal"
       ~measure ~procedure:"Hold tasks" ~priority:1 ()
   with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Goal_store.write_error_to_string error));
  let at = "2026-01-01T00:00:00Z" in
  let task id task_status : Masc_domain.task =
    { id
    ; title = id
    ; description = ""
    ; task_status
    ; priority = 2
    ; files = []
    ; created_at = at
    ; created_by = None
    ; predecessor_task_id = None
    ; contract = None
    ; execution_links = Masc_domain.no_execution_links
    ; handoff_context = None
    ; cycle_count = 0
    ; released_rejection_verification_id = None
    ; flaw_rejections = []
    }
  in
  let tasks =
    [ task "claimed" (Masc_domain.Claimed { assignee = "alpha"; claimed_at = at })
    ; task "in-progress"
        (Masc_domain.InProgress { assignee = "alpha"; started_at = at })
    ; task "awaiting"
        (Masc_domain.AwaitingVerification
           { assignee = "beta"
           ; started_at = at
           ; submitted_at = at
           ; verification_id = "vr-held"
           })
    ; task "done"
        (Masc_domain.Done { assignee = "visitor"; completed_at = at; notes = None })
    ; task "odd-name"
        (Masc_domain.Claimed { assignee = "Some Visitor"; claimed_at = at })
    ]
  in
  let backlog = Workspace_backlog.read_backlog config in
  Workspace_backlog.write_backlog config { backlog with tasks };
  Masc_test_deps.write_goal_links config
    [ "goal-held", List.map (fun (task : Masc_domain.task) -> task.id) tasks ]

let held_tasks_query ~keeper_fields =
  Printf.sprintf
    {|{ goals { ... on GoalsSnapshot { goals {
          linkedKeeperNames
          linkedKeepers { %s }
          tasks { taskId lifecycle {
            ... on TaskClaimed { assignee { %s } assigneeName }
            ... on TaskInProgress { assignee { %s } assigneeName }
            ... on TaskAwaitingVerification { assignee { %s } assigneeName }
            ... on TaskDone { assignee { %s } assigneeName }
          } } } } } }|}
    keeper_fields keeper_fields keeper_fields keeper_fields keeper_fields

(* taskId, assigneeName and the assignee edge, by taskId. *)
let holders goal =
  let open Yojson.Safe.Util in
  goal |> member "tasks" |> to_list
  |> List.map (fun task ->
       let lifecycle = member "lifecycle" task in
       ( task |> member "taskId" |> to_string
       , lifecycle |> member "assigneeName" |> to_string
       , member "assignee" lifecycle ))
  |> List.sort (fun (left, _, _) (right, _, _) -> String.compare left right)

let the_goal json =
  match
    Yojson.Safe.Util.(
      json |> member "data" |> member "goals" |> member "goals" |> to_list)
  with
  | [ goal ] -> goal
  | goals -> Alcotest.failf "expected one Goal, got %d" (List.length goals)

(* Every edge of one request goes through one reader, and its Keepers read the
   turn census once, however many Tasks name a Keeper. *)
let test_holder_edges_answer_keepers () =
  with_workspace @@ fun ~base_path ~config ->
  seed_held_tasks ~base_path ~config;
  with_pending_confirm_read_result (Ok []) @@ fun () ->
  let open Yojson.Safe.Util in
  let readers = ref 0 in
  let censuses = ref 0 in
  let json =
    Graphql_response_cache.For_testing.with_memo_load_observer
      (fun label -> if String.equal label "keeper_reader" then incr readers)
      (fun () ->
        exec_ok ~config ~reads_keeper:(fun _ -> true)
          ~keeper_turn_census:(fun ~caller config ->
            incr censuses;
            Server_keeper_waiting_inventory.keeper_turns_by_name ~caller config)
          (held_tasks_query ~keeper_fields:"id name activeTurn { __typename }"))
  in
  Alcotest.(check (list string)) "no errors" [] (error_messages json);
  let goal = the_goal json in
  let name_of keeper = keeper |> member "name" |> to_string_option in
  Alcotest.(check (list (triple string string (option string))))
    "a holder is its Keeper, and null when no Keeper has the name"
    [ ("awaiting", "beta", Some "beta")
    ; ("claimed", "alpha", Some "alpha")
    ; ("done", "visitor", None)
    ; ("in-progress", "alpha", Some "alpha")
    ; ("odd-name", "Some Visitor", None)
    ]
    (List.map
       (fun (task_id, holder, keeper) ->
         (task_id, holder, if keeper = `Null then None else name_of keeper))
       (holders goal));
  let linked = goal |> member "linkedKeepers" |> to_list in
  Alcotest.(check (list string)) "linkedKeepers are linkedKeeperNames, in order"
    (goal |> member "linkedKeeperNames" |> to_list |> List.map to_string)
    (List.map (fun keeper -> keeper |> member "name" |> to_string) linked);
  Alcotest.(check (list string)) "an edge gives the id node(id:) reads"
    [ keeper_global_id "alpha"; keeper_global_id "beta" ]
    (List.map (fun keeper -> keeper |> member "id" |> to_string) linked);
  Alcotest.(check int) "every edge shares one reader" 1 !readers;
  Alcotest.(check int) "the turn census is read once" 1 !censuses

(* A Goals or Tasks screen asks for every row and its holders, and a page that
   is open asks for the Shell and the disk every few seconds. The whole answer
   is built in one run of the fiber that executes it. *)
let test_screens_execute_on_the_pool () =
  with_workspace_env @@ fun ~env ~base_path ~config ->
  seed_held_tasks ~base_path ~config;
  with_pending_confirm_read_result (Ok []) @@ fun () ->
  let queries =
    [ held_tasks_query ~keeper_fields:"id name activeTurn { __typename }"
    ; {|{ tasks { ... on TasksSnapshot {
          backlog { claimed done }
          currentTasks {
            taskId goalId goal { title }
            unansweredRejection { delivery }
            verificationRuns { totalCount }
            lifecycle { ... on TaskClaimed { assignee { name } assigneeName } }
          } } } }|}
    ; {|{ dashboardShell { status { project } counts { tasks keepers } }
          hostDisk { status }
          planning { ... on PlanningSnapshot { taskBacklog { claimed done } goals { title } } }
          keeperGroups { ... on KeeperGroupsSnapshot { configuredKeeperNames } }
          verificationRocq { status }
          mcpClients { clients { name keeper { name } } }
          keeperToolApprovals { approvalId }
          keeperToolApprovalModes { defaultMode } }|}
    ; {|{ prompts { heldBack { key } }
          gateConnectors { connectorId }
          taskLoop(window: WEEK) { __typename }
          keeperEfficiency { month }
          keeperGatewaySpend(days: 1) { daysWithRows }
          presets { presets { name } }
          preset(name: "none") { __typename }
          publishedArtifactChecks { __typename } }|}
    ]
  in
  let answers () =
    List.map
      (fun query ->
        let jobs = graphql_pool_jobs () in
        let json = exec_ok ~config ~reads_keeper:(fun _ -> true) query in
        Alcotest.(check (list string)) "no GraphQL errors" [] (error_messages json);
        Yojson.Safe.to_string json, graphql_pool_jobs () - jobs)
      queries
  in
  let expected = List.map fst (answers ()) in
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  Alcotest.(check (list (pair string int)))
    "one pool job gives each the same answer"
    (List.map (fun answer -> answer, 1) expected)
    (answers ())

(* A fleet read may start a probe on the server's switch, which belongs to the
   request's domain, and a cost read waits for one that other callers share. The
   request makes both there, once, and the pool job builds the answer from them. *)
let test_the_fleet_and_the_costs_are_read_before_the_pool_job () =
  with_workspace_env @@ fun ~env ~base_path:_ ~config ->
  let read_on = Atomic.make [] in
  let rec note read =
    let seen = Atomic.get read_on in
    if not (Atomic.compare_and_set read_on seen (read :: seen)) then note read
  in
  let keeper_costs ~window_minutes =
    note ("costs", Domain.self ());
    Ok { Keeper_cost_view.keepers = []; window_minutes; generated_at = 100. }
  in
  Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some
       (fun ~base_path:_ ->
         note ("fleet", Domain.self ());
         Graphql_sandboxes.Server_unavailable "probe store down"))
  @@ fun () ->
  let run () =
    Atomic.set read_on [];
    let jobs = graphql_pool_jobs () in
    let json =
      exec_ok ~config ~keeper_costs
        {|{ sandboxes { __typename ... on SandboxFleetUnavailable { message } }
            again: sandboxes { __typename }
            keeperCosts(windowMinutes: 60) { windowMinutes keepers { keeperName } } }|}
    in
    Alcotest.(check (list string)) "no GraphQL errors" [] (error_messages json);
    let read_on = List.sort compare (Atomic.get read_on) in
    Alcotest.(check (list string)) "each is read once" [ "costs"; "fleet" ]
      (List.map fst read_on);
    Alcotest.(check bool) "on the caller's domain" true
      (List.for_all (fun (_, domain) -> domain = Domain.self ()) read_on);
    Yojson.Safe.to_string json, graphql_pool_jobs () - jobs
  in
  let expected, _ = run () in
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  Alcotest.(check (pair string int)) "one pool job gives the same answer"
    (expected, 1) (run ())

let narrowed_caller ~role permissions =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role
  ; narrowing =
      Auth.Narrowed_by
        { permission_set_id =
            id_or_fail "permission set"
              (Authz_types.Permission_set_id.of_string "ps-holder-edges")
        ; name = "read-state"
        ; permissions = Authz_permission_set_event.Permissions.of_list permissions
        }
  }

let read_state_only_caller () =
  narrowed_caller ~role:Masc_domain.Worker [ Masc_domain.CanReadState ]

let error_codes json =
  Yojson.Safe.Util.(
    json |> member "errors" |> to_list
    |> List.map (fun error ->
         error |> member "extensions" |> member "code" |> to_string)
    |> List.sort_uniq String.compare)

(* The edges ask what [Query.keepers] asks, so a person who may only read state
   reads the Keeper that a row names. They fail as it fails: the Task and the
   holder's name are still answered. *)
let test_holder_edges_answer_a_reader_and_fail_as_the_roster_does () =
  with_workspace @@ fun ~base_path ~config ->
  seed_held_tasks ~base_path ~config;
  let query =
    {|{ goals { ... on GoalsSnapshot { goals { tasks { taskId lifecycle {
          ... on TaskInProgress { assignee { name } assigneeName }
        } } } } } }|}
  in
  let in_progress json =
    let open Yojson.Safe.Util in
    the_goal json |> member "tasks" |> to_list
    |> List.find (fun task -> member "taskId" task = `String "in-progress")
    |> member "lifecycle"
  in
  let check_named_without_keeper label code json =
    Alcotest.(check (list string)) (label ^ ": error code") [ code ]
      (error_codes json);
    let lifecycle = in_progress json in
    Alcotest.(check bool) (label ^ ": no Keeper") true
      (Yojson.Safe.Util.member "assignee" lifecycle = `Null);
    Alcotest.(check bool) (label ^ ": the name stays") true
      (Yojson.Safe.Util.member "assigneeName" lifecycle = `String "alpha")
  in
  let linked_query =
    {|{ tasks { __typename }
        goals { ... on GoalsSnapshot { goals { id linkedKeeperNames linkedKeepers { name }
          linkedTaskSummary { __typename ... on GoalLinkedTasksCounted { keeperNames } }
        } } } }|}
  in
  let check_no_linked_keepers label code names json =
    let open Yojson.Safe.Util in
    Alcotest.(check (list string)) (label ^ ": linkedKeepers error code") [ code ]
      (error_codes json);
    let goal = the_goal json in
    Alcotest.(check string) (label ^ ": goal stays")
      (Graphql_node_ref.encode (Graphql_node_ref.Goal "goal-held"))
      (goal |> member "id" |> to_string);
    Alcotest.(check (list string)) (label ^ ": names from the goal projection") names
      (goal |> member "linkedKeeperNames" |> to_list |> List.map to_string);
    let summary = member "linkedTaskSummary" goal in
    Alcotest.(check string) (label ^ ": the Tasks are still counted") "GoalLinkedTasksCounted"
      (member "__typename" summary |> to_string);
    Alcotest.(check bool) (label ^ ": the summary does not claim there are no Keepers") true
      (List.assoc_opt "keeperNames" (to_assoc summary) = Some `Null);
    Alcotest.(check bool) (label ^ ": the edge is null") true
      (member "linkedKeepers" goal = `Null);
    Alcotest.(check string) (label ^ ": independent tasks query stays") "TasksSnapshot"
      (json |> member "data" |> member "tasks" |> member "__typename" |> to_string)
  in
  let read_only_person query =
    let json = exec_ok ~config ~caller:(read_state_only_caller ()) query in
    Alcotest.(check (list string)) "a read-only person gets no error" []
      (error_messages json);
    json
  in
  let name keeper = Yojson.Safe.Util.(keeper |> member "name" |> to_string) in
  Alcotest.(check string) "a read-only person reads who holds the Task" "alpha"
    (name (Yojson.Safe.Util.member "assignee" (in_progress (read_only_person query))));
  Alcotest.(check (list string)) "a read-only person reads the linked Keepers"
    [ "alpha"; "beta" ]
    (the_goal (read_only_person linked_query)
     |> Yojson.Safe.Util.member "linkedKeepers"
     |> Yojson.Safe.Util.to_list
     |> List.map name);
  let path = Workspace.keepers_runtime_dir config in
  let saved = path ^ ".fixture-retained" in
  Unix.rename path saved;
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists path then Sys.remove path;
      Unix.rename saved path)
    (fun () ->
      Out_channel.with_open_bin path (fun out ->
        output_string out "not a directory");
      check_named_without_keeper "an unreadable roster" "KEEPER_ROSTER_UNAVAILABLE"
        (exec_ok ~config query);
      check_no_linked_keepers "an unreadable roster" "KEEPER_ROSTER_UNAVAILABLE" []
        (exec_ok ~config linked_query))

(* --- Edges to a Keeper: approvals, questions, clients and the Gate -------- *)

module Gate_audit = Keeper_approval.Audit
module Gate_rules_types = Keeper_approval_queue_rules_types

(* The Keeper the roster lists, and a name it does not list. *)
let edge_names = [ "alpha"; "visitor" ]

(* Opens one tool approval for each name and runs [body] while they wait. *)
let with_open_tool_approvals ~clock ~base_path body =
  let registry = Keeper_tool_approval_registry.shared () in
  let approval_id name = "edge-" ^ name in
  let wait name () =
    ignore
      (Keeper_tool_approval_registry.await registry ~clock ~base_path
         ~on_registered:Fun.id ~keeper_name:name ~tool_call_id:(approval_id name)
         ~approval_id:(approval_id name) ~tool_name:"Execute" ~args:"{}"
         ~question:"Run Execute?" ~because:"" ~timeout_sec:30.0
        : Keeper_tool_approval_registry.outcome)
  in
  let settle_all () =
    List.iter
      (fun name ->
        ignore
          (Keeper_tool_approval_registry.settle registry ~keeper_name:name
             ~tool_call_id:(approval_id name) ~approval_id:(approval_id name)
             Keeper_tool_approval_registry.Approve
            : bool))
      edge_names
  in
  let drive () =
    let rec until_listed attempts =
      if
        attempts > 0
        && List.length (Keeper_tool_approval_registry.pending ~base_path registry)
           < List.length edge_names
      then begin
        Eio.Time.sleep clock 0.005;
        until_listed (attempts - 1)
      end
    in
    until_listed 200;
    Fun.protect ~finally:settle_all body
  in
  Eio.Fiber.all (drive :: List.map wait edge_names)

let with_gate_state f =
  let reset () =
    Keeper_approval_queue.For_testing.reset_runtime_state ();
    Gate_audit.For_testing.reset_store ()
  in
  reset ();
  Fun.protect ~finally:reset f

let seed_question ~base_path name =
  let question =
    match
      Keeper_ask.question ~question_id:"q1" ~header:"Go" ~prompt:"Go on?"
        ~choices:[] ~mode:Keeper_ask.Single
        ~free_text:(Keeper_ask.Free_text_allowed { hint = None })
    with
    | Ok question -> question
    | Error error -> Alcotest.fail (Keeper_ask.invalid_question_to_string error)
  in
  match
    Keeper_ask.ask ~ask_id:("ask-" ^ name) ~keeper_name:name
      ~questions:[ question ]
      ~continuation:
        (ok_or_fail "continuation"
           (Keeper_continuation_channel.dashboard ~thread_id:"thread-edge"))
      ~asked_at:1000.0 ()
  with
  | Error error -> Alcotest.fail (Keeper_ask.invalid_ask_to_string error)
  | Ok ask -> ok_or_fail "record_ask" (Keeper_ask_store.record_ask ~base_path ask)

let seed_client ~config name =
  let agent : Masc_domain.agent =
    { id = None
    ; name = "client-" ^ name
    ; agent_type = "mcp"
    ; status = Masc_domain.Busy
    ; capabilities = []
    ; current_task = None
    ; session_bound_at = "2026-12-07T09:00:00Z"
    ; last_seen = "2026-12-07T09:05:00Z"
    ; meta =
        Some
          { session_id = "sess-" ^ name
          ; agent_type = "mcp"
          ; pid = None
          ; hostname = None
          ; tty = None
          ; parent_task = None
          ; keeper_name = Some name
          ; keeper_id = None
          }
    }
  in
  (* Through the workspace: this fixture's backend keeps agents in memory. *)
  ok_or_fail "write client"
    (Workspace.write_json_result config
       (Filename.concat (Workspace.agents_dir config) (agent.name ^ ".json"))
       (Masc_domain.agent_to_yojson agent))

(* A pending approval that continues at the same Keeper, a decided approval and
   an always-allowed rule. *)
let seed_gate ~base_path ~resolution_sequence name =
  let operation_id =
    ok_or_fail "operation" (Keeper_operation_id.of_string ("op-" ^ name))
  in
  let turn_ref =
    match Ids.Turn_ref.of_string "trace-edge#5" with
    | Some turn_ref -> turn_ref
    | None -> Alcotest.fail "invalid turn_ref fixture"
  in
  (match
     Keeper_approval_queue.submit_pending ~keeper_name:name ~tool_name:"deploy"
       ~input:(`Assoc [ ("target", `String name) ])
       ~call_summary:None ~base_path ~turn_id:5
       ~origin:(Keeper_approval_origin.direct_operation ~operation_id ~turn_ref)
       ~continuation_channel:
         (ok_or_fail "keeper channel"
            (Keeper_continuation_channel.keeper ~keeper_name:name))
       ()
   with
   | Ok _ -> ()
   | Error error ->
       Alcotest.fail (Keeper_approval_queue_result.storage_error_to_string error));
  (match
     Keeper_approval_queue_rules.upsert_rule ~base_path ~keeper_name:name
       ~tool_name:"deploy"
       ~input:(`Assoc [ ("target", `String name) ])
       ~created_by:"operator" ~source_approval_id:("ap-" ^ name)
       ~resolution_sequence ~expires_at:None ()
   with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Gate_rules_types.rule_store_error_to_string error));
  ignore
    (Gate_audit.record_resolved ~base_path
       ~attempt:Gate_audit.First_resolved_append
       ~resolved_at:(Unix.gettimeofday () -. 10.0)
       ~id:("ap-" ^ name) ~keeper_name:name ~tool_name:"deploy" ~turn_id:5
       ~task_id:"task-edge" ~goal_id:"goal-edge" ~actor:"operator"
       ~decision_source:Gate_rules_types.Human_operator
       ~decision:Gate_rules_types.Decision.Approve
       ~summary_status:Gate_rules_types.Summary_not_requested
       ~exact_attempt:Gate_rules_types.Exact_unbound ~extra_fields:[] ()
      : Gate_audit.resolved_receipt)

let named_edges_query =
  let edge = "keeperName keeper { id name }" in
  Printf.sprintf
    {|{ keeperToolApprovals { %s }
        keeperAsks { ... on KeeperAsksList { asks { %s } } }
        mcpClients { clients { %s } }
        dashboardGate {
          approvalQueue { ... on DashboardGateApprovalQueueReady { items { %s } } }
          approvalRules { ... on DashboardGateApprovalRulesReady { rules { %s } } }
          recentResolved { ... on DashboardGateRecentResolvedReady { items { %s } } }
        } }|}
    edge edge edge edge edge edge

(* Every place of [named_edges_query], as (keeperName, keeper) by name. *)
let named_edges json =
  let open Yojson.Safe.Util in
  let data = member "data" json in
  let gate = member "dashboardGate" data in
  let queue = gate |> member "approvalQueue" |> member "items" |> to_list in
  List.map
    (fun (place, rows) ->
      ( place
      , rows
        |> List.map (fun row -> (row |> member "keeperName" |> to_string, member "keeper" row))
        |> List.sort (fun (left, _) (right, _) -> String.compare left right) ))
    [ ("KeeperToolApproval", data |> member "keeperToolApprovals" |> to_list)
    ; ("KeeperAsk", data |> member "keeperAsks" |> member "asks" |> to_list)
    ; ("McpClient", data |> member "mcpClients" |> member "clients" |> to_list)
    ; ("DashboardGatePendingApproval", queue)
    ; ( "DashboardGateApprovalRule"
      , gate |> member "approvalRules" |> member "rules" |> to_list )
    ; ( "DashboardGateResolvedApproval"
      , gate |> member "recentResolved" |> member "items" |> to_list )
    ]

(* A row that names a Keeper points at it, and reading the row is enough to
   read the Keeper: the caller here may read state, and is an admin because the
   approval rows are an admin's to read whole. A name the roster does not list
   is null without an error. *)
let test_named_keeper_edges () =
  with_workspace_clock @@ fun ~clock ~base_path ~config ->
  with_gate_state @@ fun () ->
  seed_persisted_keeper ~base_path ~config "alpha";
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error ->
       Alcotest.fail (Keeper_approval_queue_result.install_error_to_string error));
  List.iteri
    (fun index name ->
      seed_question ~base_path name;
      seed_client ~config name;
      seed_gate ~base_path ~resolution_sequence:(index + 1) name)
    edge_names;
  with_open_tool_approvals ~clock ~base_path:config.Workspace.base_path @@ fun () ->
  let json =
    exec_ok ~config ~reads_keeper:(fun _ -> true)
      ~caller:
        (narrowed_caller ~role:Masc_domain.Admin
           [ Masc_domain.CanReadState; Masc_domain.CanAdmin ])
      named_edges_query
  in
  Alcotest.(check (list string)) "no errors" [] (error_messages json);
  let alpha =
    Yojson.Safe.to_string
      (`Assoc [ ("id", `String (keeper_global_id "alpha")); ("name", `String "alpha") ])
  in
  List.iter
    (fun (place, rows) ->
      Alcotest.(check (list (pair string string)))
        ("the roster lists alpha only: " ^ place)
        [ ("alpha", alpha); ("visitor", "null") ]
        (List.map (fun (name, keeper) -> (name, Yojson.Safe.to_string keeper)) rows))
    (named_edges json)

let () =
  Alcotest.run "GraphQL keepers (B2d)"
    [ ( "keepers"
      , [ Alcotest.test_case "field_permissions, narrowing, and missing reads_keeper"
            `Quick test_field_permissions_and_denied_callers
        ; Alcotest.test_case "receipt disposition and current action"
            `Quick test_roster_receipt_and_live_action
        ; Alcotest.test_case "only census errors mark the roster unavailable"
            `Quick test_keeper_roster_read_error
        ; Alcotest.test_case
            "Query.keepers roster rows, ownership, pagination, and admin Candle gate"
            `Quick test_keepers_roster_rows_ownership_pagination_and_admin_candle_gate
        ; Alcotest.test_case
            "Query.keepers context observation (observedAt, absoluteTurn, provenance)"
            `Quick test_keeper_context_observation_measured_estimated_and_missing
        ; Alcotest.test_case "Query.keeperTurns only sends the Add-on wait phase on request"
            `Quick test_startup_wait_requires_opt_in
        ; Alcotest.test_case "Query.keeperTurns reads_keeper filter and owner states"
            `Quick test_keeper_turns_filtering_and_owner_states
        ; Alcotest.test_case "Keeper queries execute on the pool"
            `Quick test_keeper_queries_execute_on_the_pool
        ; Alcotest.test_case "modelsMetrics is read before its pool job"
            `Quick test_models_metrics_are_read_before_the_pool_job
        ; Alcotest.test_case "keeperMemoryHealthFleet is read before its pool job"
            `Quick test_memory_health_is_read_before_the_pool_job
        ; Alcotest.test_case "the fleet and the costs are read before their pool job"
            `Quick test_the_fleet_and_the_costs_are_read_before_the_pool_job
        ; Alcotest.test_case "the other pool roots execute on the pool"
            `Quick test_other_roots_execute_on_the_pool
        ; Alcotest.test_case "Task holders and Goal.linkedKeepers are Keepers"
            `Quick test_holder_edges_answer_keepers
        ; Alcotest.test_case "the screens' queries execute on the pool"
            `Quick test_screens_execute_on_the_pool
        ; Alcotest.test_case
            "a read-only person reads the holder edges, which fail as the roster does"
            `Quick test_holder_edges_answer_a_reader_and_fail_as_the_roster_does
        ; Alcotest.test_case "approvals, questions, clients and the Gate name Keepers"
            `Quick test_named_keeper_edges
        ] )
    ]
