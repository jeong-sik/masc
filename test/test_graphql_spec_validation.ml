(** GraphQL October 2021 §5 / §6.1.2 validation, introspection meta-type
    validation, field_permissions introspection coverage, and POST request
    envelope contract tests. *)

module Graphql_api = Masc.Graphql_api
module Graphql_relay_connection = Masc.Graphql_relay_connection
module Graphql_schema_meta = Masc.Graphql_schema_meta
module Workspace = Masc.Workspace

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_spec_validation_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Array.iter
          (fun name -> rm (Filename.concat path name))
          (Sys.readdir path);
        Unix.rmdir path
      end
      else Unix.unlink path
  in
  try rm dir with Sys_error _ | Unix.Unix_error _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Graphql_api.invalidate_planning_cache ~base_path ();
      Graphql_api.invalidate_harness_health_cache ~base_path ();
      cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)

let parse_doc_or_fail label query =
  match Graphql_parser.parse query with
  | Ok doc -> doc
  | Error err -> Alcotest.failf "%s: parse failed: %s" label err

let assert_invalid ?allow_mutations ?operation_name label query =
  let doc = parse_doc_or_fail label query in
  match Graphql_api.validate_document ?allow_mutations ?operation_name doc with
  | Error _ -> ()
  | Ok () -> Alcotest.failf "%s: expected validation error, got Ok" label

let assert_valid ?allow_mutations ?operation_name label query =
  let doc = parse_doc_or_fail label query in
  match Graphql_api.validate_document ?allow_mutations ?operation_name doc with
  | Ok () -> ()
  | Error err -> Alcotest.failf "%s: expected Ok, got Error: %s" label err

(* 1. GraphQL October 2021 §5.1–§5.8 document validation rules *)
let test_section_5_validation_rules () =
  (* §5.1.1.1 Duplicate operation names *)
  assert_invalid "duplicate operation name"
    "query Dup { __typename } query Dup { __typename }";
  assert_invalid "duplicate operation name even with operationName"
    ~operation_name:"Dup"
    "query Dup { __typename } query Dup { __typename }";

  (* §5.1.2.1 Lone anonymous operation *)
  assert_invalid "anonymous op alongside named op without operationName"
    "{ __typename } query Named { __typename }";
  assert_invalid "anonymous op alongside named op even with operationName"
    ~operation_name:"Named"
    "{ __typename } query Named { __typename }";

  (* §5.4.1 / §5.4.2 / §5.4.2.1 Arguments *)
  assert_invalid "unknown argument"
    "{ taskLoop(window: WEEK, extra: 1) { __typename } }";
  assert_invalid "duplicate argument"
    "{ taskLoop(window: WEEK, window: DAY) { __typename } }";
  assert_invalid "missing required non-null argument"
    "{ taskLoop { __typename } }";
  assert_invalid "null literal for required non-null argument"
    "{ taskLoop(window: null) { __typename } }";

  (* §5.7.3 Non-repeatable directives *)
  assert_invalid "duplicate @include directive"
    "{ __typename @include(if: true) @include(if: false) }";
  assert_invalid "duplicate @skip directive"
    "{ __typename @skip(if: false) @skip(if: true) }";
  assert_valid "distinct @include and @skip on same field"
    "{ __typename @include(if: true) @skip(if: false) }";
  assert_invalid "wrong arg type on @include"
    "{ __typename @include(if: \"yes\") }";

  (* §5.5.1.2 / §5.5.1.4 / §5.5.2.2 Fragments *)
  assert_invalid "fragment on scalar type"
    "{ __typename } fragment OnScalar on String { __typename }";
  assert_invalid "fragment on enum type"
    "{ __typename } fragment OnEnum on TaskLoopWindow { __typename }";
  assert_invalid "unused fragment"
    "{ __typename } fragment Unused on Query { __typename }";
  assert_invalid "cyclic used fragment"
    "{ ...A } fragment A on Query { ...B } fragment B on Query { ...A }";
  assert_invalid "cyclic unused fragment"
    "{ __typename } fragment A on Query { ...B } fragment B on Query { ...A }";

  (* §5.8.1–§5.8.5 Variables *)
  assert_invalid "duplicate variable name"
    "query Q($w: TaskLoopWindow!, $w: TaskLoopWindow!) { taskLoop(window: $w) { __typename } }";
  assert_invalid "output type variable"
    "query Q($g: Goal) { __typename }";
  assert_invalid "null default on non-null variable"
    "query Q($w: TaskLoopWindow! = null) { taskLoop(window: $w) { __typename } }";
  assert_invalid "undefined variable in direct argument"
    "query Q { taskLoop(window: $missing) { __typename } }";
  assert_invalid "undefined variable inside transitive fragment"
    {|query Q { ...Outer }
      fragment Outer on Query { ...Inner }
      fragment Inner on Query { taskLoop(window: $missing) { __typename } }|};
  assert_invalid "unused variable"
    "query Q($unused: String) { __typename }";
  assert_valid "variable used inside transitive fragment"
    {|query Q($w: TaskLoopWindow!) { ...Outer }
      fragment Outer on Query { ...Inner }
      fragment Inner on Query { taskLoop(window: $w) { __typename } }|};
  assert_invalid "nullable variable passed to non-null arg without default"
    "query Q($id: ID) { node(id: $id) { id } }";
  assert_valid "nullable variable with non-null default passed to non-null arg"
    "query Q($id: ID = \"abc\") { node(id: $id) { id } }";
  assert_invalid "nullable variable with null default passed to non-null arg"
    "query Q($id: ID = null) { node(id: $id) { id } }";
  assert_valid "non-null variable passed to nullable arg"
    "query Q($s: String!) { harnessHealth(since: $s) { generatedAt } }";

  (* §3.9 Enum literals in query text *)
  assert_invalid "string literal rejected for enum arg"
    "{ taskLoop(window: \"WEEK\") { __typename } }";
  assert_invalid "unknown enum literal rejected"
    "{ taskLoop(window: YEAR) { __typename } }";
  assert_valid "bare enum literal accepted"
    "{ taskLoop(window: WEEK) { __typename } }";

  (* §5.3.2 Field Selection Merging *)
  assert_invalid "different field names on overlapping parent"
    "{ x: planning { __typename } x: goals { __typename } }";
  assert_invalid "different arguments on overlapping parent"
    "{ x: node(id: \"1\") { id } x: node(id: \"2\") { id } }";
  assert_valid "reordered identical arguments merge cleanly"
    "{ x: harnessHealth(since: \"2026-01-01\", until: \"2026-01-02\") { generatedAt } \
       x: harnessHealth(until: \"2026-01-02\", since: \"2026-01-01\") { generatedAt } }";
  assert_invalid "incompatible leaf types across disjoint union members"
    "{ planning { ... on PlanningSnapshot { x: generatedAt } \
                  ... on GoalStoreUnavailable { x: resetStep } } }";
  assert_invalid "incompatible nullability across disjoint union members"
    "{ planning { ... on PlanningSnapshot { x: generatedAt } \
                  ... on GoalStoreUnavailable { x: field } } }";
  assert_valid "compatible response shape across disjoint union members"
    "{ planning { ... on PlanningSnapshot { x: generatedAt } \
                  ... on GoalStoreUnavailable { x: file } } }"

(* 2. Full introspection meta-type validation *)
let test_introspection_meta_validation () =
  assert_invalid "__type missing required name arg"
    "{ __type { name } }";
  assert_invalid "__schema unknown field"
    "{ __schema { bogus } }";
  assert_invalid "__schema unexpected argument"
    "{ __schema(extra: 1) { queryType { name } } }";
  assert_invalid "__type unknown sub-field"
    "{ __type(name: \"Query\") { bogus } }";
  assert_invalid "__Type.fields rejects unknown argument"
    "{ __type(name: \"Query\") { fields(bogus: true) { name } } }";
  assert_valid "valid __type query"
    "{ __type(name: \"Query\") { name kind fields { name } } }";
  assert_valid "valid __schema query"
    "{ __schema { queryType { name } mutationType { name } directives { name locations } } }";
  (* Full GraphQL Playground IntrospectionQuery (assets/playground/static/js/middleware.js) *)
  let playground_introspection =
    {|query IntrospectionQuery {
        __schema {
          queryType { name }
          mutationType { name }
          subscriptionType { name }
          types {
            ...FullType
          }
          directives {
            name
            description
            locations
            args {
              ...InputValue
            }
          }
        }
      }

      fragment FullType on __Type {
        kind
        name
        description
        fields(includeDeprecated: true) {
          name
          description
          args {
            ...InputValue
          }
          type {
            ...TypeRef
          }
          isDeprecated
          deprecationReason
        }
        inputFields {
          ...InputValue
        }
        interfaces {
          ...TypeRef
        }
        enumValues(includeDeprecated: true) {
          name
          description
          isDeprecated
          deprecationReason
        }
        possibleTypes {
          ...TypeRef
        }
      }

      fragment InputValue on __InputValue {
        name
        description
        type { ...TypeRef }
        defaultValue
      }

      fragment TypeRef on __Type {
        kind
        name
        ofType {
          kind
          name
          ofType {
            kind
            name
            ofType {
              kind
              name
              ofType {
                kind
                name
                ofType {
                  kind
                  name
                  ofType {
                    kind
                    name
                    ofType {
                      kind
                      name
                    }
                  }
                }
              }
            }
          }
        }
      }|}
  in
  assert_valid ~operation_name:"IntrospectionQuery"
    "GraphQL Playground IntrospectionQuery validates" playground_introspection;
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let resp =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~operation_name:"IntrospectionQuery" ~query:playground_introspection ()
  in
  Alcotest.(check bool) "Playground IntrospectionQuery executes OK" true
    (resp.status = `OK);
  let json = Yojson.Safe.from_string resp.body in
  Alcotest.(check bool) "Playground IntrospectionQuery has no errors" true
    (member "errors" json = `Null);
  let schema = json |> member "data" |> member "__schema" in
  Alcotest.(check string) "Playground IntrospectionQuery queryType.name" "Query"
    (schema |> member "queryType" |> member "name" |> to_string);
  (* Relay reserves the Connection suffix for paginated objects. Reuse the
     complete introspection response, including types outside the dashboard. *)
  schema |> member "types" |> to_list |> List.iter (fun typ ->
    let name = typ |> member "name" |> to_string in
    if String.ends_with ~suffix:"Connection" name then begin
      Alcotest.(check string) (name ^ " kind") "OBJECT" (typ |> member "kind" |> to_string);
      let field_type key =
        typ |> member "fields" |> to_list
        |> List.find_opt (fun field -> member "name" field = `String key)
        |> function
        | Some field -> member "type" field
        | None -> Alcotest.failf "%s lacks %s" name key
      in
      let edges = field_type "edges" in
      let list_type = if member "kind" edges = `String "NON_NULL" then member "ofType" edges else edges in
      Alcotest.(check string) (name ^ ".edges") "LIST" (member "kind" list_type |> to_string);
      let info = field_type "pageInfo" in
      Alcotest.(check string) (name ^ ".pageInfo required") "NON_NULL" (member "kind" info |> to_string);
      Alcotest.(check string) (name ^ ".pageInfo") "PageInfo"
        (info |> member "ofType" |> member "name" |> to_string)
    end)

let test_operation_execution () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let run ?variables_json ?operation_name query =
    let response =
      Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
        ?variables_json ?operation_name ~query ()
    in
    let json = Yojson.Safe.from_string response.body in
    if response.status <> `OK || member "errors" json <> `Null then
      Alcotest.fail response.body;
    member "data" json
  in
  let query =
    {|query Read($check: Boolean!) {
        name: __typename
        ...Root
      }
      fragment Root on Query {
        ... on Query {
          missing: node(id: "invalid") @skip(if: $check) { __typename }
          ...Nested
        }
      }
      fragment Nested on Query { status: sandboxes @include(if: $check) { __typename } }
      query Inspect {
        ...Full
        another: node(id: "invalid") { __typename }
      }
      fragment Full on Query {
        mutations: __type(name: "Mutation") { name }
        all: __schema { queryType { fields { name } } }
      }|}
  in
  let read check =
    run ~operation_name:"Read" ~variables_json:(`Assoc ["check", `Bool check]) query
  in
  let calls = ref 0 in
  Masc.Graphql_sandboxes.For_testing.with_server_fleet_reader
    (Some (fun ~base_path:_ -> incr calls; Masc.Graphql_sandboxes.Server_probe_pending))
    (fun () ->
       let first = read false in
       Alcotest.(check string) "root typename" "Query" (member "name" first |> to_string);
       Alcotest.(check bool) "first variable set" true
         (List.mem_assoc "missing" (to_assoc first) && not (List.mem_assoc "status" (to_assoc first)));
       let second = read true in
       Alcotest.(check string) "same document with new variables" "SandboxFleetPending"
         (second |> member "status" |> member "__typename" |> to_string);
       Alcotest.(check bool) "skip follows request variables" false
         (List.mem_assoc "missing" (to_assoc second));
       ignore (read false);
       Alcotest.(check int) "only included roots execute" 1 !calls);
  let inspected = run ~operation_name:"Inspect" query in
  Alcotest.(check string) "introspection in fragment sees mutations" "Mutation"
    (inspected |> member "mutations" |> member "name" |> to_string);
  let all =
    inspected |> member "all" |> member "queryType" |> member "fields" |> to_list
    |> List.map (fun field -> member "name" field |> to_string)
  in
  Alcotest.(check bool) "introspection sees unselected roots" true
    (List.mem "planning" all && List.mem "sandboxes" all);
  Alcotest.(check string) "mutation root stays configured" "Mutation"
    (run "mutation { __typename }" |> member "__typename" |> to_string)

(* 3. GraphQL October 2021 `6.1.2 runtime variable coercion *)
let test_section_6_variable_coercion () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let enum_query =
    "query Q($window: TaskLoopWindow!) { taskLoop(window: $window) { __typename } }"
  in
  (* Missing required non-null variable -> HTTP 200 with errors and no data *)
  let missing_resp =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~variables_json:(`Assoc [])
      ~query:enum_query ()
  in
  Alcotest.(check bool) "missing required var returns OK envelope" true
    (missing_resp.status = `OK);
  let missing_json = Yojson.Safe.from_string missing_resp.body in
  Alcotest.(check bool) "missing required var has errors" true
    (List.length (missing_json |> member "errors" |> to_list) >= 1);
  Alcotest.(check bool) "missing required var omits data" true
    (member "data" missing_json = `Null);

  (* Explicit null for non-null variable WITH default -> rejected per §6.1.2 *)
  let default_query =
    "query Q($window: TaskLoopWindow! = WEEK) { taskLoop(window: $window) { __typename } }"
  in
  let explicit_null_resp =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~variables_json:(`Assoc [ ("window", `Null) ])
      ~query:default_query ()
  in
  Alcotest.(check bool) "explicit null on defaulted non-null var returns OK envelope"
    true (explicit_null_resp.status = `OK);
  let explicit_null_json = Yojson.Safe.from_string explicit_null_resp.body in
  Alcotest.(check bool) "explicit null has errors" true
    (List.length (explicit_null_json |> member "errors" |> to_list) >= 1);
  Alcotest.(check bool) "explicit null omits data" true
    (member "data" explicit_null_json = `Null);

  (* Omitting defaulted non-null variable applies default and succeeds *)
  let defaulted_resp =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~variables_json:(`Assoc [])
      ~query:default_query ()
  in
  Alcotest.(check bool) "defaulted var succeeds" true
    (defaulted_resp.status = `OK);
  let defaulted_json = Yojson.Safe.from_string defaulted_resp.body in
  Alcotest.(check bool) "defaulted var has no errors" true
    (member "errors" defaulted_json = `Null);

  (* Extra undeclared runtime variable key is ignored per §6.1.2 *)
  let extra_resp =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~variables_json:
        (`Assoc
          [ ("window", `String "WEEK"); ("undeclaredExtra", `Int 999) ])
      ~query:enum_query ()
  in
  Alcotest.(check bool) "extra undeclared var ignored" true
    (extra_resp.status = `OK);
  let extra_json = Yojson.Safe.from_string extra_resp.body in
  Alcotest.(check bool) "extra undeclared var produces no errors" true
    (member "errors" extra_json = `Null);

  (* Direct Graphql_schema_meta.validate_variables 32-bit Int bounds + enum coercion *)
  let synthetic_introspection : Yojson.Basic.t =
    `Assoc
      [
        ( "data",
          `Assoc
            [
              ( "__schema",
                `Assoc
                  [
                    ("queryType", `Assoc [ ("name", `String "Query") ]);
                    ("mutationType", `Null);
                    ("subscriptionType", `Null);
                    ( "types",
                      `List
                        [
                          `Assoc
                            [
                              ("kind", `String "OBJECT");
                              ("name", `String "Query");
                              ( "fields",
                                `List
                                  [
                                    `Assoc
                                      [
                                        ("name", `String "ping");
                                        ( "args",
                                          `List
                                            [
                                              `Assoc
                                                [
                                                  ("name", `String "n");
                                                  ("defaultValue", `Null);
                                                  ( "type",
                                                    `Assoc
                                                      [
                                                        ("kind", `String "SCALAR");
                                                        ("name", `String "Int");
                                                      ] );
                                                ];
                                            ] );
                                        ( "type",
                                          `Assoc
                                            [
                                              ("kind", `String "SCALAR");
                                              ("name", `String "String");
                                            ] );
                                      ];
                                  ] );
                              ("interfaces", `List []);
                              ("possibleTypes", `List []);
                              ("enumValues", `List []);
                              ("inputFields", `List []);
                            ];
                        ] );
                  ] );
            ] );
      ]
  in
  let meta = Graphql_schema_meta.of_introspection_response synthetic_introspection in
  let doc = parse_doc_or_fail "int var" "query Q($n: Int) { ping(n: $n) }" in
  let op =
    match Graphql_schema_meta.validate_document meta doc with
    | Ok op -> op
    | Error err -> Alcotest.failf "synthetic validate_document failed: %s" err
  in
  let check_int_ok label v =
    match Graphql_schema_meta.validate_variables meta op [ ("n", v) ] with
    | Ok [ ("n", `Int _) ] -> ()
    | Ok _ -> Alcotest.failf "%s: unexpected coerced shape" label
    | Error err -> Alcotest.failf "%s: expected Ok, got Error: %s" label err
  in
  let check_int_err label v =
    match Graphql_schema_meta.validate_variables meta op [ ("n", v) ] with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label
  in
  check_int_ok "max int32" (`Int 2147483647);
  check_int_ok "min int32" (`Int (-2147483648));
  check_int_err "overflow max int32 + 1" (`Int 2147483648);
  check_int_err "underflow min int32 - 1" (`Int (-2147483649));
  check_int_err "intlit overflow" (`Intlit "99999999999999999999");
  (match
     Graphql_schema_meta.validate_variables meta op
       [ ("n", `Int 1); ("n", `Int 2) ]
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "duplicate variable keys should be rejected")

(* 4. Introspection-driven field_permissions coverage *)
let test_field_permissions_introspection_coverage () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let query =
    {|{
        q: __type(name: "Query") { fields { name } }
        n: __type(name: "Node") { possibleTypes { name } }
      }|}
  in
  let resp = Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ()) ~query () in
  Alcotest.(check bool) "introspection query OK" true (resp.status = `OK);
  let json = Yojson.Safe.from_string resp.body in
  let data = json |> member "data" in
  let query_fields =
    data |> member "q" |> member "fields" |> to_list
    |> List.map (fun f -> f |> member "name" |> to_string)
    |> List.filter (fun name -> not (String.starts_with ~prefix:"__" name))
  in
  let node_types =
    data |> member "n" |> member "possibleTypes" |> to_list
    |> List.map (fun t -> t |> member "name" |> to_string)
  in
  let has_perm parent name =
    List.exists
      (fun (p, f, _) -> String.equal p parent && String.equal f name)
      Graphql_api.field_permissions
  in
  List.iter
    (fun field_name ->
      Alcotest.(check bool)
        ("Query." ^ field_name ^ " registered in field_permissions")
        true (has_perm "Query" field_name))
    query_fields;
  (* [node(id:)] answers only the types [Graphql_node_ref] tags, each by the
     check of its root field, so every [Node] type in the schema has a tag. *)
  Alcotest.(check (list string))
    "every Node type has a node_type tag"
    (List.sort String.compare node_types)
    (List.sort String.compare
       (List.map Masc.Graphql_node_ref.type_name
          Masc.Graphql_node_ref.all_of_node_type))

let no_document_ids id = Alcotest.failf "this request names no document id: %s" id

(* 5. POST /graphql request JSON envelope checks *)
let test_handle_request_envelope () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let assert_bad label body =
    let resp = Graphql_api.handle_request ~config ~caller:(Masc_test_deps.operator_caller ())
      ~find_document:no_document_ids body in
    Alcotest.(check bool)
      (label ^ " rejected with Bad_request")
      true (resp.status = `Bad_request)
  in
  assert_bad "array body" "[1, 2, 3]";
  assert_bad "string body" "\"hello\"";
  assert_bad "missing query" "{}";
  assert_bad "null query" {|{"query": null}|};
  assert_bad "non-string query" {|{"query": 42}|};
  (* RFC the-registry-knows-who-reads-each-field §3.5: text or id, not both. *)
  assert_bad "query and documentId together"
    {|{"query": "{ __typename }", "documentId": "masc-dashboard~v~h"}|};
  assert_bad "non-string documentId" {|{"documentId": 42}|};
  assert_bad "non-string operationName"
    {|{"query": "{ __typename }", "operationName": 123}|};
  assert_bad "non-object extensions"
    {|{"query": "{ __typename }", "extensions": [1]}|};
  let ok_resp =
    Graphql_api.handle_request ~config ~caller:(Masc_test_deps.operator_caller ())
      ~find_document:no_document_ids
      {|{"query": "{ __typename }", "operationName": null, "extensions": null}|}
  in
  Alcotest.(check bool) "null operationName and extensions accepted" true
    (ok_resp.status = `OK);
  let ok_ext_resp =
    Graphql_api.handle_request ~config ~caller:(Masc_test_deps.operator_caller ())
      ~find_document:no_document_ids
      {|{"query": "{ __typename }", "extensions": {"persistedQuery": {"version": 1}}}|}
  in
  Alcotest.(check bool) "object extensions accepted" true
    (ok_ext_resp.status = `OK)

(* 6. Graphql_relay_connection unit tests (Relay Cursor Connections Spec §4) *)
let test_relay_connection_unit () =
  let module Conn = Graphql_relay_connection in
  let ok_conn label = function
    | Ok c -> c
    | Error msg -> Alcotest.failf "%s: expected Ok, got Error: %s" label msg
  in
  (* Cursor encoding / decoding *)
  List.iter
    (fun idx ->
      let c = Conn.encode_cursor ~prefix:"Item" idx in
      Alcotest.(check (result int string))
        (Printf.sprintf "roundtrip cursor %d" idx)
        (Ok idx) (Conn.decode_cursor ~prefix:"Item" c))
    [ 0; 1; 42 ];
  List.iter
    (fun (label, bad) ->
      match Conn.decode_cursor ~prefix:"Item" bad with
      | Error _ -> ()
      | Ok idx ->
          Alcotest.failf "%s: expected Error, got Ok %d" label idx)
    [
      ("invalid base64", "%%%");
      (* Non-zero padding bits, otherwise the same bytes as Item:10. *)
      ("non-canonical offset cursor", "SXRlbToxMB==");
      ("wrong prefix", Conn.encode_cursor ~prefix:"Other" 0);
      ("missing colon", Base64.encode_string "Item0");
      ("negative offset", Base64.encode_string "Item:-1");
      ("leading zero", Base64.encode_string "Item:01");
      ("plus sign", Base64.encode_string "Item:+1");
      ("empty offset", Base64.encode_string "Item:");
    ];
  let assert_invalid_arg label f =
    match f () with
    | _ -> Alcotest.failf "%s: expected Invalid_argument" label
    | exception Invalid_argument _ -> ()
  in
  assert_invalid_arg "negative index" (fun () -> Conn.encode_cursor ~prefix:"Item" (-1));
  assert_invalid_arg "empty prefix" (fun () -> Conn.encode_cursor ~prefix:"" 0);
  assert_invalid_arg "colon in prefix" (fun () -> Conn.encode_cursor ~prefix:"A:B" 0);

  (* Empty list *)
  let empty = ok_conn "empty" (Conn.slice ~prefix:"Item" ~first:5 []) in
  Alcotest.(check int) "empty edges" 0 (List.length empty.edges);
  Alcotest.(check int) "empty total_count" 0 empty.total_count;
  Alcotest.(check bool) "empty has_next_page" false empty.page_info.has_next_page;
  Alcotest.(check bool) "empty has_previous_page" false empty.page_info.has_previous_page;
  Alcotest.(check (option string)) "empty start_cursor" None empty.page_info.start_cursor;
  Alcotest.(check (option string)) "empty end_cursor" None empty.page_info.end_cursor;

  let items = [ "a"; "b"; "c"; "d"; "e" ] in
  (* Forward pagination *)
  let p1 = ok_conn "fwd p1" (Conn.slice ~prefix:"Item" ~first:2 items) in
  Alcotest.(check (list string)) "p1 nodes" [ "a"; "b" ]
    (List.map (fun (e : string Conn.edge) -> e.node) p1.edges);
  Alcotest.(check int) "p1 total_count" 5 p1.total_count;
  Alcotest.(check bool) "p1 has_next" true p1.page_info.has_next_page;
  Alcotest.(check bool) "p1 has_prev" false p1.page_info.has_previous_page;
  let c1 = Option.get p1.page_info.end_cursor in
  let p2 = ok_conn "fwd p2" (Conn.slice ~prefix:"Item" ~first:2 ~after:c1 items) in
  Alcotest.(check (list string)) "p2 nodes" [ "c"; "d" ]
    (List.map (fun (e : string Conn.edge) -> e.node) p2.edges);
  Alcotest.(check int) "p2 total_count" 5 p2.total_count;
  Alcotest.(check bool) "p2 has_next" true p2.page_info.has_next_page;
  Alcotest.(check bool) "p2 has_prev" true p2.page_info.has_previous_page;
  let c2 = Option.get p2.page_info.end_cursor in
  let p3 = ok_conn "fwd p3" (Conn.slice ~prefix:"Item" ~first:2 ~after:c2 items) in
  Alcotest.(check (list string)) "p3 nodes" [ "e" ]
    (List.map (fun (e : string Conn.edge) -> e.node) p3.edges);
  Alcotest.(check int) "p3 total_count" 5 p3.total_count;
  Alcotest.(check bool) "p3 has_next" false p3.page_info.has_next_page;
  Alcotest.(check bool) "p3 has_prev" true p3.page_info.has_previous_page;

  (* Backward pagination *)
  let b1 = ok_conn "bwd b1" (Conn.slice ~prefix:"Item" ~last:2 items) in
  Alcotest.(check (list string)) "b1 nodes" [ "d"; "e" ]
    (List.map (fun (e : string Conn.edge) -> e.node) b1.edges);
  Alcotest.(check bool) "b1 has_prev" true b1.page_info.has_previous_page;
  Alcotest.(check bool) "b1 has_next" false b1.page_info.has_next_page;
  let sc1 = Option.get b1.page_info.start_cursor in
  let b2 = ok_conn "bwd b2" (Conn.slice ~prefix:"Item" ~last:2 ~before:sc1 items) in
  Alcotest.(check (list string)) "b2 nodes" [ "b"; "c" ]
    (List.map (fun (e : string Conn.edge) -> e.node) b2.edges);
  Alcotest.(check bool) "b2 has_prev" true b2.page_info.has_previous_page;
  Alcotest.(check bool) "b2 has_next" true b2.page_info.has_next_page;
  let sc2 = Option.get b2.page_info.start_cursor in
  let b3 = ok_conn "bwd b3" (Conn.slice ~prefix:"Item" ~last:2 ~before:sc2 items) in
  Alcotest.(check (list string)) "b3 nodes" [ "a" ]
    (List.map (fun (e : string Conn.edge) -> e.node) b3.edges);
  Alcotest.(check bool) "b3 has_prev" false b3.page_info.has_previous_page;
  Alcotest.(check bool) "b3 has_next" true b3.page_info.has_next_page;

  (* after + before windowing *)
  let win =
    ok_conn "window"
      (Conn.slice ~prefix:"Item"
         ~after:(Conn.encode_cursor ~prefix:"Item" 0)
         ~before:(Conn.encode_cursor ~prefix:"Item" 4)
         items)
  in
  Alcotest.(check (list string)) "window nodes" [ "b"; "c"; "d" ]
    (List.map (fun (e : string Conn.edge) -> e.node) win.edges);
  Alcotest.(check bool) "window has_prev" true win.page_info.has_previous_page;
  Alcotest.(check bool) "window has_next" true win.page_info.has_next_page;
  Alcotest.(check int) "window total_count" 5 win.total_count;

  (* Inverted window yields empty slice with null cursors and preserved total_count *)
  let inv =
    ok_conn "inverted window"
      (Conn.slice ~prefix:"Item"
         ~after:(Conn.encode_cursor ~prefix:"Item" 3)
         ~before:(Conn.encode_cursor ~prefix:"Item" 1)
         items)
  in
  Alcotest.(check int) "inverted edges empty" 0 (List.length inv.edges);
  Alcotest.(check (option string)) "inverted startCursor" None inv.page_info.start_cursor;
  Alcotest.(check (option string)) "inverted endCursor" None inv.page_info.end_cursor;
  Alcotest.(check int) "inverted total_count" 5 inv.total_count;

  let beyond =
    ok_conn "maximum offset"
      (Conn.slice ~prefix:"Item" ~after:(Conn.encode_cursor ~prefix:"Item" max_int) items)
  in
  Alcotest.(check bool) "no wrap to the first page" true (List.is_empty beyond.edges);

  (* Validation errors *)
  let assert_err label res =
    match res with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label
  in
  assert_err "negative first" (Conn.slice ~prefix:"Item" ~first:(-1) items);
  assert_err "negative last" (Conn.slice ~prefix:"Item" ~last:(-1) items);
  assert_err "malformed after" (Conn.slice ~prefix:"Item" ~after:"!!!" items);
  assert_err "wrong prefix before"
    (Conn.slice ~prefix:"Item"
       ~before:(Conn.encode_cursor ~prefix:"Wrong" 1)
       items)

(* 7. End-to-end GraphQL execution across all 4 Relay Cursor Connection fields *)
let test_relay_connections_e2e () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let synthetic_cache () : Graphql_api.cache_stats_snapshot =
    {
      entries = 3;
      fresh = 1;
      stale = 1;
      expired = 0;
      computing = 1;
      max_entries = 128;
      hits_total = 10;
      misses_total = 2;
      hit_ratio = 0.83;
      timeout_circuit_open = 0;
      timeout_circuit_tracked = 0;
      entries_truncated_to = 50;
      entry_details =
        [
          Graphql_api.Cache_ready_entry
            {
              key = "k0";
              state = Graphql_api.Cache_fresh;
              ttl_remaining_ms = 5000;
              stale_remaining_ms = 10000;
            };
          Graphql_api.Cache_ready_entry
            {
              key = "k1";
              state = Graphql_api.Cache_stale;
              ttl_remaining_ms = 0;
              stale_remaining_ms = 4000;
            };
          Graphql_api.Cache_computing_entry
            {
              key = "k2";
              computing_for_ms = 300;
              has_stale_fallback = true;
            };
        ];
    }
  in
  let run_ok ?variables_json query =
    let resp =
      Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
        ~read_cache_stats:synthetic_cache ?variables_json ~query ()
    in
    Alcotest.(check bool) "HTTP 200 OK" true (resp.status = `OK);
    Yojson.Safe.from_string resp.body
  in
  let cache_query =
    {|query CachePage($first: Int, $after: String, $last: Int, $before: String) {
        cacheStats {
          entriesConnection(first: $first, after: $after, last: $last, before: $before) {
            totalCount
            pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
            edges {
              cursor
              node {
                __typename
                ... on DashboardCacheReadyEntry { key state }
                ... on DashboardCacheComputingEntry { key computingForMs }
              }
            }
          }
        }
      }|}
  in
  let p1 =
    run_ok ~variables_json:(`Assoc [ ("first", `Int 2) ]) cache_query
    |> member "data" |> member "cacheStats" |> member "entriesConnection"
  in
  Alcotest.(check int) "cache p1 totalCount" 3 (p1 |> member "totalCount" |> to_int);
  Alcotest.(check int) "cache p1 edge count" 2 (List.length (p1 |> member "edges" |> to_list));
  Alcotest.(check bool) "cache p1 hasNextPage" true
    (p1 |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  Alcotest.(check bool) "cache p1 hasPreviousPage" false
    (p1 |> member "pageInfo" |> member "hasPreviousPage" |> to_bool);
  let end_cursor = p1 |> member "pageInfo" |> member "endCursor" |> to_string in
  let p2 =
    run_ok
      ~variables_json:
        (`Assoc [ ("first", `Int 2); ("after", `String end_cursor) ])
      cache_query
    |> member "data" |> member "cacheStats" |> member "entriesConnection"
  in
  Alcotest.(check int) "cache p2 totalCount" 3 (p2 |> member "totalCount" |> to_int);
  let p2_edges = p2 |> member "edges" |> to_list in
  Alcotest.(check int) "cache p2 edge count" 1 (List.length p2_edges);
  Alcotest.(check string) "cache p2 node key" "k2"
    (List.hd p2_edges |> member "node" |> member "key" |> to_string);
  Alcotest.(check bool) "cache p2 hasNextPage" false
    (p2 |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  Alcotest.(check bool) "cache p2 hasPreviousPage" true
    (p2 |> member "pageInfo" |> member "hasPreviousPage" |> to_bool);

  (* Negative first and malformed cursor return GraphQL errors *)
  let neg_json =
    run_ok ~variables_json:(`Assoc [ ("first", `Int (-1)) ]) cache_query
  in
  Alcotest.(check bool) "negative first returns error" true
    (List.length (neg_json |> member "errors" |> to_list) >= 1);
  let bad_cursor_json =
    run_ok ~variables_json:(`Assoc [ ("after", `String "bad-cursor") ]) cache_query
  in
  Alcotest.(check bool) "malformed cursor returns error" true
    (List.length (bad_cursor_json |> member "errors" |> to_list) >= 1);

  (* Other 3 additive connection fields execute cleanly on empty workspace *)
  let three_conn_query =
    {|{
        verificationRuns {
          __typename
          ... on VerificationRunsSnapshot {
          runsConnection(first: 10) {
            totalCount
            pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
            edges { cursor node { verificationId } }
          }
          }
        }
        goalVerificationRuns {
          rowsConnection(first: 10) {
            totalCount
            pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
            edges {
              cursor
              node {
                __typename
                ... on GoalVerificationReviewRun { runId }
                ... on GoalVerificationScanSkipped { runId }
              }
            }
          }
        }
        harnessHealth {
          recentVerdictsConnection(first: 10) {
            totalCount
            pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
            edges { cursor node { taskId } }
          }
        }
      }|}
  in
  let three_json = run_ok three_conn_query in
  Alcotest.(check bool) "3 connections no errors" true
    (member "errors" three_json = `Null);
  let data = three_json |> member "data" in
  let check_empty_conn label conn =
    Alcotest.(check int) (label ^ " totalCount") 0 (conn |> member "totalCount" |> to_int);
    Alcotest.(check int) (label ^ " edges") 0 (List.length (conn |> member "edges" |> to_list));
    let pi = conn |> member "pageInfo" in
    Alcotest.(check bool) (label ^ " hasNextPage") false (pi |> member "hasNextPage" |> to_bool);
    Alcotest.(check bool) (label ^ " hasPreviousPage") false (pi |> member "hasPreviousPage" |> to_bool);
    Alcotest.(check bool) (label ^ " startCursor null") true (pi |> member "startCursor" = `Null);
    Alcotest.(check bool) (label ^ " endCursor null") true (pi |> member "endCursor" = `Null)
  in
  check_empty_conn "verificationRuns.runsConnection"
    (data |> member "verificationRuns" |> member "runsConnection");
  check_empty_conn "goalVerificationRuns.rowsConnection"
    (data |> member "goalVerificationRuns" |> member "rowsConnection");
  check_empty_conn "harnessHealth.recentVerdictsConnection"
    (data |> member "harnessHealth" |> member "recentVerdictsConnection")

(* 8. Keyset / identity-anchored Graphql_relay_connection.slice_by_key tests *)
let test_relay_connection_keyset_unit () =
  let module Conn = Graphql_relay_connection in
  let ok_conn label = function
    | Ok c -> c
    | Error msg -> Alcotest.failf "%s: expected Ok, got Error: %s" label msg
  in
  let assert_err label = function
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label
  in
  let is_lower_hex c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') in
  let make_codec prefix : (float * string) Conn.key_codec =
    {
      prefix;
      encode_key =
        (fun (ts, id) ->
          let ts = if ts = 0.0 then 0.0 else ts in
          Printf.sprintf "%016Lx:%s" (Int64.bits_of_float ts) id);
      decode_key =
        (fun raw ->
          match String.index_opt raw ':' with
          | None -> Error "missing separator"
          | Some sep ->
              let hex = String.sub raw 0 sep in
              let id = String.sub raw (sep + 1) (String.length raw - sep - 1) in
              if
                String.length id = 0
                || String.length hex <> 16
                || not (String.for_all is_lower_hex hex)
              then Error "bad key"
              else
                (match Int64.of_string_opt ("0x" ^ hex) with
                 | None -> Error "bad hex"
                 | Some bits ->
                     let ts = Int64.float_of_bits bits in
                     if not (Float.is_finite ts) then Error "non-finite"
                     else if ts = 0.0 && not (String.equal hex "0000000000000000")
                     then Error "negative zero"
                     else Ok (ts, id)));
      equal_key =
        (fun (t1, id1) (t2, id2) ->
          Float.compare t1 t2 = 0 && String.equal id1 id2);
      compare_key =
        (fun (t1, id1) (t2, id2) ->
          match Float.compare t2 t1 with
          | 0 -> String.compare id2 id1
          | c -> c);
    }
  in
  let codec = make_codec "Run" in
  let other_codec = make_codec "Other" in
  let node_ids (c : (float * string) Conn.connection) =
    List.map (fun (e : (float * string) Conn.edge) -> snd e.node) c.edges
  in
  let r1 = (100.0, "r1") in
  let r2 = (200.0, "r2") in
  let r3 = (300.0, "r3") in
  let r4 = (400.0, "r4") in

  (* Prepend newest-first item between page 1 and page 2: zero drift/duplicates *)
  let p1 =
    ok_conn "prepend p1"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~first:2 [ r3; r2; r1 ])
  in
  Alcotest.(check (list string)) "prepend p1 ids" [ "r3"; "r2" ] (node_ids p1);
  Alcotest.(check bool) "prepend p1 has_next" true p1.page_info.has_next_page;
  Alcotest.(check bool) "prepend p1 has_prev" false p1.page_info.has_previous_page;
  let end_c1 = Option.get p1.page_info.end_cursor in
  let p2 =
    ok_conn "prepend p2"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~first:2 ~after:end_c1
         [ r4; r3; r2; r1 ])
  in
  Alcotest.(check (list string)) "prepend p2 ids" [ "r1" ] (node_ids p2);
  Alcotest.(check int) "prepend p2 total_count" 4 p2.total_count;
  Alcotest.(check bool) "prepend p2 has_next" false p2.page_info.has_next_page;
  Alcotest.(check bool) "prepend p2 has_prev" true p2.page_info.has_previous_page;

  (* Evict anchor from middle: keyset fallback resumes at r2, r1 *)
  let e1 =
    ok_conn "evict p1"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~first:2 [ r4; r3; r2; r1 ])
  in
  Alcotest.(check (list string)) "evict p1 ids" [ "r4"; "r3" ] (node_ids e1);
  let anchor_r3 = Option.get e1.page_info.end_cursor in
  let e2 =
    ok_conn "evict p2"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~first:2 ~after:anchor_r3
         [ r4; r2; r1 ])
  in
  Alcotest.(check (list string)) "evict p2 ids" [ "r2"; "r1" ] (node_ids e2);
  Alcotest.(check bool) "evict p2 has_next" false e2.page_info.has_next_page;
  Alcotest.(check bool) "evict p2 has_prev" true e2.page_info.has_previous_page;

  (* Equal-timestamp runs ordered by insertion seq: exact anchor does not skip "z" *)
  let eq_items = [ (100.0, "a"); (100.0, "z"); (90.0, "m") ] in
  let eq1 =
    ok_conn "eq ts p1"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~first:1 eq_items)
  in
  Alcotest.(check (list string)) "eq ts p1 ids" [ "a" ] (node_ids eq1);
  let eq_after = Option.get eq1.page_info.end_cursor in
  let eq2 =
    ok_conn "eq ts p2"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~first:2 ~after:eq_after eq_items)
  in
  Alcotest.(check (list string)) "eq ts p2 ids" [ "z"; "m" ] (node_ids eq2);
  let eq_inv =
    ok_conn "eq ts inverted"
      (Conn.slice_by_key ~codec ~key_of:Fun.id
         ~after:(Conn.encode_key_cursor codec (100.0, "z"))
         ~before:(Conn.encode_key_cursor codec (100.0, "a"))
         eq_items)
  in
  Alcotest.(check (list string)) "eq ts inverted empty" [] (node_ids eq_inv);

  (* Backward pagination after prepend and after anchor eviction *)
  let b1 =
    ok_conn "bwd p1"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~last:2 [ r3; r2; r1 ])
  in
  Alcotest.(check (list string)) "bwd p1 ids" [ "r2"; "r1" ] (node_ids b1);
  let start_r2 = Option.get b1.page_info.start_cursor in
  let b2 =
    ok_conn "bwd after prepend"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~last:2 ~before:start_r2
         [ r4; r3; r2; r1 ])
  in
  Alcotest.(check (list string)) "bwd after prepend ids" [ "r4"; "r3" ] (node_ids b2);
  Alcotest.(check bool) "bwd after prepend has_prev" false b2.page_info.has_previous_page;
  Alcotest.(check bool) "bwd after prepend has_next" true b2.page_info.has_next_page;
  let b_evict =
    ok_conn "bwd after eviction"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~last:2 ~before:anchor_r3
         [ r4; r2; r1 ])
  in
  Alcotest.(check (list string)) "bwd after eviction ids" [ "r4" ] (node_ids b_evict);
  Alcotest.(check bool) "bwd after eviction has_prev" false b_evict.page_info.has_previous_page;
  Alcotest.(check bool) "bwd after eviction has_next" true b_evict.page_info.has_next_page;

  (* Re-registering an existing id at a newer timestamp does not match the
     older (ts, id) cursor anchor and jump back to the front. *)
  let r2_reregistered = (500.0, "r2") in
  let rereg =
    ok_conn "re-registered anchor"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~first:2 ~after:end_c1
         [ r2_reregistered; r4; r3; r1 ])
  in
  Alcotest.(check (list string)) "re-registered anchor resumes at r1" [ "r1" ]
    (node_ids rereg);
  Alcotest.(check bool) "re-registered anchor has_prev" true
    rereg.page_info.has_previous_page;
  Alcotest.(check bool) "re-registered anchor has_next" false
    rereg.page_info.has_next_page;

  (* Combined first + last computes has_previous_page against cursor-filtered
     length (Relay Spec §4.2.1), matching Graphql_relay_connection.slice. *)
  let r5 = (500.0, "r5") in
  let fl_items = [ r5; r4; r3; r2; r1 ] in
  let fl_eq =
    ok_conn "first=2 last=2 on 5 items"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~first:2 ~last:2 fl_items)
  in
  Alcotest.(check (list string)) "first=2 last=2 ids" [ "r5"; "r4" ]
    (node_ids fl_eq);
  Alcotest.(check bool) "first=2 last=2 has_prev (filtered_len=5 > 2)" true
    fl_eq.page_info.has_previous_page;
  Alcotest.(check bool) "first=2 last=2 has_next (filtered_len=5 > 2)" true
    fl_eq.page_info.has_next_page;
  let fl_all =
    ok_conn "first=2 last=5 on 5 items"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~first:2 ~last:5 fl_items)
  in
  Alcotest.(check (list string)) "first=2 last=5 ids" [ "r5"; "r4" ]
    (node_ids fl_all);
  Alcotest.(check bool) "first=2 last=5 has_prev (filtered_len=5 not > 5)" false
    fl_all.page_info.has_previous_page;
  Alcotest.(check bool) "first=2 last=5 has_next (filtered_len=5 > 2)" true
    fl_all.page_info.has_next_page;

  (* The producer may have to compute expensive payloads. Neither the
     upper anchor nor a discarded front edge belongs to the returned page. *)
  let encoded = ref [] in
  let observed_codec =
    { codec with encode_key = (fun key ->
        encoded := snd key :: !encoded;
        codec.encode_key key) }
  in
  let middle =
    ok_conn "bounded keyset"
      (Conn.slice_by_key ~codec:observed_codec ~key_of:Fun.id
         ~after:(Conn.encode_key_cursor codec r5)
         ~before:(Conn.encode_key_cursor codec r1) ~first:2 ~last:1 fl_items)
  in
  Alcotest.(check (list string)) "bounded page" [ "r3" ] (node_ids middle);
  Alcotest.(check (list string)) "only returned edges are encoded"
    (node_ids middle) (List.rev !encoded);
  let zero =
    ok_conn "empty keyset page"
      (Conn.slice_by_key ~codec ~key_of:Fun.id ~first:0 fl_items)
  in
  Alcotest.(check bool) "zero page has more" true zero.page_info.has_next_page;
  Alcotest.(check (option string)) "zero page has no cursor" None zero.page_info.end_cursor;

  (* Malformed cursors, non-canonical Base64/hex, NaN/Inf, negative bounds *)
  let assert_invalid_arg label f =
    match f () with
    | _ -> Alcotest.failf "%s: expected Invalid_argument" label
    | exception Invalid_argument _ -> ()
  in
  assert_invalid_arg "empty key_codec prefix" (fun () ->
      Conn.encode_key_cursor (make_codec "") r1);
  assert_invalid_arg "colon key_codec prefix" (fun () ->
      Conn.encode_key_cursor (make_codec "A:B") r1);
  let valid_r1 = Conn.encode_key_cursor codec r1 in
  let unpadded =
    let len = String.length valid_r1 in
    if len > 0 && valid_r1.[len - 1] = '=' then String.sub valid_r1 0 (len - 1)
    else valid_r1 ^ "="
  in
  List.iter
    (fun (label, bad_cursor) ->
      assert_err ("decode " ^ label) (Conn.decode_key_cursor codec bad_cursor);
      assert_err ("slice after " ^ label)
        (Conn.slice_by_key ~codec ~key_of:Fun.id ~after:bad_cursor [ r1 ]);
      assert_err ("slice before " ^ label)
        (Conn.slice_by_key ~codec ~key_of:Fun.id ~before:bad_cursor [ r1 ]))
    [
      ("wrong prefix", Conn.encode_key_cursor other_codec r1);
      ("bad base64", "%%%");
      ("non-canonical base64 padding", unpadded);
      ("missing separator", Base64.encode_string "RunNoColon");
      ("short hex", Base64.encode_string "Run:405900000000000:r1");
      ("uppercase hex", Base64.encode_string "Run:405900000000000A:r1");
      ("NaN float bits", Base64.encode_string "Run:7ff8000000000000:r1");
      ("+Inf float bits", Base64.encode_string "Run:7ff0000000000000:r1");
      ("-Inf float bits", Base64.encode_string "Run:fff0000000000000:r1");
      ("-0.0 float bits", Base64.encode_string "Run:8000000000000000:r1");
      ("empty key id", Base64.encode_string "Run:4059000000000000:");
    ];
  assert_err "negative first"
    (Conn.slice_by_key ~codec ~key_of:Fun.id ~first:(-1) [ r1 ]);
  assert_err "negative last"
    (Conn.slice_by_key ~codec ~key_of:Fun.id ~last:(-1) [ r1 ])

(* 9. Non-empty E2E pagination across all 4 connections + truncation boundary *)
let test_relay_connections_nonempty_e2e () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let ok_or_fail label = function
    | Ok v -> v
    | Error msg -> Alcotest.failf "%s: %s" label msg
  in
  let run_ok ?read_cache_stats ?variables_json query =
    let resp =
      Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
        ?read_cache_stats ?variables_json ~query ()
    in
    Alcotest.(check bool) "HTTP 200 OK" true (resp.status = `OK);
    Yojson.Safe.from_string resp.body
  in

  (* 9a. verificationRuns.runsConnection with prepend between pages *)
  let module Vrr = Masc.Verification_run_registry in
  let vr_reg = Vrr.global () in
  let reg_vr id started_at =
    Vrr.register_running vr_reg ~verification_id:id ~task_id:("task-" ^ id)
      ~producer:"keeper-relay" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
      ~authority_actor:"verifier-relay" ~started_at
  in
  reg_vr "relay-vr-1" 1800000100.0;
  reg_vr "relay-vr-2" 1800000200.0;
  reg_vr "relay-vr-3" 1800000300.0;
  let vr_query =
    {|query VrPage($first: Int, $after: String) {
        verificationRuns {
          __typename
          ... on VerificationRunsSnapshot {
          runsConnection(first: $first, after: $after) {
            totalCount
            pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
            edges { cursor node { verificationId startedAt } }
          }
          }
        }
      }|}
  in
  let vr_p1 =
    run_ok ~variables_json:(`Assoc [ ("first", `Int 2) ]) vr_query
    |> member "data" |> member "verificationRuns" |> member "runsConnection"
  in
  let vr_ids conn =
    conn |> member "edges" |> to_list
    |> List.map (fun e -> e |> member "node" |> member "verificationId" |> to_string)
  in
  Alcotest.(check int) "vr p1 totalCount" 3 (vr_p1 |> member "totalCount" |> to_int);
  Alcotest.(check (list string)) "vr p1 ids" [ "relay-vr-3"; "relay-vr-2" ]
    (vr_ids vr_p1);
  Alcotest.(check bool) "vr p1 hasNextPage" true
    (vr_p1 |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  let vr_end_c1 = vr_p1 |> member "pageInfo" |> member "endCursor" |> to_string in
  (* Register newer run r4 before fetching page 2 *)
  reg_vr "relay-vr-4" 1800000400.0;
  let vr_p2 =
    run_ok
      ~variables_json:
        (`Assoc [ ("first", `Int 2); ("after", `String vr_end_c1) ])
      vr_query
    |> member "data" |> member "verificationRuns" |> member "runsConnection"
  in
  Alcotest.(check int) "vr p2 totalCount" 4 (vr_p2 |> member "totalCount" |> to_int);
  Alcotest.(check (list string)) "vr p2 ids no duplicate r2" [ "relay-vr-1" ]
    (vr_ids vr_p2);
  Alcotest.(check bool) "vr p2 hasNextPage" false
    (vr_p2 |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  Alcotest.(check bool) "vr p2 hasPreviousPage" true
    (vr_p2 |> member "pageInfo" |> member "hasPreviousPage" |> to_bool);
  (* Re-registering relay-vr-2 at a newer started_at must not match the old
     (1800000200.0, "relay-vr-2") cursor and jump back to the front. *)
  reg_vr "relay-vr-2" 1800000500.0;
  let vr_p2_rereg =
    run_ok
      ~variables_json:
        (`Assoc [ ("first", `Int 2); ("after", `String vr_end_c1) ])
      vr_query
    |> member "data" |> member "verificationRuns" |> member "runsConnection"
  in
  Alcotest.(check (list string))
    "vr p2 after re-registering r2 does not jump back to front" [ "relay-vr-1" ]
    (vr_ids vr_p2_rereg);
  Alcotest.(check bool) "vr p2 rereg hasNextPage" false
    (vr_p2_rereg |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  Alcotest.(check bool) "vr p2 rereg hasPreviousPage" true
    (vr_p2_rereg |> member "pageInfo" |> member "hasPreviousPage" |> to_bool);
  (* The registry prepends the latest registration at an equal time.
     Replacing the first edge must not strand its sibling on page two. *)
  reg_vr "relay-vr-z" 1800000600.0;
  reg_vr "relay-vr-a" 1800000600.0;
  let vr_page variables =
    run_ok ~variables_json:(`Assoc variables) vr_query
    |> member "data" |> member "verificationRuns" |> member "runsConnection"
  in
  let tie = vr_page [ "first", `Int 1 ] in
  Alcotest.(check (list string)) "verification tie uses the cursor order"
    [ "relay-vr-z" ] (vr_ids tie);
  let anchor = tie |> member "pageInfo" |> member "endCursor" in
  reg_vr "relay-vr-z" 1800000700.0;
  Alcotest.(check (list string)) "verification sibling survives anchor replacement"
    [ "relay-vr-a" ] (vr_ids (vr_page [ "first", `Int 1; "after", anchor ]));
  let vr_bad =
    run_ok
      ~variables_json:
        (`Assoc
          [
            ( "after",
              `String
                (Base64.encode_string "VerificationRun:7ff8000000000000:nan") );
          ])
      vr_query
  in
  Alcotest.(check bool) "vr NaN cursor rejected" true
    (List.length (vr_bad |> member "errors" |> to_list) >= 1);

  (* 9b. goalVerificationRuns.rowsConnection across Review + Scan_skipped union members *)
  let module Gvrr = Masc.Goal_verification_run_registry in
  let gvr_reg = Gvrr.global () in
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Verified"))
  in
  let criterion =
    Goal_store.Criterion
      { revision = "r1"; title = "Goal"; measure; procedure = "Verify" }
  in
  let skipped started_at =
    Gvrr.record_scan_skipped gvr_reg ~run_id:"relay-gvr-skipped" ~started_at
      ~unavailable:
        {
          Goal_store.file = "goals.json";
          reason =
            Goal_store.Schema_rejected { field = "status"; detail = "forbidden" };
          mirror = Goal_store.Mirror_absent;
          reset_step = Goal_store.Repair_field "status";
        }
  in
  skipped 1800001000.0;
  Gvrr.register_running gvr_reg ~run_id:"relay-gvr-review" ~goal_id:"goal-relay"
    ~request_id:"req-relay" ~criterion ~review_kind:Gvrr.Proof
    ~authority_actor:"goal-bot" ~started_at:1800001000.0;
  let gvr_query =
    {|query GvrPage($first: Int, $after: String) {
        goalVerificationRuns {
          rowsConnection(first: $first, after: $after) {
            totalCount
            pageInfo { hasNextPage hasPreviousPage endCursor }
            edges {
              cursor
              node {
                __typename
                ... on GoalVerificationReviewRun { runId goalId }
                ... on GoalVerificationScanSkipped { runId unavailable { file } }
              }
            }
          }
        }
      }|}
  in
  let gvr_p1 =
    run_ok ~variables_json:(`Assoc [ ("first", `Int 1) ]) gvr_query
    |> member "data" |> member "goalVerificationRuns" |> member "rowsConnection"
  in
  Alcotest.(check int) "gvr p1 totalCount" 2
    (gvr_p1 |> member "totalCount" |> to_int);
  let gvr_e1 = List.hd (gvr_p1 |> member "edges" |> to_list) in
  Alcotest.(check string) "gvr p1 typename" "GoalVerificationScanSkipped"
    (gvr_e1 |> member "node" |> member "__typename" |> to_string);
  Alcotest.(check string) "gvr p1 runId" "relay-gvr-skipped"
    (gvr_e1 |> member "node" |> member "runId" |> to_string);
  Alcotest.(check bool) "gvr p1 hasNextPage" true
    (gvr_p1 |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  let gvr_c1 = gvr_p1 |> member "pageInfo" |> member "endCursor" |> to_string in
  skipped 1800001001.0;
  let gvr_p2 =
    run_ok
      ~variables_json:
        (`Assoc [ ("first", `Int 2); ("after", `String gvr_c1) ])
      gvr_query
    |> member "data" |> member "goalVerificationRuns" |> member "rowsConnection"
  in
  let gvr_e2_list = gvr_p2 |> member "edges" |> to_list in
  Alcotest.(check int) "gvr p2 edge count" 1 (List.length gvr_e2_list);
  let gvr_e2 = List.hd gvr_e2_list in
  Alcotest.(check string) "gvr p2 typename" "GoalVerificationReviewRun"
    (gvr_e2 |> member "node" |> member "__typename" |> to_string);
  Alcotest.(check string) "gvr p2 runId" "relay-gvr-review"
    (gvr_e2 |> member "node" |> member "runId" |> to_string);
  Alcotest.(check string) "gvr p2 goalId" "goal-relay"
    (gvr_e2 |> member "node" |> member "goalId" |> to_string);
  Alcotest.(check bool) "gvr p2 hasNextPage" false
    (gvr_p2 |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  Alcotest.(check bool) "gvr p2 hasPreviousPage" true
    (gvr_p2 |> member "pageInfo" |> member "hasPreviousPage" |> to_bool);

  (* 9c. harnessHealth.recentVerdictsConnection with seeded JSONL verdicts *)
  let module Calibration = Masc.Eval_calibration in
  let module Review = Masc.Task.Anti_rationalization in
  let record_test_verdict task_id agent_name =
    let req : Review.review_request =
      {
        task_title = "Title " ^ task_id;
        task_description = "desc";
        task_id;
        completion_notes = "notes " ^ task_id;
        agent_name;
        evidence_refs = [];
        evidence_images = [];
      }
    in
    let result : Review.review_result =
      {
        verdict = Some (Review.Approve ("ok " ^ task_id));
        evaluator_runtime = "judge-relay";
        generator_runtime = Some "prod-relay";
        evaluator_execution = None;
        gate = Review.Structured_tool;
        fallback_reason = None;
        retryable_runtimes = [];
        model_absent_runtimes = [];
      }
    in
    Calibration.record_verdict ~base_path ~task_id ~req ~result ()
  in
  record_test_verdict "task-hv-1" "agent-a";
  record_test_verdict "task-hv-2" "agent-b";
  record_test_verdict "task-hv-3" "agent-c";
  Graphql_api.invalidate_harness_health_cache ~base_path ();
  let hv_query =
    {|query HvPage($first: Int, $after: String) {
        harnessHealth {
          recentVerdictsConnection(first: $first, after: $after) {
            totalCount
            pageInfo { hasNextPage hasPreviousPage endCursor }
            edges { cursor node { taskId agentName decision } }
          }
        }
      }|}
  in
  let hv_p1 =
    run_ok ~variables_json:(`Assoc [ ("first", `Int 1) ]) hv_query
    |> member "data" |> member "harnessHealth"
    |> member "recentVerdictsConnection"
  in
  Alcotest.(check int) "hv p1 totalCount" 3
    (hv_p1 |> member "totalCount" |> to_int);
  let hv_p1_ids =
    hv_p1 |> member "edges" |> to_list
    |> List.map (fun e -> e |> member "node" |> member "taskId" |> to_string)
  in
  Alcotest.(check int) "hv p1 edge count" 1 (List.length hv_p1_ids);
  Alcotest.(check bool) "hv p1 hasNextPage" true
    (hv_p1 |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  let hv_c1 = hv_p1 |> member "pageInfo" |> member "endCursor" |> to_string in
  let hv_p2 =
    run_ok
      ~variables_json:
        (`Assoc [ ("first", `Int 5); ("after", `String hv_c1) ])
      hv_query
    |> member "data" |> member "harnessHealth"
    |> member "recentVerdictsConnection"
  in
  let hv_p2_ids =
    hv_p2 |> member "edges" |> to_list
    |> List.map (fun e -> e |> member "node" |> member "taskId" |> to_string)
  in
  Alcotest.(check int) "hv p2 edge count" 2 (List.length hv_p2_ids);
  Alcotest.(check bool) "hv p2 hasNextPage" false
    (hv_p2 |> member "pageInfo" |> member "hasNextPage" |> to_bool);
  Alcotest.(check bool) "hv p2 hasPreviousPage" true
    (hv_p2 |> member "pageInfo" |> member "hasPreviousPage" |> to_bool);
  Alcotest.(check (list string)) "hv combined taskIds match all 3"
    [ "task-hv-1"; "task-hv-2"; "task-hv-3" ]
    (List.sort String.compare (hv_p1_ids @ hv_p2_ids));
  let hv_bad =
    run_ok
      ~variables_json:
        (`Assoc
          [
            ("after", `String (Base64.encode_string "HarnessVerdict:not-json"));
          ])
      hv_query
  in
  Alcotest.(check bool) "hv malformed cursor rejected" true
    (List.length (hv_bad |> member "errors" |> to_list) >= 1);

  (* 9d. cacheStats.entriesConnection across the 50-entry truncation boundary *)
  let cache_boundary_query =
    {|query CacheBoundary($first: Int, $after: String) {
        cacheStats {
          entries
          entriesTruncatedTo
          entriesConnection(first: $first, after: $after) {
            totalCount
            pageInfo { hasNextPage hasPreviousPage endCursor }
            edges {
              cursor
              node {
                __typename
                ... on DashboardCacheReadyEntry { key }
                ... on DashboardCacheComputingEntry { key }
              }
            }
          }
        }
      }|}
  in
  let cache_keys conn =
    conn |> member "edges" |> to_list
    |> List.map (fun e -> e |> member "node" |> member "key" |> to_string)
  in
  Fun.protect
    ~finally:(fun () -> Dashboard_cache.invalidate_all ())
    (fun () ->
      Dashboard_cache.invalidate_all ();
      let fill_entry i ttl =
        let key = Printf.sprintf "relay-cache-%03d" i in
        ignore
          (Dashboard_cache.get_or_compute key ~ttl
             (Pool_work.cpu ~name:"test_relay_cache_boundary" (fun () ->
                  `Assoc [])))
      in
      (* Separate TTL tiers well beyond Dashboard_cache.jittered_ttl so that
         adding 5 short-TTL entries deterministically truncates 000..004. *)
      for i = 0 to 49 do
        let ttl = if i < 5 then 10000.0 else 100.0 in
        fill_entry i ttl
      done;
      let snap1 =
        run_ok ~read_cache_stats:Dashboard_cache.stats_snapshot
          ~variables_json:(`Assoc [ ("first", `Int 10) ])
          cache_boundary_query
        |> member "data" |> member "cacheStats"
      in
      let c1 = snap1 |> member "entriesConnection" in
      Alcotest.(check int) "cache 50 entries" 50
        (snap1 |> member "entries" |> to_int);
      Alcotest.(check int) "cache 50 totalCount" 50
        (c1 |> member "totalCount" |> to_int);
      let expected_p1 =
        List.init 10 (fun i -> Printf.sprintf "relay-cache-%03d" i)
      in
      Alcotest.(check (list string)) "cache p1 ascending keys" expected_p1
        (cache_keys c1);
      let end_cursor =
        c1 |> member "pageInfo" |> member "endCursor" |> to_string
      in
      (* Add 5 more entries with short TTL so Dashboard_cache.stats_snapshot
         crosses the 50-entry truncation threshold and switches internal sort
         order from SMap ascending key to ascending ttl_remaining_ms. *)
      for i = 50 to 54 do
        fill_entry i 10.0
      done;
      let snap2 =
        run_ok ~read_cache_stats:Dashboard_cache.stats_snapshot
          ~variables_json:
            (`Assoc [ ("first", `Int 10); ("after", `String end_cursor) ])
          cache_boundary_query
        |> member "data" |> member "cacheStats"
      in
      let c2 = snap2 |> member "entriesConnection" in
      Alcotest.(check int) "cache 55 store entries" 55
        (snap2 |> member "entries" |> to_int);
      Alcotest.(check int) "cache 55 truncated totalCount" 50
        (c2 |> member "totalCount" |> to_int);
      let expected_p2 =
        List.init 10 (fun i -> Printf.sprintf "relay-cache-%03d" (i + 10))
      in
      Alcotest.(check (list string))
        "cache p2 continues ascending across 50-entry boundary" expected_p2
        (cache_keys c2);
      Alcotest.(check bool) "cache p2 hasPreviousPage" true
        (c2 |> member "pageInfo" |> member "hasPreviousPage" |> to_bool);
      Alcotest.(check bool) "cache p2 hasNextPage" true
        (c2 |> member "pageInfo" |> member "hasNextPage" |> to_bool));

  (* 9e. Introspection descriptions document windowed totalCount semantics *)
  let desc_query =
    {|{
        conn: __type(name: "DashboardCacheEntryConnection") {
          fields { name description }
        }
        stats: __type(name: "DashboardCacheStats") {
          fields { name description }
        }
      }|}
  in
  let desc_data = run_ok desc_query |> member "data" in
  let find_desc type_key field_name =
    desc_data |> member type_key |> member "fields" |> to_list
    |> List.find (fun f -> String.equal (f |> member "name" |> to_string) field_name)
    |> member "description"
  in
  Alcotest.(check bool) "DashboardCacheEntryConnection.totalCount has description"
    true
    (match find_desc "conn" "totalCount" with
     | `String s -> String.length s > 0
     | _ -> false);
  Alcotest.(check bool) "DashboardCacheStats.entriesConnection has description"
    true
    (match find_desc "stats" "entriesConnection" with
     | `String s -> String.length s > 0
     | _ -> false)

let () =
  Alcotest.run "graphql_spec_validation"
    [
      ( "spec_validation",
        [
          Alcotest.test_case "section 5 document validation rules" `Quick
            test_section_5_validation_rules;
          Alcotest.test_case "introspection meta-type validation" `Quick
            test_introspection_meta_validation;
          Alcotest.test_case "execution preserves operation names, fragments and directives"
            `Quick test_operation_execution;
          Alcotest.test_case "section 6.1.2 variable coercion" `Quick
            test_section_6_variable_coercion;
          Alcotest.test_case "field_permissions introspection coverage" `Quick
            test_field_permissions_introspection_coverage;
          Alcotest.test_case "handle_request envelope validation" `Quick
            test_handle_request_envelope;
        ] );
      ( "relay_connections",
        [
          Alcotest.test_case "Graphql_relay_connection unit spec" `Quick
            test_relay_connection_unit;
          Alcotest.test_case "Graphql_relay_connection keyset unit spec" `Quick
            test_relay_connection_keyset_unit;
          Alcotest.test_case "4 additive connection fields e2e" `Quick
            test_relay_connections_e2e;
          Alcotest.test_case "4 additive connection fields non-empty e2e" `Quick
            test_relay_connections_nonempty_e2e;
        ] );
    ]
