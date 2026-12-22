(* Stage 3a of RFC the-registry-knows-who-reads-each-field (§3.4): for each
   fixture document, the normalized text and, per variables, the coordinate
   set must equal what Hive's own code produced for the same schema.
   scripts/graphql-hive-usage-reference/generate.mjs wrote the fixtures once
   with @graphql-hive/core; this test reads them and runs no Node. *)

let fixture_dir = "fixtures/graphql_hive_usage"

(* The version the RFC names. Regenerating with another one fails here until
   the RFC and this constant move together. *)
let reference_package = "@graphql-hive/core"
let reference_version = "0.24.0"

type expected =
  | Coordinates of string list
  | Reference_threw of string

type run = {
  variables : Yojson.Safe.t;
  expected : expected;
}

type document = {
  name : string;
  text : string;
  normalized : string;
  runs : run list;
}

let member key (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
      (match List.assoc_opt key fields with
       | Some value -> value
       | None -> Alcotest.failf "fixture object has no %S" key)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Alcotest.failf "fixture value for %S is not an object" key

let to_string what (json : Yojson.Safe.t) =
  match json with
  | `String s -> s
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
      Alcotest.failf "fixture %s is not a string" what

let to_list what (json : Yojson.Safe.t) =
  match json with
  | `List items -> items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
      Alcotest.failf "fixture %s is not a list" what

let run_of_json (json : Yojson.Safe.t) =
  let variables = member "variables" json in
  let expected =
    match json with
    | `Assoc fields when List.mem_assoc "error" fields ->
        Reference_threw (to_string "error" (member "error" json))
    | `Assoc _ ->
        Coordinates
          (List.map (to_string "coordinate") (to_list "coordinates" (member "coordinates" json)))
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        Alcotest.fail "fixture run is not an object"
  in
  { variables; expected }

let document_of_json json =
  {
    name = to_string "name" (member "name" json);
    text = to_string "document" (member "document" json);
    normalized = to_string "normalized" (member "normalized" json);
    runs = List.map run_of_json (to_list "runs" (member "runs" json));
  }

let read_fixture file =
  let json =
    In_channel.with_open_bin (Filename.concat fixture_dir file) In_channel.input_all
    |> Yojson.Safe.from_string
  in
  let reference = member "reference" json in
  let schema =
    Yojson.Safe.to_basic (member "schema" json)
    |> Masc.Graphql_schema_meta.of_introspection_response
    |> Masc.Graphql_schema_meta.coordinate_schema
  in
  ( to_string "reference package" (member "package" reference),
    to_string "reference version" (member "version" reference),
    schema,
    List.map document_of_json (to_list "documents" (member "documents" json)) )

let request_variables (json : Yojson.Safe.t) =
  match json with
  | `Null -> []
  | `Assoc bindings -> bindings
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Alcotest.fail "fixture variables are neither an object nor null"

let check_document schema document () =
  let parsed =
    match Graphql_parser.parse document.text with
    | Ok parsed -> parsed
    | Error message -> Alcotest.failf "graphql_parser rejects the document: %s" message
  in
  Alcotest.(check string) "normalized" document.normalized
    (Graphql_hive_normalize.document parsed);
  List.iter
    (fun run ->
      let label = "variables " ^ Yojson.Safe.to_string run.variables in
      let variables = Graphql_hive_coordinates.variables (request_variables run.variables) in
      match run.expected, Graphql_hive_coordinates.collect schema variables parsed with
      | Coordinates expected, Ok actual ->
          Alcotest.(check (list string)) label (List.sort_uniq String.compare expected) actual
      | Reference_threw _, Error _ -> ()
      | Coordinates _, Error error ->
          Alcotest.failf "%s: %s" label (Graphql_hive_coordinates.error_to_string error)
      | Reference_threw message, Ok actual ->
          Alcotest.failf "%s: the reference threw %S, this gave %d coordinates" label message
            (List.length actual))
    document.runs

let suite file =
  let package, version, schema, documents = read_fixture file in
  let provenance () =
    Alcotest.(check string) "reference package" reference_package package;
    Alcotest.(check string) "reference version" reference_version version;
    Alcotest.(check bool) "has documents" true (documents <> []);
    List.iter
      (fun d -> Alcotest.(check bool) (d.name ^ " has runs") true (d.runs <> []))
      documents
  in
  ( Filename.remove_extension file,
    Alcotest.test_case "made by the pinned reference" `Quick provenance
    :: List.map
         (fun document -> Alcotest.test_case document.name `Quick (check_document schema document))
         documents )

let parse text =
  match Graphql_parser.parse text with
  | Ok document -> document
  | Error message -> Alcotest.fail message

(* The reference reads variables that JSON.parse built, where a repeated key
   keeps its last value. The fixtures are JSON objects and cannot repeat a
   key, so this case is written here. *)
let repeated_variable () =
  let schema =
    Graphql_hive_coordinates.schema ~query:(Some "Query") ~mutation:None ~subscription:None
      [ ("ID", Scalar);
        ( "Query",
          Object
            [ { field_name = "node";
                arguments = [ { input_name = "id"; input_type = Named "ID" } ];
                field_type = Named "ID" } ] ) ]
  in
  let document = parse "query N($id: ID) { node(id: $id) }" in
  let set bindings =
    match
      Graphql_hive_coordinates.collect schema (Graphql_hive_coordinates.variables bindings) document
    with
    | Ok coordinates -> List.mem "Query.node.id!" coordinates
    | Error error -> Alcotest.fail (Graphql_hive_coordinates.error_to_string error)
  in
  Alcotest.(check bool) "null last" false (set [ ("id", `String "a"); ("id", `Null) ]);
  Alcotest.(check bool) "value last" true (set [ ("id", `Null); ("id", `String "a") ])

(* lodash.sortby 4.7.0 puts a node with no name after the named ones of its
   kind. A document Graphql_schema_meta accepts never mixes an anonymous
   operation with named ones, so no fixture has this order. *)
let unnamed_operation_sorts_last () =
  Alcotest.(check string) "normalized" "query A{ping}query B{ping}{status}"
    (Graphql_hive_normalize.document (parse "query B{ping}{status}query A{ping}"))

(* The masc server runs graphql 0.14, whose __schema.types has no [__*]
   type, so Graphql_schema_meta adds its own. That path, not the fixtures'
   graphql-js meta types, is the one production takes. *)
let built_in_introspection_types () =
  let introspection : Yojson.Basic.t =
    `Assoc
      [ ( "data",
          `Assoc
            [ ( "__schema",
                `Assoc
                  [ ("queryType", `Assoc [ ("name", `String "Query") ]);
                    ( "types",
                      `List
                        [ `Assoc
                            [ ("kind", `String "OBJECT");
                              ("name", `String "Query");
                              ( "fields",
                                `List
                                  [ `Assoc
                                      [ ("name", `String "ping");
                                        ("args", `List []);
                                        ( "type",
                                          `Assoc
                                            [ ("kind", `String "SCALAR");
                                              ("name", `String "Boolean") ] ) ] ] ) ] ] ) ] ) ] ) ]
  in
  let schema =
    Masc.Graphql_schema_meta.of_introspection_response introspection
    |> Masc.Graphql_schema_meta.coordinate_schema
  in
  let actual =
    match
      Graphql_hive_coordinates.collect schema
        (Graphql_hive_coordinates.variables [])
        (parse "{ __schema { directives { locations } } }")
    with
    | Ok coordinates -> coordinates
    | Error error -> Alcotest.fail (Graphql_hive_coordinates.error_to_string error)
  in
  Alcotest.(check (list string)) "coordinates"
    [ "Query.__schema";
      "__Directive.locations";
      "__DirectiveLocation.FIELD";
      "__DirectiveLocation.FRAGMENT_DEFINITION";
      "__DirectiveLocation.FRAGMENT_SPREAD";
      "__DirectiveLocation.INLINE_FRAGMENT";
      "__DirectiveLocation.MUTATION";
      "__DirectiveLocation.QUERY";
      "__DirectiveLocation.SUBSCRIPTION";
      "__DirectiveLocation.VARIABLE_DEFINITION";
      "__Schema.directives" ]
    actual

let () =
  Alcotest.run "graphql_hive_usage"
    [ suite "synthetic.json";
      suite "dashboard.json";
      ( "variables",
        [ Alcotest.test_case "a repeated name keeps its last value" `Quick repeated_variable ] );
      ( "normalize",
        [ Alcotest.test_case "an unnamed operation sorts after named ones" `Quick
            unnamed_operation_sorts_last ] );
      ( "introspection",
        [ Alcotest.test_case "built-in meta types, as production has them" `Quick
            built_in_introspection_types ] ) ]
