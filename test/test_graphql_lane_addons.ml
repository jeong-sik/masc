(** Tests for standalone [Graphql_lane_addons]
    ([Query.laneAddons], [Query.laneAddonAsks], [Query.laneAddonPackageCatalog],
    [Query.laneAddonPackagePreview], [Query.laneAddonDeclaration],
    [Query.laneAddonSlice], [Query.laneAddonActionStatus]). *)

open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_lane_addons_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with Unix.Unix_error _ | Sys_error _ -> ()

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)

let with_workspace f =
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Workspace.init config ~agent_name:None);
  Fun.protect
    ~finally:(fun () ->
      Lane_addon_runtime.For_testing.reset ();
      ignore (Workspace.reset config);
      Fs_compat.clear_fs ();
      cleanup_dir base_path)
    (fun () -> f ~base_path ~config)

let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ())
    ?variables_json query =
  let resp =
    Masc_test_graphql.handle_query ~config ~caller ?variables_json
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body

let error_list json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with `Null -> [] | errs -> to_list errs

let extension_code err =
  let open Yojson.Safe.Util in
  match err |> member "extensions" with
  | `Assoc _ as ext -> ext |> member "code" |> to_string_option
  | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ ->
      None

let host_manifest_toml =
  {|id = "events"
revision = "1"
title = "Events"
ui_category = "analysis"
contributions = ["observe", "act"]
runtime = "host_process"
command = ["python3", "server.py"]
[world.outputs.received]
all_lanes = true
[world.actions]
tool = "send"
[resources]
max_reply_bytes = 4096
|}

let container_manifest_toml ~id ~image =
  Printf.sprintf
    {|id = %S
revision = "1"
title = "Container Addon"
contributions = ["observe"]
image = %S
command = ["fixture"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
|}
    id image

let test_lane_addons_empty_and_missing_instance () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let query =
    {|{
        all: laneAddons {
          __typename
          ... on LaneAddonsSnapshot {
            instances { instanceId }
            rows { rowId }
            coverage { sourceId }
          }
        }
        missing: laneAddons(instanceId: "no-such-instance") {
          __typename
          ... on LaneAddonsUnavailable { detail }
        }
        blank: laneAddons(instanceId: "   ") {
          __typename
          ... on LaneAddonsUnavailable { detail }
        }
      }|}
  in
  let json = exec_ok ~config query in
  Alcotest.(check int) "no graphql errors" 0 (List.length (error_list json));
  let data = json |> member "data" in
  Alcotest.(check string)
    "unfiltered snapshot" "LaneAddonsSnapshot"
    (data |> member "all" |> member "__typename" |> to_string);
  Alcotest.(check int)
    "empty instances" 0
    (data |> member "all" |> member "instances" |> to_list |> List.length);
  Alcotest.(check string)
    "missing instance unavailable" "LaneAddonsUnavailable"
    (data |> member "missing" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "blank instanceId rejected" "LaneAddonsUnavailable"
    (data |> member "blank" |> member "__typename" |> to_string)

let detached_binding =
  {|{
  "phase": {
    "kind": "detached"
  },
  "lifecycle": {
    "kind": "detached",
    "release": {
      "kind": "released",
      "engine": {
        "kind": "docker",
        "id": "fixture-engine"
      },
      "container_id": "b8f226bdce54f8c64a4afa0d43d7e48d1384ec70acf9505e674fa12ed9a886c0"
    }
  },
  "engine": {
    "kind": "docker",
    "id": "fixture-engine"
  },
  "instance_id": "01a09b09-bc5f-7000-8022-16e8654cb92f",
  "incarnation": "01a09b09-bc5f-7000-8022-16e8654cb92f",
  "action_schema": {
    "type": "object",
    "additionalProperties": false,
    "required": [
      "context",
      "request_id",
      "action"
    ],
    "properties": {
      "context": {
        "type": "object",
        "additionalProperties": false,
        "required": [
          "instance_id",
          "incarnation"
        ],
        "properties": {
          "instance_id": {
            "type": "string",
            "minLength": 1
          },
          "incarnation": {
            "type": "string",
            "minLength": 1
          }
        }
      },
      "request_id": {
        "type": "string",
        "minLength": 1
      },
      "action": {
        "type": "object",
        "additionalProperties": false,
        "required": [
          "kind"
        ],
        "properties": {
          "kind": {
            "type": "string",
            "enum": [
              "increment"
            ]
          }
        }
      }
    }
  },
  "run_id": "dos-counter",
  "addon_id": "dos-world",
  "title": "DOS input and guest state",
  "revision": "0.1.0",
  "observation_seq": 92,
  "rows_count": 1,
  "observation_pending": false,
  "coalesced_wakes": 0,
  "binding": {
    "sources": []
  },
  "package": {
    "id": "dos-world",
    "revision": "0.1.0",
    "title": "DOS input and guest state",
    "contributions": [
      "observe",
      "act"
    ],
    "image": "sha256:2af84a7d15dd8a1cbd58827385c8f127b521e20f84c521da3a3e0a966160d127",
    "command": [
      "node",
      "/opt/dos-world/server.mjs"
    ],
    "directory": "/Users/dancer/me/.masc/packages/dos-counter-0.1.0",
    "action_tool": "lane_act",
    "outputs": {
      "guest": {
        "lanes": [
          "dos/guest"
        ]
      }
    },
    "skills_directory": "skills",
    "resources": {
      "cpus": 1.0,
      "memory_bytes": 536870912,
      "pids": 64,
      "max_reply_bytes": 4194304
    }
  },
  "configuration": {
    "id": "dos-counter",
    "source_path": "/Users/dancer/me/.masc/config/lane-addons/dos-counter.toml",
    "revision": "e50507cf73d8ab09070ac51db45cb81c7de6ca610ebfe2042ebf6358c0a6a8d3"
  },
  "container_id": "b8f226bdce54f8c64a4afa0d43d7e48d1384ec70acf9505e674fa12ed9a886c0",
  "visibility": {
    "kind": "shared"
  },
  "source_access": {
    "kind": "operator_configuration"
  },
  "execution_authority": null,
  "resource": null
}|}

let test_include_retained_chooses_the_instances () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let binding = Yojson.Safe.from_string detached_binding in
  let instance_id = binding |> member "instance_id" |> to_string in
  (match
     Lane_addon_store.save_binding (Lane_addon_store.of_config config)
       ~instance_id binding
   with
  | Ok () -> ()
  | Error detail -> Alcotest.fail detail);
  let json =
    exec_ok ~config
      {|{
        live: laneAddons(includeRetained: false) { ...Ids }
        all: laneAddons { ...Ids }
        retained: laneAddons(includeRetained: true) { ...Ids }
        liveAgain: laneAddons(includeRetained: false) { ...Ids }
      }
      fragment Ids on LaneAddonsResult {
        __typename
        ... on LaneAddonsSnapshot { instances { instanceId } }
      }|}
  in
  Alcotest.(check int) "no graphql errors" 0 (List.length (error_list json));
  let ids alias =
    json |> member "data" |> member alias |> member "instances" |> to_list
    |> List.map (fun row -> row |> member "instanceId" |> to_string)
  in
  Alcotest.(check (list string)) "nothing runs" [] (ids "live");
  Alcotest.(check (list string)) "the default lists it" [ instance_id ] (ids "all");
  Alcotest.(check (list string)) "true lists it" [ instance_id ] (ids "retained");
  Alcotest.(check (list string))
    "a live read after a whole one stays live" [] (ids "liveAgain")

let test_operator_record_readers () =
  with_workspace @@ fun ~base_path ~config ->
  Masc_test_rbac_fixture.with_fixture ~base_path @@ fun _ ->
  let open Yojson.Safe.Util in
  let fields = Yojson.Safe.from_string detached_binding |> to_assoc in
  let grants = `Assoc ["sources", `List []; "records", `List []] in
  let binding = `Assoc (("binding", grants) :: List.remove_assoc "binding" fields) in
  let instance_id = binding |> member "instance_id" |> to_string in
  (match Lane_addon_store.save_binding (Lane_addon_store.of_config config) ~instance_id binding with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let pat_binding = Authz_types.Pat_binding.Pat {
      Authz_types.Pat_scope.scope = Authz_local_operator.mcp_pat_scope; expires_at = None } in
  let client = Masc_test_deps.gate_caller ~role:Masc_domain.Admin ~pat_binding "test-operator" in
  let ids caller =
    let json = exec_ok ~config ~caller
        "{ laneAddons { ... on LaneAddonsSnapshot { instances { instanceId } } } }" in
    Alcotest.(check int) "list is readable" 0 (List.length (error_list json));
    json |> member "data" |> member "laneAddons" |> member "instances" |> to_list
    |> List.map (fun item -> item |> member "instanceId" |> to_string) in
  Alcotest.(check (list string)) "an operator reads a retained record binding"
    [instance_id] (ids (Masc_test_deps.operator_caller ()));
  Alcotest.(check (list string)) "operator Keeper access does not include an operator's answers"
    [] (ids client)

let test_inspect_unavailable_is_request_scoped () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let module Schema = Gql_field_error.Schema in
  let bindings =
    Filename.concat (Lane_addon_store.root (Lane_addon_store.of_config config))
      Lane_addon_store.bindings_directory
  in
  (* Make the directory unreadable on the first lookup, then restore it
     before the second alias resolves. A new request should see the repair. *)
  write_file bindings "not a directory";
  let calls = ref 0 in
  let authorize request ~parent:_ ~field:_ =
    incr calls;
    if !calls = 2 then Unix.unlink bindings;
    Ok { Graphql_lane_addons.request
       ; caller = Masc_test_deps.operator_caller ()
       ; access = Lane_addon_sources.Operator_configuration
       }
  in
  let schema = Schema.schema (Graphql_lane_addons.make_bundle ~receipt_readers:(fun _ -> Ok []) ~authorize ()).query_fields in
  let doc =
    match Graphql_parser.parse
      "{ a: laneAddons { __typename } b: laneAddons { __typename } }"
    with
    | Ok doc -> doc
    | Error detail -> Alcotest.fail detail
  in
  let check_request expected =
    let request = Graphql_lane_addons.create_request config in
    match Schema.execute schema request doc with
    | Ok (`Response json) ->
        let open Yojson.Basic.Util in
        let data = member "data" json in
        List.iter (fun alias ->
          Alcotest.(check string) alias expected
            (data |> member alias |> member "__typename" |> to_string))
          [ "a"; "b" ]
    | Ok (`Stream _) -> Alcotest.fail "unexpected stream"
    | Error json -> Alcotest.fail (Yojson.Basic.to_string json)
  in
  check_request "LaneAddonsUnavailable";
  check_request "LaneAddonsSnapshot"

let test_lane_addon_asks_lifecycle_and_workspace_precondition () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let store = Lane_addon_store.of_config config in
  let choice_a =
    match Keeper_ask.choice ~choice_id:"yes" ~label:"Yes" () with
    | Ok c -> c
    | Error _ -> Alcotest.fail "choice"
  in
  let q1 =
    match
      Keeper_ask.question ~question_id:"q1" ~header:"Confirm"
        ~prompt:"Proceed?" ~choices:[ choice_a ] ~mode:Keeper_ask.Single
        ~free_text:(Keeper_ask.Free_text_allowed { hint = Some "optional" })
    with
    | Ok q -> q
    | Error _ -> Alcotest.fail "question"
  in
  let open_ask =
    match
      Lane_addon_asks.ask ~ask_id:"ask-open" ~declaration_id:"decl-1"
        ~title:"Demo Addon" ~questions:[ q1 ] ~context:"need input"
        ~asked_at:1700000001.0 ()
    with
    | Ok a -> a
    | Error msg -> Alcotest.fail msg
  in
  let closed_ask =
    match
      Lane_addon_asks.ask ~ask_id:"ask-done" ~declaration_id:"decl-1"
        ~title:"Demo Addon" ~questions:[ q1 ] ~asked_at:1700000002.0 ()
    with
    | Ok a -> a
    | Error msg -> Alcotest.fail msg
  in
  ignore (Lane_addon_asks.record store open_ask);
  ignore (Lane_addon_asks.record store closed_ask);
  ignore
    (Lane_addon_asks.withdraw store ~declaration_id:"decl-1" ~ask_id:"ask-done"
       ~reason:"superseded" ~now:1700000010.0);
  let query =
    Printf.sprintf
      {|{
          openOnly: laneAddonAsks(
            expectedBasePath: %S
            expectedMascRoot: %S
            includeResolved: false
          ) {
            __typename
            ... on LaneAddonAsksList {
              asks {
                declarationId
                title
                askId
                askedAt
                context
                questions {
                  questionId
                  header
                  prompt
                  mode
                  freeText { allowed hint }
                  choices { choiceId label description }
                }
                resolution {
                  __typename
                  ... on LaneAddonAskOpen { open }
                }
              }
            }
          }
          withResolved: laneAddonAsks(includeResolved: true) {
            __typename
            ... on LaneAddonAsksList {
              asks {
                askId
                resolution {
                  __typename
                  ... on LaneAddonAskWithdrawn { withdrawnAt reason }
                }
              }
            }
          }
          mismatch: laneAddonAsks(
            expectedBasePath: "/wrong/base"
            expectedMascRoot: "/wrong/base/.masc"
          ) {
            __typename
            ... on LaneAddonAsksWorkspaceMismatch { detail }
          }
          half: laneAddonAsks(expectedBasePath: %S) {
            __typename
            ... on LaneAddonAsksInvalidWorkspace { detail }
          }
        }|}
      base_path (Workspace.masc_dir config) base_path
  in
  let json = exec_ok ~config query in
  Alcotest.(check int) "no graphql errors" 0 (List.length (error_list json));
  let data = json |> member "data" in
  let open_asks = data |> member "openOnly" |> member "asks" |> to_list in
  Alcotest.(check int) "open asks count" 1 (List.length open_asks);
  Alcotest.(check string)
    "open askId" "ask-open"
    (List.hd open_asks |> member "askId" |> to_string);
  let all_asks = data |> member "withResolved" |> member "asks" |> to_list in
  Alcotest.(check int) "all asks count" 2 (List.length all_asks);
  Alcotest.(check string)
    "mismatch union" "LaneAddonAsksWorkspaceMismatch"
    (data |> member "mismatch" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "half precondition invalid" "LaneAddonAsksInvalidWorkspace"
    (data |> member "half" |> member "__typename" |> to_string)

(* Every field of a LaneAddonAsk, so the list and the Node are compared
   whole. *)
let ask_selection =
  {|__typename id declarationId title askId askedAt context
    keeper { name called detail }
    questions {
      questionId header prompt mode
      freeText { allowed hint }
      choices { choiceId label description }
    }
    resolution {
      __typename
      ... on LaneAddonAskOpen { open }
      ... on LaneAddonAskAnswered { answeredAt answersJson responderJson }
      ... on LaneAddonAskWithdrawn { withdrawnAt reason }
    }|}

let read_ask_node ~config ?caller id =
  exec_ok ~config ?caller
    ~variables_json:(`Assoc [ ("id", `String id) ])
    (Printf.sprintf
       "query Q($id: ID!) { node(id: $id) { ... on LaneAddonAsk { %s } } }"
       ask_selection)

let node_of json =
  let open Yojson.Safe.Util in
  json |> member "data" |> member "node"

let messages json =
  let open Yojson.Safe.Util in
  List.map (fun e -> e |> member "message" |> to_string) (error_list json)

let check_json label expected actual =
  Alcotest.(check string) label
    (Yojson.Safe.pretty_to_string expected)
    (Yojson.Safe.pretty_to_string actual)

let test_lane_addon_ask_node_is_the_listed_question () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let store = Lane_addon_store.of_config config in
  let ok label = function
    | Ok value -> value
    | Error detail -> Alcotest.failf "%s: %s" label detail
  in
  let choice =
    match
      Keeper_ask.choice ~choice_id:"yes" ~label:"Yes" ~description:"now" ()
    with
    | Ok choice -> choice
    | Error _ -> Alcotest.fail "choice"
  in
  let question =
    match
      Keeper_ask.question ~question_id:"q1" ~header:"Confirm"
        ~prompt:"Proceed?" ~choices:[ choice ] ~mode:Keeper_ask.Single
        ~free_text:Keeper_ask.Choices_only
    with
    | Ok question -> question
    | Error _ -> Alcotest.fail "question"
  in
  (* Two declarations use one request id. One declaration id and one request id
     hold the character that separates the two columns. *)
  let asks =
    [ "decl-1", "shared", 1700000001.0, None
    ; "decl-1", "req/2", 1700000002.0, Some ("alpha", true)
    ; "decl-1", "withdrawn", 1700000003.0, Some ("beta", false)
    ; "decl/2", "shared", 1700000004.0, None
    ]
  in
  List.iter
    (fun (declaration_id, ask_id, asked_at, keeper) ->
      let asked_for =
        Option.map
          (fun (name, called) ->
            { Lane_addon_asks.keeper =
                ok "Keeper name" (Keeper_id.Keeper_name.of_string name)
            ; called
            })
          keeper
      in
      let ask =
        ok "ask"
          (Lane_addon_asks.ask ~ask_id ~declaration_id ~title:"Demo Addon"
             ~questions:[ question ] ~context:("about " ^ ask_id) ?asked_for
             ~visibility:(match keeper with
               | None -> Lane_addon_visibility.Shared
               | Some _ -> Lane_addon_visibility.Operator_only)
             ~asked_at ())
      in
      match ok "record" (Lane_addon_asks.record store ask) with
      | Lane_addon_asks.Recorded -> ()
      | Lane_addon_asks.Already_recorded | Lane_addon_asks.Id_reused ->
          Alcotest.failf "%s/%s was recorded before" declaration_id ask_id)
    asks;
  (match
     Lane_addon_asks.answer store ~declaration_id:"decl-1" ~ask_id:"req/2"
       ~submissions:[ "q1", Keeper_ask.Chose { choice_ids = [ "yes" ] } ]
       ~responder:
         { Keeper_ask.surface = Surface_ref.Dashboard { session_id = None }
         ; actor_id = Some "op-1"
         ; display_name = Some "Op"
         }
       ~now:1700000010.0
   with
   | Ok _ -> ()
   | Error failure ->
       Alcotest.fail (Lane_addon_asks.answer_failure_to_string failure));
  (match
     ok "withdraw"
       (Lane_addon_asks.withdraw store ~declaration_id:"decl-1"
          ~ask_id:"withdrawn" ~reason:"superseded" ~now:1700000011.0)
   with
   | Lane_addon_asks.Withdrawn -> ()
   | Lane_addon_asks.Was_answered | Lane_addon_asks.Was_withdrawn
   | Lane_addon_asks.Not_asked ->
       Alcotest.fail "the open question was not withdrawn");
  let rows =
    exec_ok ~config
      (Printf.sprintf
         "{ laneAddonAsks(includeResolved: true) { ... on LaneAddonAsksList { \
          asks { %s } } } }"
         ask_selection)
    |> member "data" |> member "laneAddonAsks" |> member "asks" |> to_list
  in
  Alcotest.(check (list (triple string string string)))
    "the list holds the four questions"
    [ "decl-1", "shared", "LaneAddonAskOpen"
    ; "decl-1", "req/2", "LaneAddonAskAnswered"
    ; "decl-1", "withdrawn", "LaneAddonAskWithdrawn"
    ; "decl/2", "shared", "LaneAddonAskOpen"
    ]
    (List.map
       (fun row ->
         ( row |> member "declarationId" |> to_string
         , row |> member "askId" |> to_string
         , row |> member "resolution" |> member "__typename" |> to_string ))
       rows);
  Alcotest.(check (list (option (pair string bool))))
    "each names the Keeper it was asked for"
    [ None; Some ("alpha", true); Some ("beta", false); None ]
    (List.map
       (fun row ->
         match row |> member "keeper" with
         | `Null -> None
         | keeper ->
             Some
               ( keeper |> member "name" |> to_string
               , keeper |> member "called" |> to_bool ))
       rows);
  let ids = List.map (fun row -> row |> member "id" |> to_string) rows in
  Alcotest.(check int) "each question has its own id" (List.length ids)
    (List.length (List.sort_uniq String.compare ids));
  List.iter2
    (fun row id ->
      let answer = read_ask_node ~config id in
      Alcotest.(check (list string)) "no error" [] (messages answer);
      check_json "the Node is the listed question" row (node_of answer))
    rows ids;
  let read_only =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.narrowing = Auth.Narrowed_by {
        permission_set_id = (match Authz_types.Permission_set_id.of_string "read-only" with
          | Ok id -> id
          | Error _ -> Alcotest.fail "invalid permission set id");
        name = "read only";
        permissions = Authz_permission_set_event.Permissions.of_list [Masc_domain.CanReadState] } }
  in
  let worker = { (Masc_test_deps.operator_caller ()) with Auth_gate.role = Masc_domain.Worker } in
  let id_of ~declaration_id ~ask_id =
    Graphql_node_ref.(
      encode (Lane_addon (Ask { declaration_id; ask_id })))
  in
  let manifest_path = Filename.concat base_path "lane.toml" in
  write_file manifest_path host_manifest_toml;
  let directory = Lane_addon_declaration_files.configuration_directory config in
  let declare grants =
    write_file (Filename.concat directory "decl-1.toml")
      (Printf.sprintf {|id = "decl-1"
run_id = "events"
enabled = false
operator_authority = true
manifest_path = %S
[binding]
sources = []
%s|} manifest_path grants);
    ok "reconcile" (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory)
  in
  let check_visibility expected =
    List.iter (fun caller ->
      let response = exec_ok ~config ~caller
          "{ laneAddonAsks(includeResolved: true) { ... on LaneAddonAsksList { asks { id } } } }" in
      Alcotest.(check (list string)) "no listing error" [] (messages response);
      let visible = response |> member "data" |> member "laneAddonAsks" |> member "asks" |> to_list
        |> List.map (fun row -> member "id" row |> to_string) in
      Alcotest.(check (list string)) "the current and original reader must agree" expected visible;
      List.iter2 (fun row id ->
          let result = read_ask_node ~config ~caller id in
          Alcotest.(check (list string)) "no lookup error" [] (messages result);
          check_json "a Node is visible exactly when listed"
            (if List.mem id expected then row else `Null) (node_of result)) rows ids)
      [worker; read_only]
  in
  check_visibility [];
  declare "";
  check_visibility [id_of ~declaration_id:"decl-1" ~ask_id:"shared"];
  declare {|[[binding.records]]
source_id = "board"
kind = "board"
visibilities = ["public"]
|};
  check_visibility [];
  List.iter
    (fun (label, id) ->
      let answer = read_ask_node ~config id in
      Alcotest.(check (list string)) (label ^ " has no error") []
        (messages answer);
      check_json (label ^ " is null") `Null (node_of answer))
    [ ( "a question that was not asked"
      , id_of ~declaration_id:"decl-1" ~ask_id:"never-asked" )
    ; ( "a declaration that asked nothing"
      , id_of ~declaration_id:"decl-3" ~ask_id:"shared" )
    ]

(* A damaged log makes the root [LaneAddonAsksUnavailable]. The Node of every
   question then fails with the same detail. *)
let test_lane_addon_ask_node_fails_with_its_root () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let asks_dir =
    Filename.concat
      (Lane_addon_store.root (Lane_addon_store.of_config config))
      Lane_addon_asks.dirname
  in
  mkdir_p asks_dir;
  write_file
    (Filename.concat asks_dir "damaged.jsonl")
    "{broken-json\n{broken-final-row\n";
  let detail =
    exec_ok ~config
      "{ laneAddonAsks { ... on LaneAddonAsksUnavailable { detail } } }"
    |> member "data" |> member "laneAddonAsks" |> member "detail" |> to_string
  in
  let answer =
    read_ask_node ~config
      Graphql_node_ref.(
        encode
          (Lane_addon (Ask { declaration_id = "decl-1"; ask_id = "ask-1" })))
  in
  Alcotest.(check (list string)) "the Node fails with the root's detail"
    [ detail ] (messages answer);
  check_json "the Node is null" `Null (node_of answer)

(* A question can quote what only the operator may read. A caller who may not
   read its declaration does not list it, and its id answers that caller like
   the id of a question nobody asked. *)
let test_a_member_reads_the_questions_of_what_they_may_read () =
  with_workspace @@ fun ~base_path ~config ->
  let ok label = function
    | Ok value -> value
    | Error detail -> Alcotest.failf "%s: %s" label detail
  in
  let manifest_path = Filename.concat base_path "lane.toml" in
  write_file manifest_path host_manifest_toml;
  let directory = Lane_addon_declaration_files.configuration_directory config in
  let declare id ~record_grants =
    write_file (Filename.concat directory (id ^ ".toml"))
      (Printf.sprintf
         {|id = %S
run_id = "harbour"
enabled = false
operator_authority = true
manifest_path = %S
[binding]
sources = []
%s|}
         id manifest_path record_grants)
  in
  declare "shared-asker" ~record_grants:"";
  declare "granted-asker"
    ~record_grants:
      {|[[binding.records]]
source_id = "board"
kind = "board"
visibilities = ["public"]
|};
  ok "reconcile"
    (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory);
  let questions =
    ok "questions"
      (Lane_addon_asks.questions_of_json
         (Yojson.Safe.from_string
            {|[{"question_id":"q1","header":"Confirm","prompt":"Proceed?",
                "choices":[{"choice_id":"yes","label":"Yes","description":null},
                           {"choice_id":"no","label":"No","description":null}],
                "mode":"single","free_text":{"kind":"choices_only"}}]|}))
  in
  let ask_id = "session-1" in
  let record ?visibility ?(id = ask_id) declaration_id context =
    let ask =
      ok "ask"
        (Lane_addon_asks.ask ~ask_id:id ~declaration_id ~title:"Events" ~questions
           ~context ?visibility ~asked_at:1700000001.0 ())
    in
    match ok "record" (Lane_addon_asks.record (Lane_addon_store.of_config config) ask) with
    | Lane_addon_asks.Recorded -> ()
    | Lane_addon_asks.Already_recorded | Lane_addon_asks.Id_reused ->
        Alcotest.failf "%s asked before" declaration_id
  in
  let shared = "The harbour bell rings at seven" in
  let granted = "The ferryman counts nine lanterns" in
  let private_history = "A question recorded before the declaration became shared" in
  record ~visibility:Lane_addon_visibility.Shared "shared-asker" shared;
  record ~visibility:Lane_addon_visibility.Shared "granted-asker" granted;
  record ~visibility:Lane_addon_visibility.Operator_only ~id:"historically-private" "shared-asker" private_history;
  let operator = Masc_test_deps.operator_caller () in
  let reader =
    { operator with
      Auth_gate.role = Masc_domain.Worker
    ; narrowing = Auth.Unnarrowed
    }
  in
  let listed caller =
    exec_ok ~config ~caller
      (Printf.sprintf
         "{ laneAddonAsks { ... on LaneAddonAsksList { asks { %s } } } }"
         ask_selection)
  in
  let node caller declaration_id =
    read_ask_node ~config ~caller
      Graphql_node_ref.(encode (Lane_addon (Ask { declaration_id; ask_id })))
  in
  let check_holds label expected answer sentence =
    Alcotest.(check bool) label expected
      (String_util.contains_substring (Yojson.Safe.to_string answer) sentence)
  in
  check_holds "the operator lists the shared question" true (listed operator) shared;
  check_holds "and the one of the record grant" true (listed operator) granted;
  check_holds "a member lists the shared question" true (listed reader) shared;
  check_holds "and not the one of the record grant" false (listed reader) granted;
  check_holds "the operator lists the previously private question" true (listed operator) private_history;
  check_holds "a now-shared declaration does not expose its private history" false (listed reader) private_history;
  check_holds "the operator opens that one by its id" true
    (node operator "granted-asker") granted;
  check_holds "a member opens the shared one by its id" true
    (node reader "shared-asker") shared;
  check_json "a hidden question answers like one nobody asked"
    (node reader "nobody-asked") (node reader "granted-asker")

let test_package_catalog_and_preview_with_image_inspector () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let packages_dir = Config_dir_resolver.packages_dir ~base_path in
  let host_manifest = Filename.concat packages_dir "events-pkg/lane.toml" in
  let c1_manifest = Filename.concat packages_dir "a-container/lane.toml" in
  let c2_manifest = Filename.concat packages_dir "b-container/lane.toml" in
  let bad_manifest = Filename.concat packages_dir "broken-pkg/lane.toml" in
  write_file host_manifest host_manifest_toml;
  write_file c1_manifest
    (container_manifest_toml ~id:"a-container" ~image:"example/a:1");
  write_file c2_manifest
    (container_manifest_toml ~id:"b-container" ~image:"example/b:1");
  write_file bad_manifest "not valid toml = [";
  let inspector_calls = ref 0 in
  Graphql_lane_addons.For_testing.with_image_inspector
    (Some
       (fun pkg ->
         incr inspector_calls;
         if String.equal pkg.Lane_addon_types.id "a-container" then
           Graphql_lane_addons.Image_unverified
             { detail = "timed out waiting for engine"; timed_out = true }
         else
           Graphql_lane_addons.Image_available
             { digest = "sha256:" ^ String.make 64 'b' }))
  @@ fun () ->
  let query =
    Printf.sprintf
      {|{
          fast: laneAddonPackageCatalog(checkImages: false) {
            __typename
            ... on LaneAddonPackageCatalog {
              root
              entries {
                __typename
                ... on LaneAddonCatalogPackage {
                  manifestPath
                  packageId
                  title
                  uiCategory
                  image { __typename }
                }
                ... on LaneAddonCatalogIssue { path message }
              }
            }
          }
          checked: laneAddonPackageCatalog(checkImages: true) {
            __typename
            ... on LaneAddonPackageCatalog {
              entries {
                __typename
                ... on LaneAddonCatalogPackage {
                  packageId
                  image {
                    __typename
                    ... on LaneAddonCatalogImageAvailable { available }
                    ... on LaneAddonCatalogImageUnverified { detail }
                  }
                }
              }
            }
          }
          hostPreview: laneAddonPackagePreview(manifestPath: %S) {
            __typename
            ... on LaneAddonPackagePreviewReady {
              packageId
              title
              uiCategory
              execution {
                __typename
                ... on LaneAddonExecutionHostProcess { maxReplyBytes }
              }
            }
          }
          outsidePreview: laneAddonPackagePreview(manifestPath: "/etc/passwd") {
            __typename
            ... on LaneAddonPackagePreviewUnavailable { detail }
          }
        }|}
      host_manifest
  in
  let json = exec_ok ~config query in
  Alcotest.(check int) "no graphql errors" 0 (List.length (error_list json));
  let data = json |> member "data" in
  let fast_entries = data |> member "fast" |> member "entries" |> to_list in
  Alcotest.(check int) "4 catalog entries" 4 (List.length fast_entries);
  (* Engine-silent short-circuit: only first container package calls inspector. *)
  Alcotest.(check int) "engine timeout short-circuits remaining container checks" 1 !inspector_calls;
  Alcotest.(check string)
    "host preview ready" "LaneAddonPackagePreviewReady"
    (data |> member "hostPreview" |> member "__typename" |> to_string);
  Alcotest.(check int)
    "host preview maxReplyBytes" 4096
    (data |> member "hostPreview" |> member "execution"
    |> member "maxReplyBytes" |> to_int);
  Alcotest.(check string)
    "outside workspace refused" "LaneAddonPackagePreviewUnavailable"
    (data |> member "outsidePreview" |> member "__typename" |> to_string)

let test_declaration_slice_action_and_authz () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let manifest_path = Filename.concat base_path "lane.toml" in
  write_file manifest_path host_manifest_toml;
  let decl_dir = Lane_addon_declaration_files.configuration_directory config in
  let decl_path = Filename.concat decl_dir "events.toml" in
  write_file decl_path
    (Printf.sprintf
       {|id = "console"
run_id = "dispatch"
manifest_path = %S
operator_authority = true
[binding]
sources = []
[[webhooks]]
id = "incoming"
direction = "inbound"
output_id = "received"
protocol = "masc_v1"
secret_name = "first"
identity = { kind = "installation" }
|}
       manifest_path);
  (match Lane_addon_configuration_pass.reconcile_configuration ~config ~directory:decl_dir with
   | Ok _ -> ()
   | Error detail -> Alcotest.fail detail);
  External_activity.observe ~base_path ~owner:Installation ~key:"receipt"
    ~at:12. ~webhook_run:"dispatch"
    (Webhook { installation = "console"; binding = "incoming"; delivery = Received });
  let check_receipts ~change_revision =
    let module Schema = Gql_field_error.Schema in
    let authorize request ~parent:_ ~field:_ =
      Ok { Graphql_lane_addons.request
         ; caller = Masc_test_deps.operator_caller ()
         ; access = Lane_addon_sources.Operator_configuration } in
    let receipt_readers _ =
      if change_revision then
        Out_channel.with_open_gen [Open_wronly; Open_append; Open_text] 0o600
          decl_path (fun out -> output_string out "\n# changed after inspection\n");
      Ok [External_activity.Installation] in
    let schema =
      Schema.schema
        (Graphql_lane_addons.make_bundle ~authorize ~receipt_readers ()).query_fields in
    let doc = match Graphql_parser.parse {|
      { laneAddonWebhookReceipts(installationId: "console", runId: "dispatch") {
        observedAt direction status httpStatus
      } }
    |} with Ok doc -> doc | Error detail -> Alcotest.fail detail in
    let result = match Schema.execute schema (Graphql_lane_addons.create_request config) doc with
      | Ok (`Response json) | Error json ->
          Yojson.Safe.from_string (Yojson.Basic.to_string json)
      | Ok (`Stream _) -> Alcotest.fail "unexpected stream" in
    let rows = result |> member "data" |> member "laneAddonWebhookReceipts" in
    if change_revision then (
      Alcotest.(check bool) "changed revision returns no data" true (rows = `Null);
      Alcotest.(check (option string)) "changed revision forbidden" (Some "FORBIDDEN")
        (extension_code (List.hd (error_list result))))
    else (
      if error_list result <> [] then
        Alcotest.failf "receipt query failed: %s" (Yojson.Safe.to_string result);
      match to_list rows with
      | [row] ->
          Alcotest.(check (float 0.001)) "receipt time" 12.
            (member "observedAt" row |> to_float);
          Alcotest.(check string) "receipt status" "received"
            (member "status" row |> to_string)
      | _ -> Alcotest.fail "expected one receipt")
  in
  check_receipts ~change_revision:false;
  check_receipts ~change_revision:true;
  let query =
    Printf.sprintf
      {|{
          decl: laneAddonDeclaration(sourcePath: %S) {
            __typename
            ... on LaneAddonDeclarationDocument {
              fileName
              installationId
              enabled
              runId
              valid
              webhookPorts { portId direction port }
            }
          }
          missingDecl: laneAddonDeclaration(sourcePath: %S) {
            __typename
            ... on LaneAddonDeclarationError { code message }
          }
          emptySlice: laneAddonSlice {
            __typename
            ... on LaneAddonSlice { complete rows { rowId } }
          }
          badSlice: laneAddonSlice(since: 20.0, until: 10.0) {
            __typename
            ... on LaneAddonSliceUnavailable { detail }
          }
          missingAction: laneAddonActionStatus(instanceId: "inst-1", requestId: "req-1") {
            __typename
            ... on LaneAddonActionStatusUnavailable { detail }
          }
        }|}
      decl_path (Filename.concat decl_dir "absent.toml")
  in
  let json = exec_ok ~config query in
  Alcotest.(check int) "no graphql errors" 0 (List.length (error_list json));
  let data = json |> member "data" in
  Alcotest.(check string)
    "declaration doc returned" "LaneAddonDeclarationDocument"
    (data |> member "decl" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "declaration installationId" "console"
    (data |> member "decl" |> member "installationId" |> to_string);
  Alcotest.(check bool)
    "declaration valid" true
    (data |> member "decl" |> member "valid" |> to_bool);
  let ports = data |> member "decl" |> member "webhookPorts" |> to_list in
  Alcotest.(check int) "webhook port count" 1 (List.length ports);
  Alcotest.(check string)
    "webhook port direction" "INBOUND"
    (List.hd ports |> member "direction" |> to_string);
  Alcotest.(check string)
    "missing declaration error" "NOT_FOUND"
    (data |> member "missingDecl" |> member "code" |> to_string);
  Alcotest.(check string)
    "empty slice ok" "LaneAddonSlice"
    (data |> member "emptySlice" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "since > until rejected" "LaneAddonSliceUnavailable"
    (data |> member "badSlice" |> member "__typename" |> to_string);
  Alcotest.(check string)
    "unknown action unavailable" "LaneAddonActionStatusUnavailable"
    (data |> member "missingAction" |> member "__typename" |> to_string);

  (* Worker lacks CanAdmin for laneAddonDeclaration -> FORBIDDEN *)
  let worker_caller =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    ; narrowing = Auth.Unnarrowed
    }
  in
  let denied =
    exec_ok ~config ~caller:worker_caller
      (Printf.sprintf
         "{ laneAddonDeclaration(sourcePath: %S) { __typename } }" decl_path)
  in
  let errs = error_list denied in
  Alcotest.(check bool) "worker denied declaration" true (List.length errs >= 1);
  Alcotest.(check (option string))
    "FORBIDDEN extension code" (Some "FORBIDDEN")
    (extension_code (List.hd errs))

let test_missing_webhook_scope () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let result = exec_ok ~config {|
    { laneAddonWebhookReceipts(installationId: "foreign", runId: "unknown") {
        observedAt direction status httpStatus
      } }
  |} in
  Alcotest.(check bool) "no receipt data" true
    (result |> member "data" |> member "laneAddonWebhookReceipts" = `Null);
  Alcotest.(check bool) "missing or unauthorized scope produces a field error" true
    (error_list result <> [])

let () =
  Alcotest.run "Graphql_lane_addons"
    [ ( "queries"
      , [ Alcotest.test_case "laneAddons empty and missing instance" `Quick
            test_lane_addons_empty_and_missing_instance
        ; Alcotest.test_case "Webhook query refuses an unknown scope" `Quick
            test_missing_webhook_scope
        ; Alcotest.test_case "includeRetained chooses the instances" `Quick
            test_include_retained_chooses_the_instances
        ; Alcotest.test_case "a Keeper management PAT cannot read private records" `Quick
            test_operator_record_readers
        ; Alcotest.test_case "unavailable inspection is request-scoped" `Quick
            test_inspect_unavailable_is_request_scoped
        ; Alcotest.test_case "laneAddonAsks lifecycle and workspace precondition"
            `Quick test_lane_addon_asks_lifecycle_and_workspace_precondition
        ; Alcotest.test_case "a LaneAddonAsk Node is the listed question" `Quick
            test_lane_addon_ask_node_is_the_listed_question
        ; Alcotest.test_case "a LaneAddonAsk Node fails with its root" `Quick
            test_lane_addon_ask_node_fails_with_its_root
        ; Alcotest.test_case "a member reads the questions of what they may read"
            `Quick test_a_member_reads_the_questions_of_what_they_may_read
        ; Alcotest.test_case "package catalog and preview with image inspector"
            `Quick test_package_catalog_and_preview_with_image_inspector
        ; Alcotest.test_case "declaration, slice, action status, and authz"
            `Quick test_declaration_slice_action_and_authz
        ] )
    ]
