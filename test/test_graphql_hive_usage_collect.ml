(* Layer 3 of RFC the-registry-knows-who-reads-each-field (§3.4, "세는 것"):
   which requests through Masc_test_graphql.handle_query_http hand a usage record
   to the installed sink. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Report = Graphql_hive_usage_report

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_hive_usage_collect_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let rec remove path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Unix.unlink path
;;

let member key = function
  | `Assoc fields -> List.assoc key fields
  | _ -> Alcotest.failf "no %s" key
;;

(* The map entry's fields and the operation's errorsTotal. *)
let read record =
  let body = Yojson.Safe.from_string (Report.body [ record ]) in
  let fields =
    match member "map" body with
    | `Assoc [ (_, entry) ] -> Yojson.Safe.Util.(convert_each to_string (member "fields" entry))
    | _ -> Alcotest.fail "one entry"
  in
  let errors =
    match member "operations" body with
    | `List [ op ] -> Yojson.Safe.Util.to_int (member "errorsTotal" (member "execution" op))
    | _ -> Alcotest.fail "one operation"
  in
  fields, errors
;;

(* The operation's metadata.client, when the record has one. *)
let client_of record =
  match member "operations" (Yojson.Safe.from_string (Report.body [ record ])) with
  | `List [ `Assoc op ] ->
    (match List.assoc_opt "metadata" op with
     | None -> None
     | Some metadata ->
       let client = member "client" metadata in
       Some
         ( Yojson.Safe.Util.to_string (member "name" client)
         , Yojson.Safe.Util.to_string (member "version" client) ))
  | _ -> Alcotest.fail "one operation"
;;

let test_which_requests_count () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove base_path)
    (fun () ->
       let config = Workspace_utils.default_config base_path in
       ignore (Workspace.init config ~agent_name:None);
       let caller = Masc_test_deps.operator_caller () in
       let observations = ref [] in
       Graphql_api.install_usage_sink ~client_max_bytes:16 (fun observation ->
         observations := observation :: !observations);
       let entries = Graphql_api.usage_entries () in
       let ask ?variables_json ?operation_name query =
         ignore
           (Masc_test_graphql.handle_query_http ~config ~caller ~allow_mutations:false ?variables_json
              ?operation_name ~query ())
       in
       (* The sink only queues; records are made later, as the sending fiber
          does. *)
       let taken () =
         let all = List.rev !observations in
         observations := [];
         List.map
           (fun observation ->
              match Graphql_api.usage_record entries observation with
              | Some record -> read record
              | None -> Alcotest.fail "no record")
           all
       in
       ask "{ __typename }";
       (match taken () with
        | [ (fields, 0) ] ->
          Alcotest.(check bool) "coordinate" true (List.mem "Query.__typename" fields)
        | got -> Alcotest.failf "one clean record, got %d" (List.length got));
       ask "{";
       ask "{ noSuchField }";
       ask ~variables_json:(`String "x") "{ __typename }";
       Alcotest.(check int) "parse, validation and variable-shape refusals: none" 0
         (List.length (taken ()));
       let typed = "query Q($n: String!) { __type(name: $n) { name } }" in
       ask ~variables_json:(`Assoc [ "n", `Int 5 ]) typed;
       (match taken () with
        | [ (_, errors) ] -> Alcotest.(check int) "a coercion failure counts with its error" 1 errors
        | got -> Alcotest.failf "one record for the coercion failure, got %d" (List.length got));
       ask ~variables_json:(`Assoc [ "n", `String "Query" ]) ~operation_name:"Q" typed;
       Alcotest.(check (list int)) "weight: the text, the operation name and the set variable's name"
         [ String.length typed + String.length "Q" + String.length "n" ]
         (List.map Graphql_api.usage_weight !observations);
       (match taken () with
        | [ (fields, 0) ] ->
          Alcotest.(check bool) "a set variable gives !" true
            (List.mem "Query.__type.name!" fields)
        | got -> Alcotest.failf "one clean record, got %d" (List.length got));
       (* Two requests with the same text, in two strings: the second keeps
          the validation cache's copy, not its own. *)
       let fresh () = String.concat "" [ "query Shared { __"; "typename }" ] in
       let first = fresh () and second = fresh () in
       ask first;
       ask second;
       (match List.rev !observations with
        | [ a; b ] ->
          Alcotest.(check bool) "same text shared" true
            (Graphql_api.usage_query a == Graphql_api.usage_query b);
          Alcotest.(check bool) "not the second request's own string" false
            (Graphql_api.usage_query b == second)
        | got -> Alcotest.failf "two observations, got %d" (List.length got));
       observations := [];
       (* Both handlers hand the client their headers named to the record.
          The sink's bound decides which client the headers give. *)
       let headers name =
         [ "x-graphql-client-name", name; "x-graphql-client-version", "c0ffee/clean" ]
       in
       let client_of_headers headers =
         Graphql_api.usage_client_of_headers (fun key -> List.assoc_opt key headers)
       in
       Alcotest.(check bool) "a name over the sink's bound gives no client" true
         (Option.is_none (client_of_headers (headers (String.make 17 'n'))));
       let client =
         match client_of_headers (headers "masc-tui") with
         | Some client -> client
         | None -> Alcotest.fail "the headers name a client"
       in
       ignore
         (Masc_test_graphql.handle_query_http ~config ~caller ~usage_client:client ~allow_mutations:false
            ~query:"{ __typename }" ());
       ignore
         (Masc_test_graphql.handle_request_http ~config ~caller ~usage_client:client
            ~find_document:(fun id -> Alcotest.failf "this request names no document id: %s" id)
            {|{"query":"{ __typename }"}|});
       ask "{ __typename }";
       let clients =
         List.rev_map
           (fun observation ->
              match Graphql_api.usage_record entries observation with
              | Some record -> client_of record
              | None -> Alcotest.fail "no record")
           !observations
       in
       Alcotest.(check (list (option (pair string string))))
         "GET and POST carry the client; no client, no metadata"
         [ Some ("masc-tui", "c0ffee/clean"); Some ("masc-tui", "c0ffee/clean"); None ]
         clients;
       (* The buffer weighs the client with the document. *)
       Alcotest.(check (list int)) "weight"
         [ 14 + 8 + 12; 14 + 8 + 12; 14 ]
         (List.rev_map Graphql_api.usage_weight !observations);
       observations := [];
       ignore
         (Masc_test_graphql.handle_query_http ~config ~caller ~document_id:"app~v~hash"
            ~allow_mutations:false ~query:"{ __typename }" ());
       Alcotest.(check (list int)) "weight with a document id" [ 14 + 10 ]
         (List.map Graphql_api.usage_weight !observations);
       observations := [];
       Graphql_api.remove_usage_sink ();
       ask "{ __typename }";
       Alcotest.(check int) "no sink, no observation" 0 (List.length !observations);
       Alcotest.(check bool) "no sink, no client" true
         (Option.is_none (client_of_headers (headers "masc-tui"))))
;;

let () =
  Alcotest.run "graphql_hive_usage_collect"
    [ "count", [ Alcotest.test_case "which requests count" `Quick test_which_requests_count ] ]
;;
