(* RFC the-registry-knows-who-reads-each-field stage 1c: Query.graphqlHiveStatus
   is the operator's read. A Worker is refused; each publish state reads back
   as its union member with the same values. *)

open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_hive_status_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o700;
  dir
;;

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
    Masc_test_deps.with_workspace base_path
    @@ fun () ->
    let config = Workspace_utils.default_config base_path in
    ignore (Workspace.init config ~agent_name:None);
    f ~config)
;;

let query =
  {|{ graphqlHiveStatus { settings target settingsProblems publish { __typename
      ... on GraphqlHivePublishOff { offReason }
      ... on GraphqlHivePublishStopped { at stopReason httpStatus detail }
      ... on GraphqlHivePublishRetrying { retryReason httpStatus nextInSeconds }
      ... on GraphqlHivePublishPublished { initial valid } } } }|}
;;

let exec ~config ~caller =
  let resp =
    Graphql_api.handle_query ~config ~caller ~allow_mutations:false ~query ()
  in
  Yojson.Safe.from_string resp.body
;;

let target = "0f4c6055-6541-4350-8cfe-b31f21a4bf80"

let configured =
  Printf.sprintf
    {|[graphql_hive]
target = %S
registry_url = "https://api.graphql-hive.com/graphql"
publish_retry_seconds = 300
publish_timeout_seconds = 55
|}
    target
;;

let worker () =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }
;;

let status json = Yojson.Safe.Util.(json |> member "data" |> member "graphqlHiveStatus")
let publish json = Yojson.Safe.Util.member "publish" (status json)
let str key json = Yojson.Safe.Util.(json |> member key |> to_string)

let test_worker_is_refused () =
  with_workspace
  @@ fun ~config ->
  let json = exec ~config ~caller:(worker ()) in
  let open Yojson.Safe.Util in
  let codes =
    json |> member "errors" |> to_list
    |> List.map (fun e -> e |> member "extensions" |> member "code" |> to_string)
  in
  Alcotest.(check (list string)) "FORBIDDEN" [ "FORBIDDEN" ] codes
;;

let test_values_map_one_to_one () =
  with_workspace
  @@ fun ~config ->
  let operator = Masc_test_deps.operator_caller () in
  Graphql_hive_settings.install Graphql_hive_settings.Absent;
  Graphql_hive_publisher.install_running Graphql_hive_publisher.Not_started;
  let json = exec ~config ~caller:operator in
  Alcotest.(check string) "absent" "ABSENT" (str "settings" (status json));
  Alcotest.(check string) "off by settings" "SETTINGS" (str "offReason" (publish json));
  Graphql_hive_settings.install (Graphql_hive_settings.of_text configured);
  Graphql_hive_publisher.install_running Graphql_hive_publisher.No_stamped_commit;
  let json = exec ~config ~caller:operator in
  Alcotest.(check string) "configured" "CONFIGURED" (str "settings" (status json));
  Alcotest.(check string) "target" target (str "target" (status json));
  Alcotest.(check string) "no commit" "NO_STAMPED_COMMIT" (str "offReason" (publish json));
  let stopped =
    Graphql_hive_publisher.Stopped
      { at = 12.0
      ; reason =
          Graphql_hive_schema_publish.Refused_status
            { status = 401; messages = [ "Invalid token provided" ] }
      }
  in
  Graphql_hive_publisher.install_running
    (Graphql_hive_publisher.Started (fun () -> Some stopped));
  let json = exec ~config ~caller:operator in
  let p = publish json in
  Alcotest.(check string) "stopped member" "GraphqlHivePublishStopped" (str "__typename" p);
  Alcotest.(check string) "stop reason" "REFUSED_STATUS" (str "stopReason" p);
  Alcotest.(check int) "status" 401 Yojson.Safe.Util.(p |> member "httpStatus" |> to_int);
  Alcotest.(check string) "detail" "HTTP 401: Invalid token provided" (str "detail" p);
  let published =
    Graphql_hive_publisher.Published
      { at = 3.0; initial = false; valid = false; link = None; pair_write_error = None }
  in
  Graphql_hive_publisher.install_running
    (Graphql_hive_publisher.Started (fun () -> Some published));
  let p = publish (exec ~config ~caller:operator) in
  Alcotest.(check bool) "valid=false" false Yojson.Safe.Util.(p |> member "valid" |> to_bool)
;;

let () =
  Alcotest.run
    "graphql_hive_status"
    [ ( "read"
      , [ Alcotest.test_case "a worker is refused" `Quick test_worker_is_refused
        ; Alcotest.test_case "values map one to one" `Quick test_values_map_one_to_one
        ] )
    ]
;;
