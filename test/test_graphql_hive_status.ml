(* RFC the-registry-knows-who-reads-each-field stages 1c and 3b:
   Query.graphqlHiveStatus is the operator's read. A Worker is refused; each
   publish state and each usage state reads back as its union member with
   the same values. *)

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
      ... on GraphqlHivePublishStopped { at stopReason httpStatus detail }
      ... on GraphqlHivePublishEnded { at detail } }
    deployment { __typename
      ... on GraphqlHiveDeploymentNoDocuments { detail }
      ... on GraphqlHiveDeploymentWaiting { at detail }
      ... on GraphqlHiveDeploymentSkipped { appVersion }
      ... on GraphqlHiveDeploymentDeployed { at appVersion documents pairWriteError }
      ... on GraphqlHiveDeploymentRetired { at appVersion }
      ... on GraphqlHiveDeploymentRetrying { at retryReason httpStatus nextInSeconds detail }
      ... on GraphqlHiveDeploymentStopped { at stopReason httpStatus detail } }
    usage { __typename
      ... on GraphqlHiveUsageOff { offReason }
      ... on GraphqlHiveUsageTokenUnread { detail }
      ... on GraphqlHiveUsageRunning { startedAt mode waitingReason sent bufferFull hiveRejected
        resultUnknown buffered oldestUnsentAt lastSuccessAt
        lastFailure { at failureReason httpStatus detail } }
      ... on GraphqlHiveUsageEnded { at detail } } } }|}
;;

let exec ~config ~caller =
  let resp =
    Masc_test_graphql.handle_query ~config ~caller ~allow_mutations:false ~query ()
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

module A = Graphql_hive_app_deployer
module D = Graphql_hive_app_deployment

let test_every_deployment_member () =
  with_workspace
  @@ fun ~config ->
  Graphql_hive_settings.install (Graphql_hive_settings.of_text configured);
  let deployment () = Yojson.Safe.Util.member "deployment" (status (read ~config)) in
  let skipped = P.Skipped { target; sdl_sha256 = "abc123" } in
  let of_status value =
    P.install_running (P.Started (fun () -> Some skipped));
    A.install (fun () -> Some value);
    deployment ()
  in
  let check_member name json =
    Alcotest.(check string) name ("GraphqlHiveDeployment" ^ name) (str "__typename" json)
  in
  let d = of_status (A.No_documents "no file") in
  check_member "NoDocuments" d;
  Alcotest.(check string) "why" "no file" (str "detail" d);
  let d = of_status (A.Waiting_for_token { at = 1.; reason = "no record" }) in
  check_member "Waiting" d;
  Alcotest.(check string) "waiting for" "no record" (str "detail" d);
  let d = of_status (A.Skipped { target; app_version = "v1" }) in
  check_member "Skipped" d;
  Alcotest.(check string) "skipped version" "v1" (str "appVersion" d);
  let d =
    of_status
      (A.Deployed
         { at = 2.; app_version = "v2"; documents = 150; pair_write_error = Some "disk full" })
  in
  check_member "Deployed" d;
  Alcotest.(check (option int)) "documents" (Some 150) (int_opt "documents" d);
  Alcotest.(check string) "pair write error" "disk full" (str "pairWriteError" d);
  let d = of_status (A.Retired { at = 3.; app_version = "v3" }) in
  check_member "Retired" d;
  Alcotest.(check string) "retired version" "v3" (str "appVersion" d);
  let d =
    of_status (A.Retrying { at = 4.; reason = W.Server_error 503; next_in_seconds = 300. })
  in
  check_member "Retrying" d;
  Alcotest.(check string) "retry reason" "SERVER_ERROR" (str "retryReason" d);
  Alcotest.(check (option int)) "retry http" (Some 503) (int_opt "httpStatus" d);
  let stopped =
    A.Stopped
      { at = 5.; reason = W.Rejected { D.message = "Invalid input"; details = [ "document h: bad" ] } }
  in
  let d = of_status stopped in
  check_member "Stopped" d;
  Alcotest.(check string) "stop reason" "REJECTED" (str "stopReason" d);
  Alcotest.(check string) "stop detail" "Invalid input; document h: bad" (str "detail" d);
  (* Layer 1 has not published: the upload has no state of its own. *)
  P.install_running
    (P.Started (fun () -> Some (P.Waiting_for_token { at = 1.; reason = "no token" })));
  Alcotest.(check bool) "null behind a waiting publish" true (deployment () = `Null);
  Graphql_hive_settings.install Graphql_hive_settings.Absent;
  Alcotest.(check bool) "null when Hive is off" true (deployment () = `Null)
;;

module R = Graphql_hive_usage_reporter

let with_usage =
  configured
  ^ {|usage_url = "https://app.graphql-hive.com/usage"
usage_interval_seconds = 60
usage_buffer_records = 50000
usage_buffer_bytes = 67108864
usage_client_max_bytes = 256
usage_timeout_seconds = 10
|}
;;

let usage json = Yojson.Safe.Util.member "usage" (status json)

let running ?(mode = R.Sending) ?last_failure () =
  { R.started_at = 100.
  ; mode
  ; counts = { sent = 7; buffer_full = 2; hive_rejected = 1; result_unknown = 3 }
  ; buffered = 4
  ; oldest_unsent_at = Some 150.
  ; last_success_at = None
  ; last_failure
  }
;;

let usage_of_status ~config status =
  R.install_running (R.Started (fun () -> status));
  usage (read ~config)
;;

let float_opt key json =
  match Yojson.Safe.Util.member key json with
  | `Null -> None
  | `Float f -> Some f
  | `Int n -> Some (float_of_int n)
  | other -> Alcotest.failf "%s: %s" key (Yojson.Safe.to_string other)
;;

let test_every_usage_member () =
  with_workspace
  @@ fun ~config ->
  let open Yojson.Safe.Util in
  Graphql_hive_settings.install (Graphql_hive_settings.of_text configured);
  R.install_running (R.Started (fun () -> running ()));
  let u = usage (read ~config) in
  Alcotest.(check string) "a missing usage key is off" "GraphqlHiveUsageOff" (str "__typename" u);
  Alcotest.(check string) "settings" "SETTINGS" (str "offReason" u);
  Graphql_hive_settings.install (Graphql_hive_settings.of_text with_usage);
  R.install_running R.Not_started;
  Alcotest.(check string) "not started" "NOT_STARTED" (str "offReason" (usage (read ~config)));
  R.install_running (R.Token_unread "hive_usage is not configured in the store");
  let u = usage (read ~config) in
  Alcotest.(check string) "no token" "GraphqlHiveUsageTokenUnread" (str "__typename" u);
  Alcotest.(check string) "why" "hive_usage is not configured in the store" (str "detail" u);
  let u = usage_of_status ~config (running ()) in
  Alcotest.(check string) "running" "GraphqlHiveUsageRunning" (str "__typename" u);
  Alcotest.(check (option (float 0.))) "started" (Some 100.) (float_opt "startedAt" u);
  Alcotest.(check (list int)) "counts" [ 7; 2; 1; 3; 4 ]
    (List.map (fun key -> u |> member key |> to_int)
       [ "sent"; "bufferFull"; "hiveRejected"; "resultUnknown"; "buffered" ]);
  Alcotest.(check (option (float 0.))) "oldest" (Some 150.) (float_opt "oldestUnsentAt" u);
  Alcotest.(check (option (float 0.))) "no success yet" None (float_opt "lastSuccessAt" u);
  Alcotest.(check bool) "no failure yet" true (member "lastFailure" u = `Null);
  List.iter
    (fun (expected, mode, waiting) ->
       let u = usage_of_status ~config (running ~mode ()) in
       Alcotest.(check string) "mode" expected (str "mode" u);
       Alcotest.(check (option string)) (expected ^ " waiting reason") waiting
         (to_string_option (member "waitingReason" u)))
    [ "SENDING", R.Sending, None
    ; "RETRYING", R.Retrying (R.Server_error 502), None
    ; "RATE_LIMITED", R.Rate_limited, None
    ; "WAITING_FOR_TOKEN", R.Waiting_for_token "no record", Some "no record"
    ; ( "STOPPED_UNTIL_NEW_RECORD"
      , R.Stopped_until_new_record { stamp = (); stop = R.Refused { status = 401; body = "" } }
      , None )
    ; ( "STOPPED_UNTIL_RESTART"
      , R.Stopped_until_restart (R.Count_mismatch { accepted = 1; rejected = 0; records = 2 })
      , None )
    ];
  List.iter
    (fun (expected, http, failure) ->
       let u = usage_of_status ~config (running ~last_failure:{ R.at = 9.; failure } ()) in
       let f = member "lastFailure" u in
       Alcotest.(check string) "failure reason" expected (str "failureReason" f);
       Alcotest.(check (option int)) (expected ^ " http") http (int_opt "httpStatus" f);
       Alcotest.(check (option (float 0.))) (expected ^ " at") (Some 9.) (float_opt "at" f);
       Alcotest.(check string) (expected ^ " detail") (R.failure_to_string failure) (str "detail" f))
    [ "NO_RESPONSE", None, R.Will_retry (R.No_response Masc_http_client.Pool_unavailable)
    ; "SERVER_ERROR", Some 503, R.Will_retry (R.Server_error 503)
    ; "RATE_LIMITED", Some 429, R.Quota_exceeded
    ; "REFUSED_STATUS", Some 401, R.Stopped (R.Refused { status = 401; body = "bad version" })
    ; "ANSWER_TOO_LARGE", Some 400, R.Stopped (R.Answer_too_large { status = 400; limit = 65536 })
    ; ( "NOT_SENT"
      , None
      , R.Stopped
          (R.Not_sent
             (Masc_http_client.Request_failed
                (Masc_http_client.Pool.Invalid_request Masc_http_client.Pool.No_resolved_addresses))) )
    ; ( "UNREADABLE_ANSWER"
      , Some 200
      , R.Stopped (R.Unreadable_answer { body = "{}"; reason = "no id" }) )
    ; ( "COUNT_MISMATCH"
      , Some 200
      , R.Stopped (R.Count_mismatch { accepted = 1; rejected = 0; records = 2 }) )
    ]
;;

(* A layer's fiber that raises reads as its ended member, with the time and
   the exception, through the helper the server runs both fibers in. *)
let test_a_fiber_that_raises_reads_ended () =
  with_workspace
  @@ fun ~config ->
  Graphql_hive_settings.install (Graphql_hive_settings.of_text with_usage);
  P.install_running (P.Started (fun () -> None));
  R.install_running (R.Started (fun () -> running ()));
  Graphql_hive_fiber.run
    ~now:(fun () -> 4.)
    ~on_end:(fun ended -> P.install_running (P.Ended ended))
    (fun () -> failwith "publish");
  Graphql_hive_fiber.run
    ~now:(fun () -> 5.)
    ~on_end:(fun ended -> R.install_running (R.Ended ended))
    (fun () -> failwith "usage");
  let json = read ~config in
  let p = publish json in
  Alcotest.(check string) "publish ended" "GraphqlHivePublishEnded" (str "__typename" p);
  Alcotest.(check (option (float 0.))) "publish at" (Some 4.) (float_opt "at" p);
  Alcotest.(check string) "publish detail" {|Failure("publish")|} (str "detail" p);
  let u = usage json in
  Alcotest.(check string) "usage ended" "GraphqlHiveUsageEnded" (str "__typename" u);
  Alcotest.(check (option (float 0.))) "usage at" (Some 5.) (float_opt "at" u);
  Alcotest.(check string) "usage detail" {|Failure("usage")|} (str "detail" u)
;;

let () =
  Alcotest.run
    "graphql_hive_status"
    [ ( "read"
      , [ Alcotest.test_case "a worker is refused" `Quick test_worker_is_refused
        ; Alcotest.test_case "every settings state" `Quick test_every_settings_state
        ; Alcotest.test_case "every off reason" `Quick test_every_off_reason
        ; Alcotest.test_case "every publish member" `Quick test_every_publish_member
        ; Alcotest.test_case "every deployment member" `Quick test_every_deployment_member
        ; Alcotest.test_case "every usage member" `Quick test_every_usage_member
        ; Alcotest.test_case "a fiber that raises reads ended" `Quick
            test_a_fiber_that_raises_reads_ended
        ] )
    ]
;;
