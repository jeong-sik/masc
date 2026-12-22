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
      ... on GraphqlHivePublishWaiting { at detail }
      ... on GraphqlHivePublishSkipped { sdlSha256 }
      ... on GraphqlHivePublishPublished { at initial valid link pairWriteError }
      ... on GraphqlHivePublishRetrying { at retryReason httpStatus nextInSeconds detail }
      ... on GraphqlHivePublishStopped { at stopReason httpStatus detail } } } }|}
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
registry_url = "https://app.graphql-hive.com/graphql"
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

module P = Graphql_hive_publisher
module W = Graphql_hive_schema_publish

(* A missing enum value makes the field null, which GraphQL reports as an
   error on a non-null field: every read here must come back without one. *)
let read ~config =
  let json = exec ~config ~caller:(Masc_test_deps.operator_caller ()) in
  Alcotest.(check bool) "no GraphQL errors" true
    (Yojson.Safe.Util.member "errors" json = `Null);
  json
;;

let int_opt key json =
  match Yojson.Safe.Util.member key json with
  | `Null -> None
  | `Int n -> Some n
  | other -> Alcotest.failf "%s: %s" key (Yojson.Safe.to_string other)
;;

(* Runs before any install in this executable, so the first read is
   NOT_READ. *)
let test_every_settings_state () =
  with_workspace
  @@ fun ~config ->
  Alcotest.(check string) "not read" "NOT_READ" (str "settings" (status (read ~config)));
  Graphql_hive_settings.install Graphql_hive_settings.Absent;
  Alcotest.(check string) "absent" "ABSENT" (str "settings" (status (read ~config)));
  Graphql_hive_settings.install
    (Graphql_hive_settings.of_text "[graphql_hive]\ntarget = \"not-a-uuid\"\n");
  let refused = status (read ~config) in
  Alcotest.(check string) "refused" "REFUSED" (str "settings" refused);
  Alcotest.(check bool) "a problem line" true
    (Yojson.Safe.Util.(refused |> member "settingsProblems" |> to_list) <> []);
  Graphql_hive_settings.install (Graphql_hive_settings.of_text configured);
  let json = read ~config in
  Alcotest.(check string) "configured" "CONFIGURED" (str "settings" (status json));
  Alcotest.(check string) "target" target (str "target" (status json))
;;

let test_every_off_reason () =
  with_workspace
  @@ fun ~config ->
  let off_reason ~settings ~running =
    Graphql_hive_settings.install settings;
    P.install_running running;
    let p = publish (read ~config) in
    Alcotest.(check string) "off member" "GraphqlHivePublishOff" (str "__typename" p);
    str "offReason" p
  in
  let on = Graphql_hive_settings.of_text configured in
  Alcotest.(check string) "settings" "SETTINGS"
    (off_reason ~settings:Graphql_hive_settings.Absent ~running:P.No_stamped_commit);
  Alcotest.(check string) "no commit" "NO_STAMPED_COMMIT"
    (off_reason ~settings:on ~running:P.No_stamped_commit);
  Alcotest.(check string) "not started" "NOT_STARTED" (off_reason ~settings:on ~running:P.Not_started);
  Alcotest.(check string) "no first try yet" "NOT_STARTED"
    (off_reason ~settings:on ~running:(P.Started (fun () -> None)))
;;

let publish_of_status ~config status =
  P.install_running (P.Started (fun () -> Some status));
  publish (read ~config)
;;

let test_every_publish_member () =
  with_workspace
  @@ fun ~config ->
  Graphql_hive_settings.install (Graphql_hive_settings.of_text configured);
  let p = publish_of_status ~config (P.Waiting_for_token { at = 1.0; reason = "no token stored" }) in
  Alcotest.(check string) "waiting" "GraphqlHivePublishWaiting" (str "__typename" p);
  Alcotest.(check string) "waiting detail" "no token stored" (str "detail" p);
  let p = publish_of_status ~config (P.Skipped { target; sdl_sha256 = "abc123" }) in
  Alcotest.(check string) "skipped" "GraphqlHivePublishSkipped" (str "__typename" p);
  Alcotest.(check string) "sha" "abc123" (str "sdlSha256" p);
  let p =
    publish_of_status ~config
      (P.Published
         { at = 3.0
         ; initial = true
         ; valid = false
         ; link = Some "https://app.graphql-hive.com/v"
         ; pair_write_error = Some "disk full"
         })
  in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "published" "GraphqlHivePublishPublished" (str "__typename" p);
  Alcotest.(check bool) "initial" true (p |> member "initial" |> to_bool);
  Alcotest.(check bool) "valid=false" false (p |> member "valid" |> to_bool);
  Alcotest.(check string) "link" "https://app.graphql-hive.com/v" (str "link" p);
  Alcotest.(check string) "pair write error" "disk full" (str "pairWriteError" p);
  List.iter
    (fun (expected, http, reason) ->
       let p =
         publish_of_status ~config (P.Retrying { at = 2.0; reason; next_in_seconds = 300.0 })
       in
       Alcotest.(check string) "retrying" "GraphqlHivePublishRetrying" (str "__typename" p);
       Alcotest.(check string) "retry reason" expected (str "retryReason" p);
       Alcotest.(check (option int)) (expected ^ " http") http (int_opt "httpStatus" p);
       Alcotest.(check string) (expected ^ " detail") (W.retry_reason_to_string reason)
         (str "detail" p))
    [ "NO_RESPONSE", None, W.No_response Masc_http_client.Pool_unavailable
    ; "SERVER_ERROR", Some 503, W.Server_error 503
    ; "RATE_LIMITED", Some 429, W.Rate_limited
    ; "PUBLISH_BUSY", None, W.Publish_busy "another publish holds the lock"
    ];
  List.iter
    (fun (expected, http, reason) ->
       let p = publish_of_status ~config (P.Stopped { at = 12.0; reason }) in
       Alcotest.(check string) "stopped" "GraphqlHivePublishStopped" (str "__typename" p);
       Alcotest.(check string) "stop reason" expected (str "stopReason" p);
       Alcotest.(check (option int)) (expected ^ " http") http (int_opt "httpStatus" p);
       Alcotest.(check string) (expected ^ " detail") (W.stop_reason_to_string reason)
         (str "detail" p))
    [ ( "REFUSED_STATUS"
      , Some 401
      , W.Refused_status { status = 401; messages = [ "Invalid token provided" ] } )
    ; "ERRORS_IN_BODY", None, W.Errors_in_body [ "Unexpected error" ]
    ; "REJECTED", None, W.Rejected (W.Missing_url_error "url required")
    ; "UNKNOWN_TYPENAME", None, W.Unknown_typename "SchemaPublishSomethingNew"
    ; "UNREADABLE_BODY", None, W.Unreadable_body
    ; "ANSWER_TOO_LARGE", Some 200, W.Answer_too_large { status = 200; limit = 262144 }
    ; "NOT_SENT", None, W.Not_sent Masc_http_client.Pool.No_resolved_addresses
    ];
  let p =
    publish_of_status ~config
      (P.Stopped
         { at = 12.0
         ; reason = W.Refused_status { status = 401; messages = [ "Invalid token provided" ] }
         })
  in
  Alcotest.(check string) "detail" "HTTP 401: Invalid token provided" (str "detail" p)
;;

let () =
  Alcotest.run
    "graphql_hive_status"
    [ ( "read"
      , [ Alcotest.test_case "a worker is refused" `Quick test_worker_is_refused
        ; Alcotest.test_case "every settings state" `Quick test_every_settings_state
        ; Alcotest.test_case "every off reason" `Quick test_every_off_reason
        ; Alcotest.test_case "every publish member" `Quick test_every_publish_member
        ] )
    ]
;;
