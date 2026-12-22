(* RFC the-registry-knows-who-reads-each-field §3.5 「올리기」 (stage 4b): the
   Dashboard's documents as an app deployment, against a scripted Hive. No
   network: [post] answers from a queue and records what was sent. *)

module A = Graphql_hive_app_deployer
module D = Graphql_hive_app_deployment
module P = Graphql_hive_publisher
module W = Graphql_hive_schema_publish

let target_text = "0f4c6055-6541-4350-8cfe-b31f21a4bf80"
let other_target_text = "a0f4c605-6541-4350-8cfe-b31f21a4bf80"
let token = "hvo1/secret-token-value"
let retry_seconds = 300
let retry = float_of_int retry_seconds

let target_of text =
  match Graphql_hive_settings.Target.parse text with
  | Some target -> target
  | None -> Alcotest.failf "not a UUID: %s" text
;;

let response status body = Ok { Masc_http_client.status; headers = []; body }

let created status =
  response
    200
    (Printf.sprintf
       {|{"data":{"createAppDeployment":{"ok":{"createdAppDeployment":{"status":%S}},"error":null}}}|}
       status)
;;

let added =
  response
    200
    {|{"data":{"addDocumentsToAppDeployment":{"ok":{"appDeployment":{"status":"pending"}},"error":null}}}|}
;;

let activated =
  response 200 {|{"data":{"activateAppDeployment":{"ok":{"isSkipped":false},"error":null}}}|}
;;

type harness =
  { pair_path : string
  ; answers : (Masc_http_client.response, Masc_http_client.failure) result Queue.t
  ; bodies : Yojson.Safe.t list ref  (** newest first *)
  ; stamp : int ref
  ; refused : string option ref
  }

let harness () =
  { pair_path = Filename.concat (Filename.temp_dir "hive-app-test" "") A.pair_file_name
  ; answers = Queue.create ()
  ; bodies = ref []
  ; stamp = ref 1
  ; refused = ref None
  }
;;

let documents n =
  List.init n (fun i ->
    { D.hash = Printf.sprintf "hash%d" i; body = Printf.sprintf "query Q%d { __typename }" i })
;;

let deployer ?(target = target_text) ?(version = "v1") ?(count = 2) ?bundle h =
  let bundle =
    Option.value bundle ~default:(Ok { A.app_version = version; documents = documents count })
  in
  A.create
    ~pair_path:h.pair_path
    ~target:(target_of target)
    ~app_name:"masc-dashboard"
    ~retry_seconds
    ~bundle
    ~read_token:(fun () ->
      match !(h.refused) with
      | Some reason -> P.No_token reason
      | None -> P.Token { value = token; stamp = !(h.stamp) })
    ~same_stamp:Int.equal
    ~post:(fun ~headers ~body ->
      Alcotest.(check (option string)) "bearer header" (Some ("Bearer " ^ token))
        (List.assoc_opt "Authorization" headers);
      h.bodies := Yojson.Safe.from_string body :: !(h.bodies);
      match Queue.take_opt h.answers with
      | Some answer -> answer
      | None -> Alcotest.fail "a request with no scripted answer")
    ~now:(fun () -> 0.0)
;;

let script h answers = List.iter (fun answer -> Queue.add answer h.answers) answers
let input body = Yojson.Safe.Util.(body |> member "variables" |> member "input")

(* What each request asked for, oldest first. *)
let sent h =
  List.rev_map
    (fun body ->
       let query = Yojson.Safe.Util.(body |> member "query" |> to_string) in
       match String.split_on_char '(' query with
       | name :: _ -> name
       | [] -> Alcotest.fail "an empty query")
    !(h.bodies)
;;

let create_m = "mutation MascCreateAppDeployment"
let add_m = "mutation MascAddDocumentsToAppDeployment"
let activate_m = "mutation MascActivateAppDeployment"

let check_finished name = function
  | P.Finished -> ()
  | P.Wait seconds -> Alcotest.failf "%s: waits %.0fs, expected finished" name seconds
;;

let check_wait name = function
  | P.Wait seconds -> Alcotest.(check (float 0.)) name retry seconds
  | P.Finished -> Alcotest.failf "%s: finished, expected a wait" name
;;

let kind t =
  match A.status t with
  | None -> "none"
  | Some (A.No_documents _) -> "no documents"
  | Some (A.Waiting_for_token _) -> "waiting"
  | Some (A.Skipped _) -> "skipped"
  | Some (A.Deployed _) -> "deployed"
  | Some (A.Retired _) -> "retired"
  | Some (A.Retrying _) -> "retrying"
  | Some (A.Stopped _) -> "stopped"
;;

let check_kind expected t = Alcotest.(check string) "status" expected (kind t)
let pair_saved h = Sys.file_exists h.pair_path

let documents_go_in_batches_and_the_pair_skips () =
  let h = harness () in
  let t = deployer ~count:150 h in
  script h [ created "pending"; added; added; activated ];
  check_finished "deployed" (A.tick t);
  check_kind "deployed" t;
  Alcotest.(check (list string)) "order" [ create_m; add_m; add_m; activate_m ] (sent h);
  let open Yojson.Safe.Util in
  let inputs = List.rev_map input !(h.bodies) in
  List.iter
    (fun input ->
       Alcotest.(check string) "target" target_text
         (input |> member "target" |> member "byId" |> to_string);
       Alcotest.(check string) "app" "masc-dashboard" (input |> member "appName" |> to_string);
       Alcotest.(check string) "version" "v1" (input |> member "appVersion" |> to_string))
    inputs;
  let hashes =
    List.map
      (fun input ->
         match member "documents" input with
         | `Null -> []
         | documents ->
           List.map (fun d -> d |> member "hash" |> to_string) (to_list documents))
      inputs
  in
  Alcotest.(check (list int)) "at most 100 a request" [ 0; 100; 50; 0 ]
    (List.map List.length hashes);
  Alcotest.(check (list string)) "every document once"
    (List.map (fun (d : D.document) -> d.hash) (documents 150))
    (List.concat hashes);
  let again = deployer ~count:150 h in
  check_finished "same pair" (A.tick again);
  check_kind "skipped" again;
  Alcotest.(check int) "nothing sent" 4 (List.length !(h.bodies));
  let moved = deployer ~target:other_target_text h in
  script h [ created "pending"; added; activated ];
  check_finished "the same version goes to a new target" (A.tick moved);
  let newer = deployer ~target:other_target_text ~version:"v2" h in
  script h [ created "pending"; added; activated ];
  check_finished "a new version goes to the same target" (A.tick newer);
  Alcotest.(check int) "both were sent" 10 (List.length !(h.bodies))
;;

(* Creating a deployment that exists answers with its status. *)
let an_existing_deployment_answers_its_state () =
  let h = harness () in
  let t = deployer h in
  script h [ created "active" ];
  check_finished "active already" (A.tick t);
  check_kind "deployed" t;
  Alcotest.(check bool) "pair saved" true (pair_saved h);
  let h = harness () in
  let t = deployer h in
  script h [ created "retired" ];
  check_finished "retired" (A.tick t);
  check_kind "retired" t;
  Alcotest.(check bool) "no pair" false (pair_saved h);
  Alcotest.(check (list string)) "only the creation" [ create_m ] (sent h);
  let h = harness () in
  let t = deployer h in
  script h [ created "paused" ];
  check_wait "a status outside the enum" (A.tick t);
  match A.status t with
  | Some (A.Stopped { reason = W.Unreadable_body; _ }) -> ()
  | Some _ | None -> Alcotest.failf "unknown status: %s" (kind t)
;;

let a_failed_activation_is_tried_again () =
  let h = harness () in
  let t = deployer h in
  script h [ created "pending"; added; response 503 "" ];
  check_wait "5xx waits" (A.tick t);
  check_kind "retrying" t;
  Alcotest.(check bool) "no pair" false (pair_saved h);
  script h [ created "pending"; added; activated ];
  check_finished "next period" (A.tick t);
  Alcotest.(check (list string)) "the second attempt starts from the creation"
    [ create_m; add_m; activate_m; create_m; add_m; activate_m ] (sent h);
  check_kind "deployed" t;
  Alcotest.(check bool) "pair saved" true (pair_saved h)
;;

let a_401_stops_until_the_record_changes () =
  let h = harness () in
  let t = deployer h in
  script h [ created "pending"; response 401 "" ];
  check_wait "401" (A.tick t);
  check_kind "stopped" t;
  check_wait "same record" (A.tick t);
  Alcotest.(check int) "no new request" 2 (List.length !(h.bodies));
  h.stamp := 2;
  script h [ response 401 "" ];
  check_wait "a new record is tried, and refused" (A.tick t);
  Alcotest.(check int) "one new request" 3 (List.length !(h.bodies));
  check_kind "stopped" t;
  h.refused := Some "readable by others";
  check_wait "a record that does not read" (A.tick t);
  check_kind "waiting" t;
  h.refused := None;
  h.stamp := 3;
  script h [ created "active" ];
  check_finished "a third record" (A.tick t);
  check_kind "deployed" t
;;

let a_rejection_names_the_document () =
  let h = harness () in
  let t = deployer h in
  script
    h
    [ created "pending"
    ; response
        200
        {|{"data":{"addDocumentsToAppDeployment":{"ok":null,"error":{"message":"The GraphQL operation is not valid against the latest schema version.","details":{"index":1,"message":"Cannot query field"}}}}}|}
    ];
  check_wait "rejected" (A.tick t);
  match A.status t with
  | Some (A.Stopped { reason = W.Rejected { D.message = _; details }; _ }) ->
    Alcotest.(check (list string)) "by its hash" [ "document hash1: Cannot query field" ] details
  | Some _ | None -> Alcotest.failf "rejection: %s" (kind t)
;;

let errors_and_unknown_answers_stop () =
  List.iter
    (fun (label, body) ->
       let h = harness () in
       let t = deployer h in
       script h [ created "pending"; added; response 200 body ];
       check_wait label (A.tick t);
       check_kind "stopped" t;
       Alcotest.(check bool) (label ^ ": no pair") false (pair_saved h))
    [ "GraphQL errors", {|{"data":null,"errors":[{"message":"Invalid token provided"}]}|}
    ; "retired meanwhile", {|{"data":{"activateAppDeployment":{"ok":null,"error":{"message":"App deployment is retired"}}}}|}
    ; "neither ok nor error", {|{"data":{"activateAppDeployment":{"ok":null,"error":null}}}|}
    ; "not JSON", "<html>"
    ]
;;

let no_documents_sends_nothing () =
  let h = harness () in
  let t = deployer ~bundle:(Error "the dashboard bundle has no such file") h in
  let seen = ref [] in
  A.run ~sleep:(fun _ -> Alcotest.fail "slept")
    ~on_status:(fun status -> seen := A.status_to_string status :: !seen)
    t;
  Alcotest.(check (list string)) "one line"
    [ "nothing to upload: the dashboard bundle has no such file" ] !seen;
  Alcotest.(check int) "no request" 0 (List.length !(h.bodies))
;;

let () =
  Alcotest.run
    "graphql_hive_app_deployment"
    [ ( "upload"
      , [ Alcotest.test_case "batches, then the pair skips" `Quick
            documents_go_in_batches_and_the_pair_skips
        ; Alcotest.test_case "an existing deployment" `Quick
            an_existing_deployment_answers_its_state
        ; Alcotest.test_case "a failed activation is tried again" `Quick
            a_failed_activation_is_tried_again
        ; Alcotest.test_case "401 stops until the record changes" `Quick
            a_401_stops_until_the_record_changes
        ; Alcotest.test_case "a rejection names the document" `Quick a_rejection_names_the_document
        ; Alcotest.test_case "errors and unknown answers stop" `Quick
            errors_and_unknown_answers_stop
        ; Alcotest.test_case "no documents, no request" `Quick no_documents_sends_nothing
        ] )
    ]
;;
