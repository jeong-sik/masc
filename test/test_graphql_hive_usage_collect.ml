(* Layer 3 of RFC the-registry-knows-who-reads-each-field (§3.4, "세는 것"):
   which requests through Graphql_api.handle_query_http hand a usage record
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
       let records = ref [] in
       Graphql_api.install_usage_sink (fun record -> records := record :: !records);
       let ask ?variables_json query =
         ignore
           (Graphql_api.handle_query_http ~config ~caller ~allow_mutations:false ?variables_json
              ~query ())
       in
       let taken () =
         let all = List.rev !records in
         records := [];
         List.map read all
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
       ask ~variables_json:(`Assoc [ "n", `String "Query" ]) typed;
       match taken () with
       | [ (fields, 0) ] ->
         Alcotest.(check bool) "a set variable gives !" true (List.mem "Query.__type.name!" fields)
       | got -> Alcotest.failf "one clean record, got %d" (List.length got))
;;

let () =
  Alcotest.run "graphql_hive_usage_collect"
    [ "count", [ Alcotest.test_case "which requests count" `Quick test_which_requests_count ] ]
;;
