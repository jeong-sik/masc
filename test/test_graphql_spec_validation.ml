(** GraphQL October 2021 §5 / §6.1.2 validation, introspection meta-type
    validation, field_permissions introspection coverage, and POST request
    envelope contract tests. *)

module Graphql_api = Masc.Graphql_api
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
    Graphql_api.handle_query ~config ~allow_mutations:false
      ~operation_name:"IntrospectionQuery" ~query:playground_introspection ()
  in
  Alcotest.(check bool) "Playground IntrospectionQuery executes OK" true
    (resp.status = `OK);
  let json = Yojson.Safe.from_string resp.body in
  Alcotest.(check bool) "Playground IntrospectionQuery has no errors" true
    (member "errors" json = `Null);
  Alcotest.(check string) "Playground IntrospectionQuery queryType.name" "Query"
    (json |> member "data" |> member "__schema" |> member "queryType"
     |> member "name" |> to_string)

(* 3. GraphQL October 2021 §6.1.2 runtime variable coercion *)
let test_section_6_variable_coercion () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let enum_query =
    "query Q($window: TaskLoopWindow!) { taskLoop(window: $window) { __typename } }"
  in
  (* Missing required non-null variable -> HTTP 200 with errors and no data *)
  let missing_resp =
    Graphql_api.handle_query ~config ~variables_json:(`Assoc [])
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
    Graphql_api.handle_query ~config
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
    Graphql_api.handle_query ~config ~variables_json:(`Assoc [])
      ~query:default_query ()
  in
  Alcotest.(check bool) "defaulted var succeeds" true
    (defaulted_resp.status = `OK);
  let defaulted_json = Yojson.Safe.from_string defaulted_resp.body in
  Alcotest.(check bool) "defaulted var has no errors" true
    (member "errors" defaulted_json = `Null);

  (* Extra undeclared runtime variable key is ignored per §6.1.2 *)
  let extra_resp =
    Graphql_api.handle_query ~config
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
  let resp = Graphql_api.handle_query ~config ~query () in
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
  List.iter
    (fun node_name ->
      Alcotest.(check bool)
        ("Node." ^ node_name ^ " registered in field_permissions")
        true (has_perm "Node" node_name))
    node_types

(* 5. POST /graphql request JSON envelope checks *)
let test_handle_request_envelope () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let assert_bad label body =
    let resp = Graphql_api.handle_request ~config body in
    Alcotest.(check bool)
      (label ^ " rejected with Bad_request")
      true (resp.status = `Bad_request)
  in
  assert_bad "array body" "[1, 2, 3]";
  assert_bad "string body" "\"hello\"";
  assert_bad "missing query" "{}";
  assert_bad "null query" {|{"query": null}|};
  assert_bad "non-string query" {|{"query": 42}|};
  assert_bad "non-string operationName"
    {|{"query": "{ __typename }", "operationName": 123}|};
  assert_bad "non-object extensions"
    {|{"query": "{ __typename }", "extensions": [1]}|};
  let ok_resp =
    Graphql_api.handle_request ~config
      {|{"query": "{ __typename }", "operationName": null, "extensions": null}|}
  in
  Alcotest.(check bool) "null operationName and extensions accepted" true
    (ok_resp.status = `OK);
  let ok_ext_resp =
    Graphql_api.handle_request ~config
      {|{"query": "{ __typename }", "extensions": {"persistedQuery": {"version": 1}}}|}
  in
  Alcotest.(check bool) "object extensions accepted" true
    (ok_ext_resp.status = `OK)

let () =
  Alcotest.run "graphql_spec_validation"
    [
      ( "spec_validation",
        [
          Alcotest.test_case "section 5 document validation rules" `Quick
            test_section_5_validation_rules;
          Alcotest.test_case "introspection meta-type validation" `Quick
            test_introspection_meta_validation;
          Alcotest.test_case "section 6.1.2 variable coercion" `Quick
            test_section_6_variable_coercion;
          Alcotest.test_case "field_permissions introspection coverage" `Quick
            test_field_permissions_introspection_coverage;
          Alcotest.test_case "handle_request envelope validation" `Quick
            test_handle_request_envelope;
        ] );
    ]
