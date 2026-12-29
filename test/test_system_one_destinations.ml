(* The destination walk of [System_one_client]: which refusals move the
   request to the next server, and what the answer and the failure record
   about the servers asked. Two loopback fixtures stand in for TypeSafe's own
   endpoint and OpenRouter's System One endpoint. *)

module Client = Masc.System_one_client
module T = Masc.System_one_types

let questions =
  [ ( "q"
    , T.Choice
        { instructions = "Is the post for this keeper?"
        ; criteria = [ "yes", None; "no", None ]
        } )
  ]
;;

let state = `Assoc [ "text", `String "fixture state" ]

(* OpenRouter adds [id], [provider] and [usage.cost] to TypeSafe's response;
   the decoder reads past them. *)
let answer_body ~model =
  Printf.sprintf
    {|{"id":"or-fixture","provider":"TypeSafe","model":%S,"answers":{"q":{"type":"choice","choice":"yes","probabilities":{"yes":0.9,"no":0.1},"confidence":0.9}},"usage":{"input_tokens":3,"output_tokens":0,"cost":0.0}}|}
    model
;;

type fixture =
  { uri : string
  ; received : (string * string option) list ref
    (* request body and authorization header, newest first *)
  }

let serve ~sw ~net ~respond =
  let received = ref [] in
  let handler _conn request body =
    let raw = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    received
    := (raw, Cohttp.Header.get (Cohttp.Request.headers request) "authorization")
       :: !received;
    let status, body = respond raw in
    Cohttp_eio.Server.respond_string ~status ~body ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:8
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "fixture has no TCP address"
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run
      socket
      (Cohttp_eio.Server.make ~callback:handler ())
      ~on_error:(fun exn -> Alcotest.fail (Printexc.to_string exn)));
  { uri = Printf.sprintf "http://127.0.0.1:%d/systemone" port; received }
;;

let with_env f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
  @@ fun () ->
  (* The client posts through the shared outbound pool, which a test has to
     open for itself: no server bootstrap runs here. *)
  Masc_http_client.with_scoped_pool ~sw ~env @@ fun () -> f ~sw ~net ~clock
;;

(* The fixture answers with the model id it was asked for, as both servers do. *)
let answers ~model _raw = `OK, answer_body ~model
let refuses status _raw = status, "fixture refusal"

let model_sent raw =
  Yojson.Safe.from_string raw
  |> Yojson.Safe.Util.member "model"
  |> Yojson.Safe.Util.to_string
;;

let contains haystack needle =
  let n = String.length needle and h = String.length haystack in
  let rec go i = i + n <= h && (String.equal (String.sub haystack i n) needle || go (i + 1)) in
  n = 0 || go 0
;;

let evaluate ~clock destinations =
  Client.evaluate ~clock ~destinations:(Masc_test_deps.direct_decision_servers destinations) ~state ~questions ()
;;

(* RFC-0484 §3.2: each destination keeps its latest outcome for the health
   section. Each fixture listens on its own port, so the outcomes this test
   reads are its own whatever other tests asked. *)
let outcome_of (fixture : fixture) =
  List.find_map
    (fun ((asked : Client.destination_id), outcome) ->
       if String.equal asked.destination_uri fixture.uri then Some outcome else None)
    (Client.destination_outcomes ())
;;

let test_each_destination_keeps_its_latest_outcome () =
  with_env
  @@ fun ~sw ~net ~clock ->
  let typesafe = serve ~sw ~net ~respond:(refuses `Payment_required) in
  let openrouter = serve ~sw ~net ~respond:(answers ~model:"typesafe/jev-1.13") in
  let first = { Client.endpoint = typesafe.uri; model = "jev-latest"; api_key = "typesafe-key" } in
  let second =
    { Client.endpoint = openrouter.uri; model = "~typesafe/jev-latest"; api_key = "openrouter-key" }
  in
  (match evaluate ~clock (first, [ second ]) with
   | Error failure -> Alcotest.fail (Client.failure_to_string failure)
   | Ok _ -> ());
  (match outcome_of typesafe with
   | Some (Client.Refusing { last = Client.Payment_required; last_answer_at = None; _ }) -> ()
   | Some _ | None -> Alcotest.fail "the 402 destination should be refusing for payment");
  (match outcome_of openrouter with
   | Some (Client.Answered _) -> ()
   | Some (Client.Refusing _) | None -> Alcotest.fail "the answering destination should be answered");
  (* A refusal after an answer starts a new run of refusals that remembers
     the answer; an answer after refusals ends the run. *)
  let calls = ref 0 in
  let flaky =
    serve ~sw ~net ~respond:(fun raw ->
      incr calls;
      if !calls = 2 then refuses `Unauthorized raw else answers ~model:"jev-latest" raw)
  in
  let only = { Client.endpoint = flaky.uri; model = "jev-latest"; api_key = "flaky-key" } in
  let ask () = ignore (evaluate ~clock (only, [])) in
  ask ();
  ask ();
  (match outcome_of flaky with
   | Some (Client.Refusing { last = Client.Credential_refused; last_answer_at = Some _; _ }) -> ()
   | Some _ | None -> Alcotest.fail "a 401 after an answer should refuse for the key and keep the answer");
  ask ();
  match outcome_of flaky with
  | Some (Client.Answered _) -> ()
  | Some (Client.Refusing _) | None -> Alcotest.fail "an answer should end the refusals"
;;

(* A server that calls the request wrong says nothing about the next one: each
   destination is asked for its own model id and keeps its own limits. *)
let test_a_request_refusal_still_asks_the_next_destination () =
  with_env
  @@ fun ~sw ~net ~clock ->
  let unavailable = serve ~sw ~net ~respond:(refuses `Service_unavailable) in
  let refusing = serve ~sw ~net ~respond:(refuses `Unprocessable_entity) in
  let answering = serve ~sw ~net ~respond:(answers ~model:"m3") in
  let first = { Client.endpoint = unavailable.uri; model = "m1"; api_key = "k1" } in
  let second = { Client.endpoint = refusing.uri; model = "m2"; api_key = "k2" } in
  let third = { Client.endpoint = answering.uri; model = "m3"; api_key = "k3" } in
  match evaluate ~clock (first, [ second; third ]) with
  | Error failure -> Alcotest.fail (Client.failure_to_string failure)
  | Ok evaluated ->
    Alcotest.(check string)
      "the third destination answered"
      answering.uri
      evaluated.destination.destination_uri;
    Alcotest.(check (list int))
      "each server was asked once"
      [ 1; 1; 1 ]
      (List.map
         (fun server -> List.length !(server.received))
         [ unavailable; refusing; answering ]);
    let statuses =
      List.map
        (fun (attempt : Client.attempt) ->
           match attempt.refusal with
           | Client.Http_response_failure { status; _ } -> status
           | Client.Not_dispatched _ -> Alcotest.fail (Client.refusal_to_string attempt.refusal)
           | Client.Order_refusal _ -> Alcotest.fail "unexpected model order"
           | Client.Transport_failure detail -> Alcotest.fail detail)
        evaluated.passed_over
    in
    Alcotest.(check (list int)) "both refusals are kept, in the order asked" [ 503; 422 ] statuses;
    Alcotest.(check (list string))
      "with the model each was asked for"
      [ "m1"; "m2" ]
      (List.map (fun (attempt : Client.attempt) -> attempt.model) evaluated.passed_over)
;;

let test_one_destination_renders_as_its_refusal () =
  with_env
  @@ fun ~sw ~net ~clock ->
  let server = serve ~sw ~net ~respond:(refuses `Unprocessable_entity) in
  let only = { Client.endpoint = server.uri; model = "jev-latest"; api_key = "k1" } in
  match evaluate ~clock (only, []) with
  | Ok _ -> Alcotest.fail "the only destination refused"
  | Error failure ->
    Alcotest.(check int) "one attempt" 1 (List.length (Client.attempts failure));
    Alcotest.(check string)
      "one attempt renders as its refusal"
      (Printf.sprintf "system_one: HTTP 422 returned by %s: fixture refusal" server.uri)
      (Client.failure_to_string failure)
;;

let test_no_response_moves_to_the_next_destination () =
  with_env
  @@ fun ~sw ~net ~clock ->
  let closed_uri = "http://127.0.0.1:9/systemone" in
  let closed = { Client.endpoint = closed_uri; model = "jev-latest"; api_key = "k1" } in
  let server = serve ~sw ~net ~respond:(answers ~model:"jev-latest") in
  let second = { Client.endpoint = server.uri; model = "jev-latest"; api_key = "k2" } in
  match evaluate ~clock (closed, [ second ]) with
  | Error failure -> Alcotest.fail (Client.failure_to_string failure)
  | Ok evaluated ->
    Alcotest.(check string)
      "answered by the second"
      server.uri
      evaluated.destination.destination_uri;
    (match evaluated.passed_over with
     | [ { refusal = Client.Transport_failure _; destination_uri; _ } ] ->
       Alcotest.(check string) "the closed port is recorded" closed_uri destination_uri
     | _ -> Alcotest.fail "exactly one passed-over transport failure")
;;

let test_every_destination_refusing_is_recorded_in_order () =
  with_env
  @@ fun ~sw ~net ~clock ->
  let a = serve ~sw ~net ~respond:(refuses `Service_unavailable) in
  let b = serve ~sw ~net ~respond:(refuses `Too_many_requests) in
  let first = { Client.endpoint = a.uri; model = "jev-latest"; api_key = "ka" } in
  let second = { Client.endpoint = b.uri; model = "~typesafe/jev-latest"; api_key = "kb" } in
  match evaluate ~clock (first, [ second ]) with
  | Ok _ -> Alcotest.fail "both refused"
  | Error failure ->
    (match Client.attempts failure with
     | [ one; two ] ->
       Alcotest.(check string) "first asked first" a.uri one.destination_uri;
       Alcotest.(check string) "second asked second" b.uri two.destination_uri
     | asked -> Alcotest.failf "%d attempts" (List.length asked));
    let rendered = Client.failure_to_string failure in
    List.iter
      (fun needle ->
         Alcotest.(check bool) ("rendering mentions " ^ needle) true (contains rendered needle))
      [ a.uri; b.uri; "HTTP 503"; "HTTP 429" ];
    let json = Client.failure_to_yojson failure in
    Alcotest.(check string)
      "json kind"
      "every_destination_refused"
      Yojson.Safe.Util.(member "kind" json |> to_string);
    Alcotest.(check int)
      "json attempts"
      2
      Yojson.Safe.Util.(member "attempts" json |> to_list |> List.length)
;;

let test_toml_routes_keep_each_jobs_data_on_its_own_servers () =
  let module Config = Masc.System_one_config in
  with_env @@ fun ~sw ~net ~clock ->
  let shared = serve ~sw ~net ~respond:(answers ~model:"shared-v2") in
  let before_refusal = ref (fun () -> ()) in
  let primary = serve ~sw ~net ~respond:(fun request ->
    !before_refusal ();
    refuses `Service_unavailable request) in
  let reserve = serve ~sw ~net ~respond:(answers ~model:"private-v3") in
  let text = Printf.sprintf {|
[providers.probe]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[system_one]
destinations = [{ endpoint = %S, model = "shared", api_key_env = "TEST_SHARED_KEY" }]
context_review = true
workspace_memory_selection_enabled = true
excluded_keepers = ["excluded"]

[system_one.routes]
context_review = [
  { endpoint = %S, model = "internal", api_key_env = "TEST_INTERNAL_KEY" },
  { endpoint = %S, model = "private", api_key_env = "TEST_RESERVE_KEY" },
]
skill_applicability = [{ endpoint = %S, model = "skill", api_key_env = "TEST_SHARED_KEY" }]
[[system_one.routes.workspace_memory_selection]]
endpoint = %S
model = "memory"
api_key_env = "TEST_MEMORY_KEY"
|} shared.uri primary.uri reserve.uri shared.uri primary.uri in
  let policy = match Runtime_toml.parse_string text with
    | Ok config -> config.Runtime_schema.system_one
    | Error errors -> Alcotest.fail (String.concat ", " (List.map Runtime_toml.show_parse_error errors))
  in
  Masc_test_deps.with_process_env "TEST_SHARED_KEY" (Some "shared-key") @@ fun () ->
  Masc_test_deps.with_process_env "TEST_INTERNAL_KEY" (Some "internal-key") @@ fun () ->
  Masc_test_deps.with_process_env "TEST_RESERVE_KEY" (Some "private-key") @@ fun () ->
  Masc_test_deps.with_process_env "TEST_MEMORY_KEY" None @@ fun () ->
  Masc_test_deps.with_system_one_policy policy @@ fun () ->
  let route ?(keeper_id = "polisher") job = Config.for_keeper (Config.current ()) job ~keeper_id in
  let evaluate ~clock destinations = Client.evaluate ~clock ~destinations ~state ~questions () in
  let ask job =
    let destinations = match route job with
      | Error reason -> Alcotest.fail (Config.unavailable_reason_to_string reason)
      | Ok destinations -> destinations in
    match evaluate ~clock destinations with
    | Ok answer -> answer
    | Error failure -> Alcotest.fail (Client.failure_to_string failure)
  in
  let requests server =
    List.rev_map (fun (raw, header) -> model_sent raw, header) !(server.received)
  in
  let check_requests = Alcotest.(check (list (pair string (option string)))) in
  Alcotest.(check bool) "a route cannot opt a job in" true
    (route Skill_applicability = Error Config.Skill_applicability_disabled);
  Alcotest.(check bool) "even an explicit route honors exclusions" true
    (route ~keeper_id:"excluded" Context_review = Error Config.Keeper_excluded);
  Alcotest.(check bool) "the shared credential cannot arm a private route" true
    (route Workspace_memory_selection = Error Config.No_armed_destination);
  let result = ask Context_review in
  check_requests "the review went to its own first choice"
    [ "internal", Some "Bearer internal-key" ] (requests primary);
  check_requests "the reserve received only its own key and model"
    [ "private", Some "Bearer private-key" ] (requests reserve);
  Alcotest.(check string) "the answering model is observed" "private-v3" result.response.model;
  Alcotest.(check (pair string string)) "the receipt names the answering route"
    (reserve.uri, "private") (result.destination.destination_uri, result.destination.model);
  (match result.passed_over with
   | [ { destination_uri; model; refusal = Client.Http_response_failure { status; _ } } ] ->
     Alcotest.(check (triple string string int)) "the primary refusal is preserved"
       (primary.uri, "internal", 503) (destination_uri, model, status)
   | _ -> Alcotest.fail "the primary refusal was lost");
  check_requests "no private content was sent to the common destination" [] (requests shared);
  Masc_test_deps.with_process_env "TEST_RESERVE_KEY" None (fun () ->
    match route Context_review with
    | Ok destinations ->
      (match evaluate ~clock destinations with
       | Error { first_attempt; later_attempts = [] } ->
         Alcotest.(check string) "refusal stops inside the route" primary.uri first_attempt.destination_uri
       | Ok _ | Error _ -> Alcotest.fail "a refusal escaped the selected route")
    | Error _ -> Alcotest.fail "primary lost its independent key");
  check_requests "exhaustion did not cross the route boundary" [] (requests shared);
  ignore (ask Board_attention : Client.evaluated);
  check_requests "an unoverridden job uses the common list"
    [ "shared", Some "Bearer shared-key" ] (requests shared);
  let previously_armed = match route Context_review with
    | Ok route -> route
    | Error _ -> Alcotest.fail "the primary and its reserve should be callable"
  in
  before_refusal := (fun () ->
    Masc_test_deps.publish_system_one_policy { policy with excluded_keepers = [ "polisher" ] });
  (match evaluate ~clock previously_armed with
   | Error ({ later_attempts = [ { refusal = Client.Not_dispatched Policy_changed; _ } ]; _ } as failure) ->
     Alcotest.(check bool) "withdrawing a reserve cannot erase the primary's refusal" false
       (Client.withdrawn_before_dispatch failure)
   | _ -> Alcotest.fail "a save before failover did not withdraw the request");
  check_requests "a newly excluded Keeper never reaches the reserve"
    [ "private", Some "Bearer private-key" ] (requests reserve);
  check_requests "an exclusion cannot fall back to the common route"
    [ "shared", Some "Bearer shared-key" ] (requests shared)
;;

let () =
  Alcotest.run
    "system_one destinations"
    [ ( "walk"
      , [ Alcotest.test_case "TOML isolates jobs, reserves and opt-ins" `Quick
            test_toml_routes_keep_each_jobs_data_on_its_own_servers
        ; Alcotest.test_case
            "each destination keeps its latest outcome"
            `Quick
            test_each_destination_keeps_its_latest_outcome
        ; Alcotest.test_case
            "a request refusal still asks the next destination"
            `Quick
            test_a_request_refusal_still_asks_the_next_destination
        ; Alcotest.test_case
            "one destination renders as its refusal"
            `Quick
            test_one_destination_renders_as_its_refusal
        ; Alcotest.test_case
            "no response moves to the next destination"
            `Quick
            test_no_response_moves_to_the_next_destination
        ; Alcotest.test_case
            "every destination refusing is recorded in order"
            `Quick
            test_every_destination_refusing_is_recorded_in_order
        ] )
    ]
;;
