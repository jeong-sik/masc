(* RFC the-registry-knows-who-reads-each-field §3.2 and §5 row 1b: the
   server's schema publish against a scripted Hive. No network: [post]
   answers from a queue and records what was sent. *)

module P = Graphql_hive_publisher
module W = Graphql_hive_schema_publish

let target_text = "0f4c6055-6541-4350-8cfe-b31f21a4bf80"
let other_target_text = "a0f4c605-6541-4350-8cfe-b31f21a4bf80"

let target_of text =
  match Graphql_hive_settings.Target.parse text with
  | Some target -> target
  | None -> Alcotest.failf "not a UUID: %s" text
;;

let sdl = "type Query { ping: String }\n"
let token = "hvo1/secret-token-value"
let retry_seconds = 300

let response ?(headers = []) status body =
  Ok { Masc_http_client.status; headers; body }
;;

let success_body =
  {|{"data":{"schemaPublish":{"__typename":"SchemaPublishSuccess","initial":true,"valid":true,"linkToWebsite":null}}}|}
;;

let error_result_body =
  {|{"data":{"schemaPublish":{"__typename":"SchemaPublishError","valid":false,"linkToWebsite":null,"errors":{"edges":[{"node":{"message":"Unknown type Foo"}}]}}}}|}
;;

type harness =
  { pair_path : string
  ; answers : (Masc_http_client.response, Masc_http_client.failure) result Queue.t
  ; sent : (string * string) list list ref  (** headers of each request *)
  ; bodies : string list ref
  ; stamp : int ref  (** the hive_registry record the next read sees *)
  }

let harness () =
  let dir = Filename.temp_dir "hive-publish-test" "" in
  { pair_path = Filename.concat dir P.pair_file_name
  ; answers = Queue.create ()
  ; sent = ref []
  ; bodies = ref []
  ; stamp = ref 1
  }
;;

let publisher ?(target = target_text) h =
  P.create
    ~pair_path:h.pair_path
    ~target:(target_of target)
    ~retry_seconds
    ~sdl
    ~commit:"abc123/clean"
    ~author:"masc test"
    ~read_token:(fun () -> P.Token { value = token; stamp = !(h.stamp) })
    ~same_stamp:Int.equal
    ~post:(fun ~headers ~body ->
      h.sent := headers :: !(h.sent);
      h.bodies := body :: !(h.bodies);
      match Queue.take_opt h.answers with
      | Some answer -> answer
      | None -> Alcotest.fail "a request with no scripted answer")
    ~now:(fun () -> 0.0)
;;

let requests h = List.length !(h.sent)

let check_wait name expected = function
  | P.Wait seconds -> Alcotest.(check (float 0.0)) name expected seconds
  | P.Finished -> Alcotest.failf "%s: finished, expected a wait" name
;;

let check_finished name = function
  | P.Finished -> ()
  | P.Wait seconds -> Alcotest.failf "%s: waits %.0fs, expected finished" name seconds
;;

let status_text p =
  match P.status p with
  | Some status -> P.status_to_string status
  | None -> Alcotest.fail "no status"
;;

let check_stopped name p =
  match P.status p with
  | Some (P.Stopped _) -> ()
  | Some other -> Alcotest.failf "%s: %s" name (P.status_to_string other)
  | None -> Alcotest.failf "%s: no status" name
;;

let retry = float_of_int retry_seconds

let unauthorized_then_record_change () =
  let h = harness () in
  let p = publisher h in
  Queue.add (response 401 {|{"errors":[{"message":"Invalid token provided"}]}|}) h.answers;
  check_wait "401 waits a period" retry (P.tick p);
  check_stopped "401" p;
  check_wait "same record: no request" retry (P.tick p);
  Alcotest.(check int) "one request" 1 (requests h);
  Alcotest.(check bool) "no pair after 401" false (Sys.file_exists h.pair_path);
  h.stamp := 2;
  Queue.add (response 200 success_body) h.answers;
  check_finished "new record publishes" (P.tick p);
  Alcotest.(check int) "published again" 2 (requests h);
  Alcotest.(check bool) "pair written" true (Sys.file_exists h.pair_path)
;;

let error_result_stops_without_pair () =
  let h = harness () in
  let p = publisher h in
  Queue.add (response 200 error_result_body) h.answers;
  check_wait "error result waits" retry (P.tick p);
  check_stopped "error result" p;
  Alcotest.(check bool) "no pair" false (Sys.file_exists h.pair_path);
  check_wait "stays stopped" retry (P.tick p);
  Alcotest.(check int) "no second request" 1 (requests h)
;;

let graphql_errors_in_200_stop () =
  let h = harness () in
  let p = publisher h in
  Queue.add
    (response
       200
       {|{"data":null,"errors":[{"message":"Invalid token provided","extensions":{"code":"UNAUTHENTICATED"}}]}|})
    h.answers;
  check_wait "errors stop" retry (P.tick p);
  check_stopped "errors in 200" p;
  Alcotest.(check bool) "no pair" false (Sys.file_exists h.pair_path)
;;

let server_error_retries () =
  let h = harness () in
  let p = publisher h in
  Queue.add (response 503 "upstream down") h.answers;
  check_wait "5xx waits a period" retry (P.tick p);
  (match P.status p with
   | Some (P.Retrying { reason = W.Server_error 503; _ }) -> ()
   | Some other -> Alcotest.failf "5xx: %s" (P.status_to_string other)
   | None -> Alcotest.fail "5xx: no status");
  Queue.add (response 200 success_body) h.answers;
  check_finished "retry publishes with the same record" (P.tick p);
  Alcotest.(check int) "two requests" 2 (requests h)
;;

let busy_and_rate_limit_retry () =
  let h = harness () in
  let p = publisher h in
  Queue.add (response ~headers:[ "Retry-After", "7" ] 429 "") h.answers;
  check_wait "429 waits Retry-After" 7.0 (P.tick p);
  Queue.add
    (response
       200
       {|{"data":{"schemaPublish":{"__typename":"SchemaPublishRetry","reason":"busy"}}}|})
    h.answers;
  check_wait "busy registry waits a period" retry (P.tick p);
  Queue.add (Error Masc_http_client.Pool_unavailable) h.answers;
  check_wait "no response waits a period" retry (P.tick p);
  Alcotest.(check int) "three requests" 3 (requests h)
;;

let unknown_answers_stop () =
  let h = harness () in
  let p = publisher h in
  Queue.add
    (response 200 {|{"data":{"schemaPublish":{"__typename":"SchemaPublishSomethingNew"}}}|})
    h.answers;
  check_wait "unknown typename" retry (P.tick p);
  (match P.status p with
   | Some (P.Stopped { reason = W.Unknown_typename "SchemaPublishSomethingNew"; _ }) -> ()
   | Some other -> Alcotest.failf "unknown typename: %s" (P.status_to_string other)
   | None -> Alcotest.fail "no status");
  let h = harness () in
  let p = publisher h in
  Queue.add (response 418 "") h.answers;
  check_wait "status outside the list" retry (P.tick p);
  check_stopped "418" p;
  let h = harness () in
  let p = publisher h in
  Queue.add
    (response 200 {|{"data":{"schemaPublish":{"__typename":"SchemaPublishSuccess"}}}|})
    h.answers;
  check_wait "success without its fields" retry (P.tick p);
  check_stopped "unreadable success" p;
  Alcotest.(check bool) "no pair" false (Sys.file_exists h.pair_path)
;;

let same_schema_skips () =
  let h = harness () in
  let first = publisher h in
  Queue.add (response 200 success_body) h.answers;
  check_finished "first start publishes" (P.tick first);
  let second = publisher h in
  check_finished "second start skips" (P.tick second);
  Alcotest.(check int) "no request for the same pair" 1 (requests h);
  (match P.status second with
   | Some (P.Skipped _) -> ()
   | Some other -> Alcotest.failf "skip: %s" (P.status_to_string other)
   | None -> Alcotest.fail "skip: no status");
  let moved = publisher ~target:other_target_text h in
  Queue.add (response 200 success_body) h.answers;
  check_finished "another target publishes" (P.tick moved);
  Alcotest.(check int) "published to the new target" 2 (requests h)
;;

let contains ~sub text =
  let n = String.length sub in
  let rec at i = i + n <= String.length text && (String.sub text i n = sub || at (i + 1)) in
  at 0
;;

(* Hive stored the version but judged it invalid: the pair is written, as
   the same SDL gets the same answer, and the status says so. *)
let invalid_success_writes_the_pair () =
  let h = harness () in
  let p = publisher h in
  Queue.add
    (response
       200
       {|{"data":{"schemaPublish":{"__typename":"SchemaPublishSuccess","initial":false,"valid":false,"linkToWebsite":null}}}|})
    h.answers;
  check_finished "invalid success finishes" (P.tick p);
  Alcotest.(check bool) "pair written" true (Sys.file_exists h.pair_path);
  Alcotest.(check bool) "status says invalid" true
    (contains ~sub:"judged the schema invalid" (status_text p))
;;

let token_stays_in_the_header () =
  let h = harness () in
  let p = publisher h in
  Queue.add (response 401 {|{"errors":[{"message":"Invalid token provided"}]}|}) h.answers;
  ignore (P.tick p : P.tick);
  let headers = List.hd !(h.sent) in
  Alcotest.(check (option string))
    "bearer header"
    (Some ("Bearer " ^ token))
    (List.assoc_opt "Authorization" headers);
  let body = List.hd !(h.bodies) in
  Alcotest.(check bool) "body names the target" true (contains ~sub:target_text body);
  Alcotest.(check bool) "body has no token" false (contains ~sub:token body);
  Alcotest.(check bool) "status has no token" false (contains ~sub:token (status_text p))
;;

let () =
  Alcotest.run
    "graphql_hive_publish"
    [ ( "publish"
      , [ Alcotest.test_case "401 then a changed record" `Quick unauthorized_then_record_change
        ; Alcotest.test_case "error result stops, no pair" `Quick error_result_stops_without_pair
        ; Alcotest.test_case "GraphQL errors in a 200 stop" `Quick graphql_errors_in_200_stop
        ; Alcotest.test_case "5xx retries" `Quick server_error_retries
        ; Alcotest.test_case "429, busy, no response retry" `Quick busy_and_rate_limit_retry
        ; Alcotest.test_case "unknown answers stop" `Quick unknown_answers_stop
        ; Alcotest.test_case "same schema skips" `Quick same_schema_skips
        ; Alcotest.test_case "invalid success writes the pair" `Quick
            invalid_success_writes_the_pair
        ; Alcotest.test_case "token only in the header" `Quick token_stays_in_the_header
        ] )
    ]
;;
