(* A package's exact-output request runs through the real declared HTTP walk
   against a loopback provider, then through Lane_addon_exact.run. Only the
   official-client process edge is injected; no live provider is used. *)
open Alcotest
open Masc
module F = Exact_output_fixture
module Exact = Lane_addon_exact
module Types = Lane_addon_types

let () = Mirage_crypto_rng_unix.use_default ()

let declaration_id = "quiz"
let lane_id = "quiz/author"

let schema =
  `Assoc
    [ "type", `String "object"
    ; "properties", `Assoc [ "question", `Assoc [ "type", `String "string" ] ]
    ; "required", `List [ `String "question" ]
    ; "additionalProperties", `Bool false
    ]

let package : Types.package =
  { id = "operator-quiz"; revision = "1"; title = "Exact runner fixture"
  ; ui_category = None; contributions = [ Types.Observe ]; command = [ "unused" ]
  ; directory = "/nonexistent"; skills_directory = None; action_tool = None
  ; state_storage = Types.Ephemeral; tool_invocation = Types.Direct; replacement_check = None; tool_hooks = []; worker_service = Types.Mcp_tools; exported_tools = []; outputs = []
  ; refresh_policy = Types.Every_hint; model_access = Types.Model_disabled
  ; exact_outputs = [ { Types.name = "author"; schema; request_schema=Types.Package_schema_only } ]; operator_asks = false; web_search = false
  ; shared_storage = false; host_request_listing = Types.One_answer
  ; binding_schema = None; presentation = Lane_addon_presentation.empty
  ; execution = Types.Container { runtime = Types.Docker; image = "unused"
      ; resources = { cpus = 0.5; memory_bytes = 134217728L; pids = Some 16; max_reply_bytes = 65536 } } }

let user text = `Assoc [ "role", `String "user"; "text", `String text ]
let assistant text = `Assoc [ "role", `String "assistant"; "text", `String text ]

let request ?schema ?guard ?(messages = [user "Write one question about the ledger."]) id =
  match
    Exact.request_of_json
      (`Assoc
         ([ "kind", `String "exact_output"; "request_id", `String id; "output", `String "author"
         ; "system", `String "You write quiz questions."
         ; "messages", `List messages ]
          @ (match guard with None -> [] | Some value -> ["route_guard", value; "unconfigured", `String "refuse"])
          @ (match schema with None -> [] | Some schema -> ["schema",schema])))
  with
  | Ok request -> request
  | Error detail -> fail detail

let question = `Assoc [ "question", `String "What does the ledger record?" ]
let refusal_body kind = Printf.sprintf {|{"error":{"message":"fixture refusal","type":%S}}|} kind

let with_case ?cli_config f =
  let base_path = Filename.temp_dir "lane-exact-runner-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       Masc_test_deps.with_workspace base_path
       @@ fun () ->
       F.with_official_client_runtimes ?config:cli_config
       @@ fun () ->
       Eio_main.run
       @@ fun env ->
       Eio.Switch.run
       @@ fun sw ->
       let net = Eio.Stdenv.net env in
       let clock = Eio.Stdenv.clock env in
       Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
       @@ fun () ->
       let store = Lane_addon_store.create ~root:(Filename.concat base_path "lane-addons") in
       f ~sw ~net ~clock ~base_path ~store)

let publish ?(lane_id = lane_id) ?(cli_slots = []) ?runtime_observations ?supports_image_input ~base_path targets =
  ignore
    (F.publish_registry ~lane_id ?runtime_observations
       ~slot_ids:(List.map (fun (target : F.target_fixture) -> target.id) targets)
       ~official_clients:cli_slots
       (F.resolver_snapshot ?supports_image_input ~source:base_path targets)
     : Runtime_exact_output_registry.t)

let publish_responses ?body_timeouts ~base_path targets =
  let module EO = Agent_core.Exact_output in
  let document=F.catalog_document ?body_timeouts ~source:base_path targets in
  let chat_path="request_path = \"/v1/chat/completions\"" in
  let lines=String.split_on_char '\n' document.contents in
  check bool "fixture has the expected chat path" true (List.mem chat_path lines);
  let document={document with contents=String.concat "\n" (List.map (fun line ->
    if String.equal line chat_path then "request_path = \"/v1/responses\"" else line) lines)} in
  let snapshot=match EO.load_resolver_snapshot ~catalog:(EO.Full_replacement document) () with
    | Ok snapshot -> snapshot | Error _ -> fail "Responses catalog fixture did not load" in
  ignore (F.publish_registry ~lane_id ~slot_ids:(List.map (fun (target : F.target_fixture) -> target.id) targets)
    ~official_clients:[] snapshot : Runtime_exact_output_registry.t)

let run_request ?(package=package) ?runner ?schema ?guard ?messages ~base_path ~store id =
  let runner = Option.value runner ~default:(Server_lane_addon_exact.runner ~base_path) in
  match Exact.run ~authorize_request:(Server_lane_addon_exact.authorize_request ~base_path) ~store ~declaration_id ~package ~runner (request ?schema ?guard ?messages id) with
  | Ok attempt -> attempt
  | Error detail -> fail detail

let original_receipt ~store id =
  match Eio_unix.run_in_systhread (fun () -> Exact.read_original_execution ~store
    ~declaration_id ~schema ~attempt_ordinal:1 (request id)) with
  | Ok (Exact.Completed_original result) -> result.receipt
  | Ok Exact.No_completed_original -> fail "actual original walk proof was not retained"
  | Error detail -> fail detail

let original_slot_observations ~store id = Eio_unix.run_in_systhread (fun () ->
  Exact.read_latest_slot_observations ~store ~declaration_id ~schema (request id))

(* Replace [field] of an object with [transform] of its value. *)
let change_field field transform = function
  | `Assoc fields -> `Assoc (List.map (fun (key,value) -> key,if key=field then transform value else value) fields)
  | _ -> fail "expected an object in the original receipt"

(* Apply [transform] to the payload of the receipt step at [index]. A step is
   written as its constructor and its payload. *)
let change_step index transform = change_field "steps" (function
  | `List steps -> `List (List.mapi (fun i step -> if i<>index then step else match step with
      | `List [kind;payload] -> `List [kind;transform payload]
      | _ -> fail "a step is its constructor and its payload") steps)
  | _ -> fail "the original receipt has no steps")

(* Each step of a retained receipt as its constructor and its slot. *)
let receipt_steps receipt =
  Yojson.Safe.Util.(Keeper_exact_walk_receipt.to_json receipt |> member "steps" |> to_list
    |> List.map (function
      | `List [`String kind;`String slot] -> kind,slot
      | `List [`String kind;(`Assoc _ as payload)] ->
        kind,(match payload |> member "slot_id",payload |> member "runtime_id" with
          | `String slot,_ | `Null,`String slot -> slot
          | _ -> fail "a step names its slot")
      | _ -> fail "a step is its constructor and its payload"))

let answered_by = function
  | Exact.Final (Exact.Call_final (Exact.Answered { output; slot; usage })) -> Some (Exact.checked_json output, slot, usage)
  | Exact.Final _ | Exact.Not_final _ -> None

let test_an_answer_that_matches_the_schema_is_answered () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    publish ~base_path [ { F.id = "glm"; base_url = server.base_url } ];
    (match answered_by (run_request ~base_path ~store "a1") with
     | Some (output, slot, usage) ->
       check bool "the answer is delivered" true (output = question);
       check string "from the slot that gave it" "glm" slot;
       check bool "with the provider's usage" true (usage = Some { Exact.input_tokens = 1; output_tokens = 1 })
     | None -> fail "a matching answer must be answered");
    match F.request_bodies server with
    | [ body ] ->
      let contains text =
        let rec at i = i + String.length text <= String.length body
                       && (String.sub body i (String.length text) = text || at (i + 1)) in
        at 0
      in
      check bool "the package's system text is sent" true (contains "You write quiz questions.");
      check bool "and its message" true (contains "Write one question about the ledger.")
    | bodies -> failf "expected one request, got %d" (List.length bodies))

let test_original_response_observations_are_bound_to_each_visit () =
  let response output = Yojson.Safe.to_string (`Assoc [
    "status",`String "completed";"error",`Null;"output",`List [`Assoc [
      "type",`String "message";"role",`String "assistant";"content",`List [`Assoc [
        "type",`String "output_text";"text",`String (Yojson.Safe.to_string output)]]]]]) in
  let wrong_body=response (`Assoc ["title",`String "x"]) and right_body=response question in
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let wrong=F.start_server ~sw ~net ~clock (F.Reply wrong_body) in
    let right=F.start_server ~sw ~net ~clock (F.Reply right_body) in
    publish_responses ~base_path [{F.id="first";base_url=wrong.base_url};{F.id="second";base_url=right.base_url}];
    check bool "second Responses visit answered" true
      (Option.is_some (answered_by (run_request ~base_path ~store "responses-v2")));
    let receipt=original_receipt ~store:(Lane_addon_store.create ~root:(Lane_addon_store.root store)) "responses-v2" in
    let observations=match original_slot_observations ~store "responses-v2" with
      | Ok (Some observations) -> observations | Ok None -> fail "original slot observations missing"
      | Error detail -> fail detail in
    check (list string) "passive capture retains both actual visited slots"
      ["first";"second"] (List.map (fun (visit:Exact_lane_slot_observation.t) -> visit.slot_id) observations);
    List.iter (fun (visit:Exact_lane_slot_observation.t) ->
      check (option string) "the physical Add-on output owns each visit" (Some lane_id) visit.lane_key;
      check bool "actual executor times were retained" true
        (visit.started_at<>None && visit.finished_at<>None)) observations;
    publish_responses ~base_path [{F.id="first";base_url=right.base_url};{F.id="second";base_url=right.base_url}];
    (match original_slot_observations ~store "responses-v2" with
     | Ok (Some ({binding=Exact_lane_slot_observation.Http binding;_}::_)) ->
       check string "republication cannot replace a historical endpoint"
         (wrong.base_url^"/v1/responses") binding.endpoint
     | Ok (None | Some _) -> fail "historical HTTP binding missing"
     | Error detail -> fail detail);
    let companion_dir=Filename.concat (Lane_addon_store.root store)
      (Lane_addon_exact_observation.directory ~declaration_id) in
    let companion=match Sys.readdir companion_dir with
      | [|name|] -> Filename.concat companion_dir name | _ -> fail "one original companion expected" in
    Fs_compat.save_file companion {|{"invalid":"diagnostic only"}|};
    check bool "damaged passive data is an explicit diagnostic read error" true
      (Result.is_error (original_slot_observations ~store "responses-v2"));
    check bool "authoritative original receipt survives diagnostic damage" true
      (Yojson.Safe.equal (Keeper_exact_walk_receipt.to_json receipt)
         (Keeper_exact_walk_receipt.to_json (original_receipt ~store "responses-v2")));
    check bool "retained answer still delivers without another provider call" true
      (Option.is_some (answered_by (run_request ~base_path ~store "responses-v2")));
    check (pair int int) "passive damage cannot replay either provider" (1,1)
      (F.post_count wrong,F.post_count right);
    let module Receipt=Keeper_exact_walk_receipt in
    let digest body=Agent_core_sha256.(to_hex (digest_string body)) in
    (match Receipt.response_observations receipt with
     | [first;second] ->
       check (list string) "original candidate order" ["first";"second"]
         [first.visit.candidate_id;second.visit.candidate_id];
       check (list int) "each slot is the first visit of its own flow" [1;1] [first.visit.ordinal;second.visit.ordinal];
       check bool "visits retain different call identities" true (first.call_id<>second.call_id);
       List.iter (fun (observed,body) ->
         check bool "Responses wire family" true (observed.Receipt.family=Receipt.Responses_codec);
         check (option int) "actual HTTP response" (Some 200) observed.http_status;
         check (option string) "digest of this visit's response body" (Some (digest body)) observed.body_sha256;
         check bool "same parse reports completed" true
           (observed.lifecycle=Some (Receipt.Observed_status Receipt.Completed)))
         [first,wrong_body;second,right_body]
     | [] | [_] | _ :: _ :: _ :: _ -> fail "the receipt should retain both actual response observations");
    let wire=Receipt.to_json receipt in
    let previous=change_field "version" (fun _ -> `Int 2) wire in
    check bool "a version 2 receipt is refused, since no proof holds one" true
      (Result.is_error (Receipt.of_json previous));
    let change_observations index f = change_step index (change_field "observations" f) wire in
    let observations_of position = match List.nth Yojson.Safe.Util.(wire |> member "steps" |> to_list) position with
      | `List [_;payload] -> Yojson.Safe.Util.member "observations" payload
      | _ -> fail "a step is its constructor and its payload" in
    let change_first field replacement = change_observations 0 (function
      | `List (`Assoc first::rest) -> `List (`Assoc (List.map (fun (key,value) ->
          key,if key=field then replacement else value) first)::rest)
      | _ -> fail "actual observations are missing") in
    let remove_first_body=change_observations 0 (function
      | `List (`Assoc first::rest) -> `List (`Assoc (List.map (fun (key,value) ->
          key,if key="body_sha256" || key="lifecycle" then `Null else value) first)::rest)
      | _ -> fail "actual observations are missing") in
    let swapped=wire
      |> change_step 0 (change_field "observations" (fun _ -> observations_of 1))
      |> change_step 1 (change_field "observations" (fun _ -> observations_of 0)) in
    let missing=change_observations 0 (function `List (_::rest) -> `List rest
      | _ -> fail "actual observations are missing") in
    List.iter (fun altered -> check bool "mismatched or missing visit evidence is refused" true
      (Result.is_error (Receipt.of_json altered)))
      [swapped;missing;remove_first_body;change_first "call_id" (`String "another-call");
       change_first "body_sha256" (`String (String.make 64 'a'));
       change_first "http_status" (`Int 429);
       change_first "lifecycle" (`List [`String "Observed_status";`List [`String "Queued"]]);
       change_first "lifecycle" (`List [`String "Unreadable_json"]);
       change_first "family" (`List [`String "Other_codec"])];
    let first_attempt transform = change_step 0 (change_field "flow" (change_field "attempts" (function
      | `List (first::rest) -> `List (transform first::rest)
      | _ -> fail "original attempts are missing"))) in
    let float_version=change_field "version" (function `Int version -> `Float (float_of_int version)
      | _ -> fail "original version is missing") in
    let float_dispatch=first_attempt (change_field "dispatch_count" (fun _ -> `Float 1.0)) in
    let float_ordinal=first_attempt (change_field "visit" (change_field "ordinal" (fun _ -> `Float 1.0))) in
    List.iter (fun original -> List.iter (fun alter ->
      check bool "integer fields refuse integral JSON floats" true (Result.is_error (Receipt.of_json (alter original))))
      [float_version;float_dispatch;float_ordinal]) [wire];
    let float_observation=change_observations 0 (function
      | `List (first::rest) -> `List (change_field "visit" (change_field "ordinal" (fun _ -> `Float 1.0)) first::rest)
      | _ -> fail "actual observations are missing") in
    check bool "an observation ordinal refuses an integral float" true
      (Result.is_error (Receipt.of_json float_observation));
    let erased_success = wire
      |> change_step 1 (change_field "observations" (function
        | `List [accepted] -> `List [
          accepted |> change_field "http_status" (fun _ -> `Null)
                   |> change_field "body_sha256" (fun _ -> `Null)
                   |> change_field "lifecycle" (fun _ -> `Null)]
        | _ -> fail "actual observations are missing"))
      |> change_step 1 (change_field "flow" (change_field "attempts" (function
        | `List [accepted] -> `List [change_field "phase" (fun _ -> `List [`String "Wire_started"]) accepted]
        | _ -> fail "original attempts are missing"))) in
    check bool "an accepted visit cannot erase its complete response" true
      (Result.is_error (Receipt.of_json erased_success));
    check int "first provider called once" 1 (F.post_count wrong);
    check int "second provider called once" 1 (F.post_count right))

let test_original_responses_parse_failure_keeps_wire_status () =
  let body={|{"status":"in_progress","output":[{"type":"function_call"}]}|} in
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server=F.start_server ~sw ~net ~clock (F.Reply body) in
    publish_responses ~base_path [{F.id="responses";base_url=server.base_url}];
    ignore (run_request ~base_path ~store "responses-invalid-output");
    let module Receipt=Keeper_exact_walk_receipt in
    let receipt=original_receipt ~store:(Lane_addon_store.create ~root:(Lane_addon_store.root store))
      "responses-invalid-output" in
    (match Receipt.response_observations receipt with
     | [observation] ->
       check (option int) "the wire status remains 200" (Some 200) observation.http_status;
       check (option string) "the malformed output body is still bound"
         (Some Agent_core_sha256.(to_hex (digest_string body))) observation.body_sha256;
       check bool "the same parse observed in_progress" true
         (observation.lifecycle=Some (Receipt.Observed_status Receipt.In_progress))
     | [] | _ :: _ :: _ -> fail "expected the original Responses observation");
    check int "observation read does not resend" 1 (F.post_count server))

let test_original_incomplete_responses_body_stays_unobserved () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server=F.start_server ~sw ~net ~clock (F.Incomplete_reply {|{"status":"queued"|}) in
    publish_responses ~body_timeouts:["responses",1.0] ~base_path [{F.id="responses";base_url=server.base_url}];
    ignore (run_request ~base_path ~store "responses-incomplete-body");
    let module Receipt=Keeper_exact_walk_receipt in
    let receipt=original_receipt ~store:(Lane_addon_store.create ~root:(Lane_addon_store.root store))
      "responses-incomplete-body" in
    (match Receipt.response_observations receipt with
     | [observation] ->
       check bool "the captured plan uses Responses" true (observation.family=Receipt.Responses_codec);
       check (option int) "actual response headers arrived" (Some 200) observation.http_status;
       check (option string) "an incomplete body has no complete digest" None observation.body_sha256;
       check bool "an incomplete body has no parsed lifecycle" true (observation.lifecycle=None)
     | [] | _ :: _ :: _ -> fail "expected one incomplete response observation");
    let unregistered_header=change_step 0 (change_field "observations" (function
      | `List [`Assoc observation] -> `List [`Assoc (List.map (fun (key,value) ->
          key,if key="http_status" then `Int 600 else value) observation)]
      | _ -> fail "expected one response observation")) (Receipt.to_json receipt) in
    check bool "a body deadline requires its successful response status" true
      (Result.is_error (Receipt.of_json unregistered_header));
    let terminal_body_deadline=change_step 0 (change_field "flow" (change_field "attempts" (function
      | `List [`Assoc attempt] -> `List [`Assoc (List.map (fun (key,value) ->
          key,if key="phase" then `List [`String "Terminal"] else value) attempt)]
      | _ -> fail "expected one response attempt"))) (Receipt.to_json receipt) in
    check bool "a body deadline cannot be a terminal response" true
      (Result.is_error (Receipt.of_json terminal_body_deadline));
    let module EO=Agent_core.Exact_output in
    let module Http_error = Agent_core.Llm_provider.Http_error in
    let network_failure=Keeper_exact_walk_failure.(api_observation
      (EO.Completion_failed {dispatch=EO.Generation_dispatch_started;
        error=Http_error.NetworkError {message="synthetic connection reset";kind=Http_error.Connection_reset}})
      |> api_observation_to_yojson) in
    let replaced=ref false in
    let rec replace_deadline = function
      | `List [`String "Body_deadline"] -> replaced:=true;network_failure
      | `List values -> `List (List.map replace_deadline values)
      | `Assoc fields -> `Assoc (List.map (fun (key,value) -> key,replace_deadline value) fields)
      | value -> value in
    let network_with_unregistered_header=replace_deadline unregistered_header in
    check bool "fixture replaced the original body deadline" true !replaced;
    check bool "an unregistered header remains representable after a network failure" true
      (Result.is_ok (Receipt.of_json network_with_unregistered_header));
    check int "proof read did not resend" 1 (F.post_count server))

let test_an_answer_outside_the_schema_advances () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let wrong = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response (`Assoc [ "title", `String "x" ]))) in
    let right = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    publish ~base_path [ { F.id = "first"; base_url = wrong.base_url }; { F.id = "second"; base_url = right.base_url } ];
    (match answered_by (run_request ~base_path ~store "a2") with
     | Some (_, slot, _) -> check string "the next slot answers" "second" slot
     | None -> fail "the second slot's answer must be answered");
    check int "the first slot was asked once" 1 (F.post_count wrong);
    let original=original_receipt ~store "a2" |> Keeper_exact_walk_receipt.to_json in
    let unsent_accepted=change_step 1 (change_field "flow" (change_field "attempts" (function
      | `List [`Assoc accepted] -> `List [`Assoc
          (List.map (fun (key,value) -> key,(match key with
            | "generation_sent" -> `Bool false | "dispatch_count" -> `Int 0
            | "phase" -> `List [`String "Before_wire"] | _ -> value)) accepted)]
      | _ -> fail "the accepted HTTP attempt is missing"))) original in
    check bool "an earlier slot's semantic generation cannot authorize an unsent accepted visit" true
      (Result.is_error (Keeper_exact_walk_receipt.of_json unsent_accepted)))

let test_every_answer_outside_the_schema_is_invalid_output () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response (`Assoc [ "title", `String "x" ]))) in
    publish ~base_path [ { F.id = "only"; base_url = server.base_url } ];
    (match run_request ~base_path ~store "a3" with
     | Exact.Final (Exact.Call_final (Exact.Invalid_output _)) -> ()
     | _ -> fail "an answer no slot could give must be invalid_output");
    check bool "and it is final: the next run does not call again" true
      (match run_request ~base_path ~store "a3" with Exact.Final (Exact.Call_final (Exact.Invalid_output _)) -> true | _ -> false);
    check int "one call" 1 (F.post_count server))

let limited_response =
  {|{"id":"output-limit","model":"fixture","choices":[{"index":0,"message":{"role":"assistant","content":"{\"question\":\"partial\"}"},"finish_reason":"length"}],"usage":{"prompt_tokens":1,"completion_tokens":1}}|}

let test_output_limit_retains_an_original_distinct_terminal () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server=F.start_server ~sw ~net ~clock (F.Reply limited_response) in
    publish ~base_path [{F.id="limited";base_url=server.base_url}];
    let original=run_request ~base_path ~store "original-output-limit" in
    let wire=match original with
      | Exact.Final (Exact.Call_final (Exact.Output_limit_reached _) as final) -> Exact.final_to_json final
      | Exact.Final _ | Exact.Not_final _ -> fail "an actual provider output limit must keep its typed terminal" in
    check bool "strict original result codec round trips the terminal" true
      (match Exact.final_of_json ~schema wire with
       | Ok (Exact.Call_final (Exact.Output_limit_reached _)) -> true
       | Ok _ | Error _ -> false);
    (match wire with
     | `Assoc fields -> check bool "unknown terminal fields are refused" true
         (Result.is_error (Exact.final_of_json ~schema (`Assoc (("permission",`Bool true)::fields))))
     | _ -> fail "terminal wire must be an object");
    check bool "blank output-limit detail is not a valid shared terminal" true
      (Result.is_error (Exact.final_of_json ~schema (`Assoc ["status",`String "output_limit_reached";"detail",`String " "])));
    let reopened=Lane_addon_store.create ~root:(Lane_addon_store.root store) in
    check bool "reopened original retains the terminal" true
      (original=run_request ~base_path ~store:reopened "original-output-limit");
    check int "recovery never redispatches that original request" 1 (F.post_count server))

let test_output_limit_still_advances_to_a_valid_http_candidate () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let limited=F.start_server ~sw ~net ~clock (F.Reply limited_response) in
    let valid=F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    publish ~base_path [{F.id="limited";base_url=limited.base_url};{F.id="valid";base_url=valid.base_url}];
    (match answered_by (run_request ~base_path ~store "limit-then-valid") with
     | Some (_,slot,_) -> check string "the original walk advances" "valid" slot
     | None -> fail "a valid later candidate must still answer");
    check int "the limited candidate ran once" 1 (F.post_count limited))

type remaining_slot = Busy | Auth | Configuration | Input
let test_output_limit_does_not_override_another_refusal kind () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let limited=F.start_server ~sw ~net ~clock (F.Reply limited_response) in
    let status,body=match kind with
      | Busy -> `Too_many_requests,refusal_body "rate_limit_error"
      | Auth -> `Unauthorized,refusal_body "authentication_error"
      | Configuration -> `Not_found,refusal_body "not_found_error"
      | Input -> `Bad_request,refusal_body "invalid_request_error" in
    let other=F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ -> status,body)) in
    publish ~base_path [{F.id="limited";base_url=limited.base_url};{F.id="other";base_url=other.base_url}];
    let outcome=run_request ~base_path ~store "limit-priority" in
    let expected=match kind,outcome with
      | Busy,Exact.Not_final (Exact.Provider_refused (Exact.Provider_unavailable _))
      | Auth,Exact.Not_final (Exact.Provider_refused (Exact.Provider_auth_refused _))
      | Configuration,Exact.Not_final (Exact.Provider_refused (Exact.Provider_configuration_refused _))
      | Input,Exact.Final (Exact.Call_final (Exact.Input_refused Exact.Invalid_request)) -> true
      | (Busy|Auth|Configuration|Input),(Exact.Final _|Exact.Not_final _) -> false in
    check bool "the original refusal priority is preserved" true expected)

let test_measurement_failure_is_not_a_terminal_input_size_refusal () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server=F.start_server ~sw ~net ~clock (F.Reply "not-a-token-measurement") in
    ignore (F.publish_registry ~lane_id ~slot_ids:["measurement"]
      (F.resolver_snapshot ~requires_token_measurement:true ~source:base_path
        [{F.id="measurement";base_url=server.base_url}]) : Runtime_exact_output_registry.t);
    (match run_request ~base_path ~store "measurement-unavailable" with
     | Exact.Not_final (Exact.Provider_refused (Exact.Provider_unavailable _)) -> ()
     | Exact.Final _ | Exact.Not_final _ -> fail "missing measurement is not proof that input is too big");
    let receipt=match Eio_unix.run_in_systhread (fun () -> Exact.read_original_execution ~store
      ~declaration_id ~schema ~attempt_ordinal:1 (request "measurement-unavailable")) with
      | Ok (Exact.Completed_original result) -> result.receipt
      | Ok Exact.No_completed_original -> fail "missing original measurement walk"
      | Error detail -> fail detail in
    check bool "measurement never grants a generation fact or an input refusal" true
      (Keeper_exact_walk_receipt.http_slot_answers receipt=[]);
    check (list string) "only token measurement was dispatched" ["/v1/messages/count_tokens"] (F.request_paths server))

let test_output_limit_keeps_the_original_cli_tail ~valid () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server=F.start_server ~sw ~net ~clock (F.Reply limited_response) in
    publish ~base_path ~cli_slots:[F.cli_primary_runtime] [{F.id="limited";base_url=server.base_url}];
    let calls=ref 0 in
    let cli_runner : Keeper_lane_cli_oneshot.runner = fun ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
      incr calls;Ok (if valid then Yojson.Safe.to_string question else "not JSON; output_limit_reached is only text here") in
    let runner=Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
    let outcome=run_request ~runner ~base_path ~store "output-limit-cli" in
    if valid then check bool "the later official client can still answer" true (Option.is_some (answered_by outcome))
    else check bool "an invalid later answer does not erase the actual output limit" true
      (match outcome with Exact.Final (Exact.Call_final (Exact.Output_limit_reached _)) -> true
       | Exact.Final _ | Exact.Not_final _ -> false);
    check int "the declared official-client candidate runs once" 1 !calls)

type capacity_evidence = Expired | Not_yet_valid | Boundary_unknown | Input_rejected
let test_original_capacity_evidence_keeps_its_retry_meaning kind () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let serving_constraint : F.serving_constraint = match kind with
      | Expired -> {checked_at_unix_s=0;expires_at_unix_s=1;accepted_through_tokens=1;rejected_from_tokens=3}
      | Not_yet_valid -> {checked_at_unix_s=1900000000;expires_at_unix_s=2000000000;accepted_through_tokens=1;rejected_from_tokens=3}
      | Boundary_unknown | Input_rejected ->
        {checked_at_unix_s=0;expires_at_unix_s=2000000000;accepted_through_tokens=1;rejected_from_tokens=3} in
    let measured=match kind with Input_rejected -> 3 | Expired | Not_yet_valid | Boundary_unknown -> 2 in
    let server=F.start_server ~sw ~net ~clock
      (F.Reply (Yojson.Safe.to_string (`Assoc ["input_tokens",`Int measured]))) in
    ignore (F.publish_registry ~lane_id ~slot_ids:["capacity-evidence"]
      (F.resolver_snapshot ~requires_token_measurement:true ~serving_constraint ~source:base_path
        [{F.id="capacity-evidence";base_url=server.base_url}]) : Runtime_exact_output_registry.t);
    let outcome=run_request ~base_path ~store "original-capacity-evidence" in
    let expected=match kind,outcome with
      | Input_rejected,Exact.Final (Exact.Call_final (Exact.Input_refused Exact.Input_capacity))
      | (Expired|Not_yet_valid|Boundary_unknown),Exact.Not_final (Exact.Provider_refused (Exact.Provider_unavailable _)) -> true
      | (Expired|Not_yet_valid|Boundary_unknown|Input_rejected),(Exact.Final _|Exact.Not_final _) -> false in
    check bool "only an actual input rejection is terminal" true expected;
    let expected_paths=match kind with
      | Expired | Not_yet_valid -> []
      | Boundary_unknown | Input_rejected -> ["/v1/messages/count_tokens"] in
    check (list string) "only valid evidence can reach measurement; generation never starts"
      expected_paths (F.request_paths server))

let test_a_refused_input_is_final () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server =
      F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ -> `Bad_request, refusal_body "invalid_request_error"))
    in
    publish ~base_path [ { F.id = "only"; base_url = server.base_url } ];
    match run_request ~base_path ~store "a4" with
    | Exact.Final (Exact.Call_final (Exact.Input_refused Exact.Invalid_request)) -> ()
    | _ -> fail "a 400 refusal of the request must be input_refused")

let test_a_slot_that_names_the_size_decides_the_refusal ~size_first () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let unnamed =
      F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ -> `Bad_request, refusal_body "invalid_request_error"))
    in
    let sized =
      F.start_server ~sw ~net ~clock
        (F.Reply_with (fun _ _ -> `Request_entity_too_large, refusal_body "invalid_request_error"))
    in
    let slots = [ { F.id = "unnamed"; base_url = unnamed.base_url }; { F.id = "sized"; base_url = sized.base_url } ] in
    publish ~base_path (if size_first then List.rev slots else slots);
    match run_request ~base_path ~store "size-named" with
    | Exact.Final (Exact.Call_final (Exact.Input_refused Exact.Request_body_refused)) -> ()
    | _ -> fail "a walk where one slot names the size must end on that refusal")

(* The end of a walk names one refusal. Its proof says of each slot whether
   that slot refused the input. *)
let test_the_proof_says_which_slots_refused_the_input () =
  let module W = Keeper_exact_walk_failure in
  let outside_schema = F.openai_response (`Assoc [ "title", `String "x" ]) in
  let refused status = status, refusal_body "invalid_request_error" in
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    List.iteri (fun index (what, replies, client, expected) ->
      let targets = List.mapi (fun slot reply ->
          let server = F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ -> reply)) in
          { F.id = Printf.sprintf "slot-%d" slot; base_url = server.base_url }) replies in
      publish ~base_path ~cli_slots:(match client with None -> [] | Some _ -> [ F.cli_primary_runtime ]) targets;
      let cli_runner : Keeper_lane_cli_oneshot.runner = fun ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
        match client with Some reply -> reply | None -> fail "the lane has no client slot" in
      let id = Printf.sprintf "refusals-%d" index in
      (match run_request ~runner:(Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner)
          ~base_path ~store id with
       | Exact.Final (Exact.Call_final (Exact.Input_refused _)) -> ()
       | Exact.Final _ | Exact.Not_final _ -> fail (what ^ ": the walk must end on the refusal"));
      check bool what true (Keeper_exact_walk_receipt.input_answers (original_receipt ~store id) = expected))
      [ "both slots refuse", [ refused `Bad_request; refused `Request_entity_too_large ], None,
          [ W.Input_refused; W.Input_refused ]
      ; "a slot answers outside the schema", [ refused `Bad_request; `OK, outside_schema ], None,
          [ W.Input_refused; W.Not_refused ]
      ; "a slot hits its output limit", [ `OK, limited_response; refused `Bad_request ], None,
          [ W.Not_refused; W.Input_refused ]
      ; "a client answers outside the schema", [ refused `Bad_request ], Some (Ok {|{"title":"x"}|}),
          [ W.Input_refused; W.Not_refused ]
      ; "a status that no refusal has", [ refused `Conflict ], None, [ W.Not_refused ] ])

let test_a_rate_limit_is_not_final_and_is_sent_again () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server =
      F.start_server ~sw ~net ~clock
        (F.Reply_with (fun index _ ->
           if index = 0 then `Too_many_requests, refusal_body "rate_limit_error"
           else `OK, F.openai_response question))
    in
    publish ~base_path [ { F.id = "only"; base_url = server.base_url } ];
    (match run_request ~base_path ~store "a5" with
     | Exact.Not_final (Exact.Provider_refused (Exact.Provider_unavailable _)) -> ()
     | _ -> fail "a rate limit must not end the request");
    check bool "the next trigger sends again and answers" true (answered_by (run_request ~base_path ~store "a5") <> None);
    check int "two calls" 2 (F.post_count server))

let test_provider_error_type_is_not_exposed_in_the_refusal_detail () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let credential = "sk-fixtureCredentialForExactOutput" in
    let body =
      Yojson.Safe.to_string
        (`Assoc
           [ "error", `Assoc [ "message", `String "provider error"; "type", `String credential ] ])
    in
    let server = F.start_server ~sw ~net ~clock (F.Reply body) in
    publish ~base_path [ { F.id = "only"; base_url = server.base_url } ];
    (match run_request ~base_path ~store "provider-error-type" with
     | Exact.Not_final (Exact.Provider_refused (Exact.Provider_unavailable { detail })) ->
       check bool "the typed failure remains visible" true
         (Astring.String.is_infix ~affix:"provider_reported_error" detail);
       check bool "the provider's credential-shaped type is absent" false
         (Astring.String.is_infix ~affix:credential detail)
     | Exact.Final _ | Exact.Not_final _ -> fail "expected the typed provider failure");
    let reopened = Lane_addon_store.create ~root:(Lane_addon_store.root store) in
    (match Eio_unix.run_in_systhread (fun () ->
       Exact.read_original_execution ~store:reopened ~declaration_id ~schema ~attempt_ordinal:1
         (request "provider-error-type")) with
     | Ok (Exact.Completed_original { outcome = Exact.Call_refused (Exact.Provider_unavailable { detail }); _ }) ->
       check bool "reopened refusal detail does not contain the credential" false
         (Astring.String.is_infix ~affix:credential detail)
     | Ok (Exact.Completed_original _) | Ok Exact.No_completed_original | Error _ ->
       fail "expected the retained provider failure");
    check int "only the original request was sent" 1 (F.post_count server))

let test_an_auth_refusal_is_not_final () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server =
      F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ -> `Unauthorized, refusal_body "authentication_error"))
    in
    publish ~base_path [ { F.id = "only"; base_url = server.base_url } ];
    match run_request ~base_path ~store "a6" with
    | Exact.Not_final (Exact.Provider_refused (Exact.Provider_auth_refused _)) -> ()
    | _ -> fail "an authentication refusal must not end the request")

let test_a_slot_that_may_pass_keeps_the_request_open () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let busy = F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ -> `Too_many_requests, refusal_body "rate_limit_error")) in
    let refusing = F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ -> `Bad_request, refusal_body "invalid_request_error")) in
    publish ~base_path [ { F.id = "busy"; base_url = busy.base_url }; { F.id = "refusing"; base_url = refusing.base_url } ];
    match run_request ~base_path ~store "a7" with
    | Exact.Not_final (Exact.Provider_refused (Exact.Provider_unavailable _)) -> ()
    | _ -> fail "an input refusal must not end the request while another slot may still answer")

let fixture_runtime runtime_id =
  match Runtime.get_runtime_by_id runtime_id with
  | Some runtime -> runtime
  | None -> failf "fixture runtime %s must exist" runtime_id

let route_guard model ids =
  `Assoc ["model", `String model; "slots", `List (List.map (fun id -> `String id) ids)]

let test_admitted_model_and_order_are_bound_to_a_review () =
  let model = "masc-exact-fixture-model-0" in
  let guard = route_guard model ["one"] in
  let checked = request ~guard "frozen" in
  let wire = Exact.request_to_json checked in
  (match Exact.request_of_json wire with
   | Ok again -> check string "stable guard" (Exact.digest checked) (Exact.digest again)
   | Error detail -> fail detail);
  (match wire with
   | `Assoc fields ->
     List.iter (fun bad ->
       let body = `Assoc (("route_guard", bad) :: List.remove_assoc "route_guard" fields) in
       check bool "malformed guard rejected" true (Result.is_error (Exact.request_of_json body)))
       [ `Null; `Assoc []; `Assoc ["model",`String " "]; `Assoc ["model",`String model;"slots",`Null];
         route_guard "" ["one"]; route_guard model []; route_guard model ["one";"one"];
         `Assoc ["model",`String model;"slots",`List [`String "one"];"extra",`Null] ]
   | _ -> fail "expected request object");
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    publish ~base_path [ { F.id = "one"; base_url = server.base_url } ];
    List.iter (fun (id, guard) ->
      match run_request ~base_path ~store ~guard id with
      | Exact.Final (Exact.Not_allowed _) -> ()
      | _ -> fail "stale route must not dispatch")
      [ "wrong-model", route_guard "other" ["one"]; "wrong-seat", route_guard model ["two"];
        "lost-fallback", route_guard model ["one";"two"] ];
    check int "no requests for changed assignments" 0 (List.length (F.request_bodies server));
    check bool "matching assignment" true (Option.is_some (answered_by (run_request ~base_path ~store ~guard "frozen")));
    check bool "a new guard is not the retained answer" true
      (run_request ~base_path ~store ~guard:(route_guard "other" ["one"]) "frozen" = Exact.Final Exact.Request_id_reused);
    check int "only the pinned request ran" 1 (List.length (F.request_bodies server)))

(* A model can be served by other accounts from one call to the next. The
   guard names the model, so the request and its digest stay the same. *)
let test_a_guard_without_slots_follows_the_accounts_of_its_model () =
  let model = "masc-exact-fixture-model-0" in
  let guard = `Assoc [ "model", `String model ] in
  let checked = request ~guard "first" in
  check bool "no slot is written" true
    (Yojson.Safe.Util.member "route_guard" (Exact.request_to_json checked) = guard);
  (match Exact.request_of_json (Exact.request_to_json checked) with
   | Ok again -> check string "stable guard" (Exact.digest checked) (Exact.digest again)
   | Error detail -> fail detail);
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    let publish ids = publish ~base_path (List.map (fun id -> { F.id; base_url = server.base_url }) ids) in
    let answering_slot id =
      match answered_by (run_request ~base_path ~store ~guard id) with
      | Some (_, slot, _) -> slot
      | None -> failf "%s must be answered" id
    in
    publish [ "account" ];
    check string "the only account answers" "account" (answering_slot "first");
    publish [ "renamed" ];
    check string "its successor answers" "renamed" (answering_slot "second");
    check string "a retained answer keeps its slot" "account" (answering_slot "first");
    check int "one call each" 2 (List.length (F.request_bodies server));
    (* The fixture gives each target of a lane its own model. *)
    publish [ "renamed"; "another-model" ];
    (match run_request ~base_path ~store ~guard "third" with
     | Exact.Final (Exact.Not_allowed _) -> ()
     | _ -> fail "a lane with another model must be refused");
    check int "nothing is sent to it" 2 (List.length (F.request_bodies server)))

let test_cli_guard_is_checked_before_the_prompt () =
  with_case (fun ~sw:_ ~net:_ ~clock:_ ~base_path ~store ->
    let id = F.cli_primary_runtime in
    publish ~base_path ~cli_slots:[id] [];
    let called = ref 0 in
    let cli_runner : Keeper_lane_cli_oneshot.runner = fun ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
      incr called; Ok (Yojson.Safe.to_string question) in
    let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
    let run model = run_request ~base_path ~store ~runner ~guard:(route_guard model [id]) in
    (match run "different" "stale" with
     | Exact.Final (Exact.Not_allowed _) -> ()
     | _ -> fail "mismatched client must be refused");
    check int "no attempt" 0 !called;
    let model = (fixture_runtime id).model.api_name in
    check bool "current model answers" true (Option.is_some (answered_by (run model "current")));
    check int "one prompt" 1 !called)

(* What the host retained for one request: "started" for a started call,
   otherwise the not-final reason it recorded. *)
let attempt_labels ~store id =
  match Lane_addon_store.load_exact_request store ~declaration_id ~request_id:id with
  | Error detail -> fail detail
  | Ok None -> fail "the request must be recorded"
  | Ok (Some json) ->
    List.map
      (function
        | `Assoc fields when List.mem_assoc "started" fields -> "started"
        | `Assoc fields ->
          (match List.assoc_opt "reason" fields with
           | Some (`String reason) -> reason
           | Some _ | None -> "unlabelled")
        | _ -> "unlabelled")
      Yojson.Safe.Util.(json |> member "attempts" |> to_list)

(* RFC-exact-lane-waits-for-a-stated-reset R4: when the provider stated a
   reset for the account every slot runs on, the runner calls no slot and the
   host retains a deferral without a Started attempt. Before the rule every
   host event started a call the provider refused (85 on 2026-11-09). Both
   official-client fixture runtimes share one Claude Code account. *)
let test_a_lane_whose_every_slot_waits_starts_nothing () =
  with_case (fun ~sw:_ ~net:_ ~clock:_ ~base_path ~store ->
    publish ~base_path ~cli_slots:[ F.cli_primary_runtime; F.cli_secondary_runtime ] [];
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let resets_at = Time_compat.now () +. 3600.0 in
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Runtime_instance.quota_scope_of_runtime (fixture_runtime F.cli_primary_runtime)) ~resets_at;
      let calls = ref [] in
      let cli_runner : Keeper_lane_cli_oneshot.runner =
        fun ~runtime:{ Runtime_instance.id = runtime_id; _ } ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
        calls := runtime_id :: !calls;
        Ok (Yojson.Safe.to_string question)
      in
      let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
      (match run_request ~runner ~base_path ~store "h1" with
       | Exact.Not_final (Exact.Lane_unavailable (Exact.Every_slot_held { until })) ->
         check (float 0.0) "the lane waits for the reset the provider stated" resets_at until
       | _ -> fail "a lane whose every slot waits must end held, uncalled");
      check (list string) "no client was started" [] !calls;
      check (list string) "the host retains one deferral and no Started attempt"
        [ "every_slot_held" ] (attempt_labels ~store "h1")))

let antigravity_accounts ~official ~secondary =
  Printf.sprintf
    {|[providers.official]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
credentials = {type = "file", path = %S}
max-concurrent = 1

[providers.secondary]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
credentials = {type = "file", path = %S}
max-concurrent = 1

|}
    official secondary

(* An order's runtime spends the pool the shipped settings give its model. *)
let shipped_pools =
  {|[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "antigravity", model = "claude-sonnet-5-5-high", accounts = ["official"] }]

[runtime.orders.companion]
steps = [{ service = "antigravity", model = "gemini-3.8-flash-high", accounts = ["official"] }]

[runtime.orders.third]
steps = [{ service = "antigravity", model = "claude-sonnet-5-5-high", accounts = ["secondary"] }]

[runtime.services.antigravity.models.claude-sonnet-5-5-high]
max-context = 8192

[runtime.services.antigravity.models."gemini-3.8-flash-high"]
max-context = 8192
|}

let test_model_pool_wakes_exact () =
  let module Usage = Runtime_provider_usage_window in
  let module Registry = Runtime_exact_output_registry in
  with_case (fun ~sw:_ ~net:_ ~clock:_ ~base_path ~store ->
    let oauth name =
      let path = Filename.concat base_path (name ^ ".json") in
      Out_channel.with_open_bin path (fun oc ->
        output_string oc (Masc_test_deps.antigravity_oauth_fixture name));
      path
    in
    let account = oauth "exact-usage" and second = oauth "exact-second" in
    let config_path = Filename.concat base_path "runtime.toml" in
    let id = "official.claude-sonnet-5-5-high"
    and companion = "official.gemini-3.8-flash-high"
    and third = "secondary.claude-sonnet-5-5-high" in
    Out_channel.with_open_bin config_path (fun oc ->
      output_string oc (antigravity_accounts ~official:account ~secondary:second ^ shipped_pools));
    (match Runtime.init_default ~config_path with
     | Ok () -> ()
     | Error detail -> fail detail);
    let publish_lane () =
      let runtime_observations =
        Runtime.exact_output_runtime_observations (Runtime.get_runtimes ()) in
      let lane key runtime : Runtime_schema.exact_output_lane_decl =
        { owner = Option.get (Runtime_schema.exact_lane_owner_of_key key)
        ; enabled = true
        ; steps = Own []
        ; slot_ids = [runtime]
        ; max_output_tokens = Some F.fixture_max_output_tokens
         }
      in
      let lanes =
        [lane lane_id id; lane "quiz/review" companion; lane "quiz/translate" third]
      in
      match Registry.publish ~runtime_observations ~lanes
              ~cli_runtime_ids:(List.concat_map (fun (l : Runtime_schema.exact_output_lane_decl) ->
                l.slot_ids) lanes)
              (F.resolver_snapshot ~source:base_path []) with
      | Ok _ -> ()
      | Error e -> fail (Registry.publication_error_to_string e)
    in
    publish_lane ();
    let scope_of id = Runtime_instance.quota_scope_of_runtime (fixture_runtime id) in
    let scope = scope_of id in
    check bool "one account, different pools" true
      (Runtime_quota_window.scope_equal scope (scope_of companion));
    check bool "another account, same pool" false
      (Runtime_quota_window.scope_equal scope (scope_of third));
    let now = Time_compat.now () in
    let until = Float.ceil (now +. 3600.) in
    let report =
      let raw = Yojson.Safe.from_string
        {|{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[
           {"name":"third","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":0}]},
           {"name":"other","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":1}]}
         ]}}}|} in
      match Usage.decode_antigravity_usage raw with
      | Ok report ->
        { report with windows = List.map
            (fun (w : Usage.window) -> { w with resets_at = Some (int_of_float until) })
            report.windows }
      | Error e -> fail (Usage.decode_error_to_string e)
    in
    Usage.record ~scope ~observed_at:now report;
    let calls = ref [] in
    let cli_runner : Keeper_lane_cli_oneshot.runner =
      fun ~runtime ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
        calls := runtime.id :: !calls;
        Ok (Yojson.Safe.to_string question)
    in
    let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
    let run () = run_request ~runner ~base_path ~store "model-wake" in
    (match run () with
     | Exact.Not_final (Exact.Lane_unavailable (Exact.Every_slot_held { until = at })) ->
       check (float 0.) "provider reset" until at
     | _ -> fail "a model-only wait must hold the exact request");
    check (list string) "a held call sends nothing" [] !calls;
    let woken = ref [] in
    let watch id =
      Registry.subscribe_lane_changes ~lane_id:id (fun () -> woken := id :: !woken)
    in
    let subscriptions = List.map watch [lane_id; "quiz/review"; "quiz/translate"] in
    Fun.protect ~finally:(fun () -> List.iter (fun stop -> stop ()) subscriptions) (fun () ->
      publish_lane ();
      Usage.record ~scope ~observed_at:(now +. 1.) report;
      check (list string) "same reset and binding preserve the suspension" [] !woken;
      Usage.record ~scope ~observed_at:(now +. 2.) { report with windows = [] };
      check (list string) "wake only the matching lane, once" [lane_id] !woken;
      (match answered_by (run ()) with
       | Some (_, slot, _) -> check string "resumed with the original slot" id slot
       | None -> fail "the retained request can now be answered");
      check (list string) "one client invocation" [id] !calls))
;;

(* The Candle loop of 2026-11-09: each maintenance pulse read the retained
   appraisal, the read woke the Add-on host, and the host ran the same
   request again through Lane_addon_exact.run (lane_addon_runtime.ml, host
   cycle). Every run started a call the provider refused. Before the stated
   reset, no wake starts one now. The reset is a whole second, as Claude Code
   states it; the store writes that as an integer, which every later wake
   reads back with the retained record. *)
let test_no_wake_before_the_reset_starts_a_call () =
  with_case (fun ~sw:_ ~net:_ ~clock:_ ~base_path ~store ->
    publish ~base_path ~cli_slots:[ F.cli_primary_runtime; F.cli_secondary_runtime ] [];
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let resets_at = Float.ceil (Time_compat.now () +. 3600.0) in
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Runtime_instance.quota_scope_of_runtime (fixture_runtime F.cli_primary_runtime)) ~resets_at;
      let calls = ref [] in
      let cli_runner : Keeper_lane_cli_oneshot.runner =
        fun ~runtime:{ Runtime_instance.id = runtime_id; _ } ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
        calls := runtime_id :: !calls;
        Ok (Yojson.Safe.to_string question)
      in
      let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
      for wake = 1 to 3 do
        match run_request ~runner ~base_path ~store "h3" with
        | Exact.Not_final (Exact.Lane_unavailable (Exact.Every_slot_held { until })) ->
          check (float 0.0) (Printf.sprintf "wake %d waits for the stated reset" wake) resets_at until
        | _ -> failf "wake %d must end held, uncalled" wake
      done;
      check (list string) "no wake started a client" [] !calls;
      check (list string) "each wake retains one held deferral and no Started attempt"
        [ "every_slot_held"; "every_slot_held"; "every_slot_held" ]
        (attempt_labels ~store "h3")))

(* R5 when only some slots wait: a held slot ends the call as a slot that
   refused for its account's rest would, minus the call. A walked slot's input
   refusal then cannot end the request, as when the held slot was called and
   answered 429 (test_a_slot_that_may_pass_keeps_the_request_open). The
   receipt checks that its steps cover the walked slots, so a held slot left
   without its step would raise instead of returning. *)
let test_a_held_slot_keeps_the_request_open_without_a_call () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let held = F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ -> `Too_many_requests, refusal_body "rate_limit_error")) in
    let refusing = F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ -> `Bad_request, refusal_body "invalid_request_error")) in
    let runtime = fixture_runtime "stub-http.stub-model" in
    let candidate = runtime.Runtime_instance.candidate_backpressure in
    publish ~base_path
      ~runtime_observations:
        [ ( "held"
          , { Runtime_exact_output_registry.candidate
            ; quota_scope = Runtime_instance.quota_scope_of_runtime runtime
            ; window = None } ) ]
      [ { F.id = "held"; base_url = held.base_url }; { F.id = "refusing"; base_url = refusing.base_url } ];
    Fun.protect ~finally:(fun () -> Runtime_candidate_backpressure.note_candidate_success ~started_at:Float.infinity ~candidate) (fun () ->
      Runtime_candidate_backpressure.note_rate_limit ~candidate ~retry_after:(Some 3600.0);
      (match run_request ~base_path ~store "h2" with
       | Exact.Not_final (Exact.Provider_refused (Exact.Provider_unavailable _)) -> ()
       | _ -> fail "an input refusal must not end the request while a held slot may still answer");
      check int "the held slot is not called" 0 (F.post_count held);
      check int "the walked slot is called once" 1 (F.post_count refusing)))

(* RFC-exact-request-skips-a-slot-that-refused-its-input 3.2. Each case holds
   the slot "held" by its own Retry-After and puts one walked slot beside it.
   [body] gets [publish_beside], which publishes the lane with the given
   walked slots after "held", and [release], which ends the hold. *)
let too_large = F.Reply_with (fun _ _ -> `Request_entity_too_large, refusal_body "invalid_request_error")

let with_a_held_slot ~base_path ~held body =
  let runtime = fixture_runtime "stub-http.stub-model" in
  let candidate = runtime.Runtime_instance.candidate_backpressure in
  let publish_beside ?cli_slots (walked : F.target_fixture list) =
    publish ~base_path ?cli_slots
      ~runtime_observations:
        [ ( "held"
          , { Runtime_exact_output_registry.candidate
            ; quota_scope = Runtime_instance.quota_scope_of_runtime runtime
            ; window = None } ) ]
      ({ F.id = "held"; base_url = held } :: walked)
  in
  let release () = Runtime_candidate_backpressure.note_candidate_success ~started_at:Float.infinity ~candidate in
  Fun.protect ~finally:release (fun () ->
    Runtime_candidate_backpressure.note_rate_limit ~candidate ~retry_after:(Some 3600.0);
    body ~publish_beside ~release)

let open_after_a_refusal label = function
  | Exact.Not_final (Exact.Provider_refused (Exact.Provider_unavailable _)) -> ()
  | _ -> fail label

(* A slot whose provider refused the request for its size is sent it once
   while another slot waits; the next wake calls nothing. Once nothing waits,
   the walk sends to every slot, so the walk that ends the request carries
   each slot's refusal. *)
let test_a_size_refusal_is_not_sent_again_while_a_slot_waits () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let held = F.start_server ~sw ~net ~clock too_large in
    let sized = F.start_server ~sw ~net ~clock too_large in
    with_a_held_slot ~base_path ~held:held.base_url (fun ~publish_beside ~release ->
      publish_beside [ { F.id = "sized"; base_url = sized.base_url } ];
      open_after_a_refusal "a size refusal beside a held slot must not end the request"
        (run_request ~base_path ~store "skip1");
      (match run_request ~base_path ~store "skip1" with
       | Exact.Not_final (Exact.Lane_unavailable (Exact.Every_slot_held _)) -> ()
       | _ -> fail "with the other slot refused for size, the lane has only the held slot left");
      check int "the slot that refused the size is sent the request once" 1 (F.post_count sized);
      check int "the held slot is not called" 0 (F.post_count held);
      check (list string) "the second wake retains a held deferral and no Started attempt"
        [ "provider_unavailable"; "every_slot_held" ] (attempt_labels ~store "skip1");
      release ();
      (match run_request ~base_path ~store "skip1" with
       | Exact.Final (Exact.Call_final (Exact.Input_refused Exact.Request_body_refused)) -> ()
       | _ -> fail "with no slot waiting, the walk must send to every slot and end on their refusals");
      check int "the slot that waited is sent the request" 1 (F.post_count held);
      check int "the slot that refused before is sent the request again" 2 (F.post_count sized)))

(* A 400 names no cause, so it does not say the size was refused. *)
let test_an_unnamed_refusal_is_sent_again_while_a_slot_waits () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let held = F.start_server ~sw ~net ~clock too_large in
    let unnamed =
      F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ -> `Bad_request, refusal_body "invalid_request_error"))
    in
    with_a_held_slot ~base_path ~held:held.base_url (fun ~publish_beside ~release:_ ->
      publish_beside [ { F.id = "unnamed"; base_url = unnamed.base_url } ];
      open_after_a_refusal "the first wake stays open" (run_request ~base_path ~store "skip2");
      open_after_a_refusal "the second wake calls the slot again" (run_request ~base_path ~store "skip2");
      check int "the slot is sent the request on each wake" 2 (F.post_count unnamed)))

(* The refusal belongs to the target that gave it. The same slot id naming
   another target is sent the request. *)
let test_a_slot_with_another_target_is_sent_the_request () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let held = F.start_server ~sw ~net ~clock too_large in
    let refusing = F.start_server ~sw ~net ~clock too_large in
    let answering = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    with_a_held_slot ~base_path ~held:held.base_url (fun ~publish_beside ~release:_ ->
      publish_beside [ { F.id = "moved"; base_url = refusing.base_url } ];
      open_after_a_refusal "the first target refuses the size" (run_request ~base_path ~store "skip3");
      publish_beside [ { F.id = "moved"; base_url = answering.base_url } ];
      check bool "the slot's new target answers" true
        (answered_by (run_request ~base_path ~store "skip3") <> None);
      check int "the first target was sent the request once" 1 (F.post_count refusing);
      check int "the new target was sent the request once" 1 (F.post_count answering)))

(* The refusal belongs to the schema that was sent. The package output's
   schema is what a request without its own schema sends, so another package
   schema is another request to the provider. *)
let test_a_slot_is_sent_the_request_under_another_schema () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let held = F.start_server ~sw ~net ~clock too_large in
    let sized = F.start_server ~sw ~net ~clock too_large in
    with_a_held_slot ~base_path ~held:held.base_url (fun ~publish_beside ~release:_ ->
      publish_beside [ { F.id = "sized"; base_url = sized.base_url } ];
      open_after_a_refusal "the first schema is refused for size" (run_request ~base_path ~store "skip5");
      let other_schema =
        `Assoc
          [ "type", `String "object"
          ; "properties",
            `Assoc [ "question", `Assoc [ "type", `String "string" ]; "hint", `Assoc [ "type", `String "string" ] ]
          ; "required", `List [ `String "question" ]
          ; "additionalProperties", `Bool false
          ]
      in
      let package =
        { package with
          exact_outputs =
            [ { Types.name = "author"; schema = other_schema; request_schema = Types.Package_schema_only } ] }
      in
      open_after_a_refusal "the slot is sent the request under the other schema"
        (run_request ~package ~base_path ~store "skip5");
      check int "the slot is sent the request once per schema" 2 (F.post_count sized)))

(* The newest proof that sent to a slot decides for it. A slot that refused
   the size and later failed another way is sent the request again. *)
let test_the_newest_answer_of_a_slot_decides () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let held =
      F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ -> `Too_many_requests, refusal_body "rate_limit_error"))
    in
    let changing =
      F.start_server ~sw ~net ~clock
        (F.Reply_with (fun index _ ->
           if index = 0 then `Request_entity_too_large, refusal_body "invalid_request_error"
           else `Internal_server_error, refusal_body "api_error"))
    in
    with_a_held_slot ~base_path ~held:held.base_url (fun ~publish_beside ~release ->
      publish_beside [ { F.id = "changing"; base_url = changing.base_url } ];
      open_after_a_refusal "the slot refuses the size beside the held slot"
        (run_request ~base_path ~store "skip6");
      release ();
      open_after_a_refusal "with nothing held both slots are called and neither ends the request"
        (run_request ~base_path ~store "skip6");
      check int "the slot was sent the request again once nothing was held" 2 (F.post_count changing);
      let runtime = fixture_runtime "stub-http.stub-model" in
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:runtime.Runtime_instance.candidate_backpressure ~retry_after:(Some 3600.0);
      open_after_a_refusal "the slot's newest answer is not a size refusal, so it is called"
        (run_request ~base_path ~store "skip6");
      check int "the slot is sent the request on the held wake" 3 (F.post_count changing)))

let attempt_receipt ~store ~attempt_ordinal id =
  match Eio_unix.run_in_systhread (fun () -> Exact.read_original_execution ~store
    ~declaration_id ~schema ~attempt_ordinal (request id)) with
  | Ok (Exact.Completed_original result) -> result.receipt
  | Ok Exact.No_completed_original -> fail "the walk left no proof"
  | Error detail -> fail detail

let excluded ~store ~attempt_ordinal id =
  Yojson.Safe.Util.(
    Keeper_exact_walk_receipt.to_json (attempt_receipt ~store ~attempt_ordinal id) |> member "excluded" |> to_list
    |> List.map to_string)

let held_steps receipt =
  List.filter_map (fun (kind,slot) -> if kind="Held" then Some slot else None) (receipt_steps receipt)

(* A walk that leaves a slot out still runs when a CLI slot can be called. Its
   receipt records the left-out slot as an exclusion and the held slot as a
   step the walk passed without a call. *)
let test_a_left_out_slot_is_an_exclusion_in_the_receipt () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let held = F.start_server ~sw ~net ~clock too_large in
    let sized = F.start_server ~sw ~net ~clock too_large in
    with_a_held_slot ~base_path ~held:held.base_url (fun ~publish_beside ~release:_ ->
      publish_beside ~cli_slots:[ F.cli_primary_runtime ] [ { F.id = "sized"; base_url = sized.base_url } ];
      let calls = ref 0 in
      let cli_runner : Keeper_lane_cli_oneshot.runner =
        fun ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
        incr calls;
        if !calls = 1 then Ok "not json" else Ok (Yojson.Safe.to_string question)
      in
      let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
      open_after_a_refusal "the first wake stays open beside the held slot"
        (run_request ~runner ~base_path ~store "skip4");
      check bool "the CLI slot answers on the second wake" true
        (answered_by (run_request ~runner ~base_path ~store "skip4") <> None);
      check int "the slot that refused the size is sent the request once" 1 (F.post_count sized);
      check (list string) "the first walk excludes nothing" []
        (excluded ~store ~attempt_ordinal:1 "skip4");
      check (list string) "the second walk excludes the left-out slot" [ "sized" ]
        (excluded ~store ~attempt_ordinal:2 "skip4");
      List.iter (fun attempt_ordinal ->
        check (list string) "each walk passes the held slot without a call" [ "held" ]
          (held_steps (attempt_receipt ~store ~attempt_ordinal "skip4"))) [ 1; 2 ]))

(* R4 on a lane that declares HTTP slots only: a slot held by its own
   Retry-After is not called, and with no other slot the lane ends held. *)
let test_an_http_lane_whose_every_slot_waits_starts_nothing () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let held = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    let runtime = fixture_runtime "stub-http.stub-model" in
    let candidate = runtime.Runtime_instance.candidate_backpressure in
    publish ~base_path
      ~runtime_observations:
        [ ( "held"
          , { Runtime_exact_output_registry.candidate
            ; quota_scope = Runtime_instance.quota_scope_of_runtime runtime
            ; window = None } ) ]
      [ { F.id = "held"; base_url = held.base_url } ];
    Fun.protect ~finally:(fun () -> Runtime_candidate_backpressure.note_candidate_success ~started_at:Float.infinity ~candidate) (fun () ->
      Runtime_candidate_backpressure.note_rate_limit ~candidate ~retry_after:(Some 3600.0);
      (match run_request ~base_path ~store "h5" with
       | Exact.Not_final (Exact.Lane_unavailable (Exact.Every_slot_held _)) -> ()
       | _ -> fail "an HTTP lane whose every slot waits must end held, uncalled");
      check int "the held slot is not called" 0 (F.post_count held);
      check (list string) "the host retains one deferral and no Started attempt"
        [ "every_slot_held" ] (attempt_labels ~store "h5")))

(* R5 with a held CLI slot behind a walked HTTP slot: the CLI slot is visited
   as Held and never started, and the receipt the host retains keeps that
   observation. Its reset is a whole second, which the store writes as an
   integer; reading the receipt back, and the next wake reading the record,
   must accept that form. *)
let test_a_held_cli_slot_survives_the_retained_receipt () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server =
      F.start_server ~sw ~net ~clock
        (F.Reply_with (fun index _ ->
           if index = 0 then `Too_many_requests, refusal_body "rate_limit_error"
           else `OK, F.openai_response question))
    in
    publish ~base_path ~cli_slots:[ F.cli_primary_runtime ] [ { F.id = "only"; base_url = server.base_url } ];
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let resets_at = Float.ceil (Time_compat.now () +. 3600.0) in
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Runtime_instance.quota_scope_of_runtime (fixture_runtime F.cli_primary_runtime)) ~resets_at;
      let calls = ref [] in
      let cli_runner : Keeper_lane_cli_oneshot.runner =
        fun ~runtime:{ Runtime_instance.id = runtime_id; _ } ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
        calls := runtime_id :: !calls;
        Ok (Yojson.Safe.to_string question)
      in
      let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
      (match run_request ~runner ~base_path ~store "h4" with
       | Exact.Not_final (Exact.Provider_refused (Exact.Provider_unavailable _)) -> ()
       | _ -> fail "a rate-limited HTTP slot beside a held CLI slot must not end the request");
      let receipt = original_receipt ~store "h4" in
      check (list string) "the held CLI slot is passed as held" [ F.cli_primary_runtime ] (held_steps receipt);
      check (list string) "the held CLI slot has no other step" [ F.cli_primary_runtime ]
        (List.filter_map (fun (_,slot) -> if slot=F.cli_primary_runtime then Some slot else None)
           (receipt_steps receipt));
      check bool "the next wake reads the retained record and answers" true
        (answered_by (run_request ~runner ~base_path ~store "h4") <> None);
      check (list string) "the held CLI slot is never started" [] !calls;
      check int "the HTTP slot is called on each wake" 2 (F.post_count server)))

let test_an_unconfigured_lane_sends_nothing () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    ignore
      (F.publish_registry ~lane_id:"quiz/grade" ~slot_ids:[ "only" ]
         (F.resolver_snapshot ~source:base_path [ { F.id = "only"; base_url = server.base_url } ])
       : Runtime_exact_output_registry.t);
    check bool "a declared output without a lane table is unconfigured" true
      (run_request ~base_path ~store "a8" = Exact.Not_final (Exact.Lane_unavailable Exact.Lane_unconfigured));
    check int "and nothing was sent" 0 (F.post_count server))

let test_an_off_lane_sends_nothing () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    let owner = Option.get (Runtime_schema.exact_lane_owner_of_key lane_id) in
    let lane : Runtime_schema.exact_output_lane_decl =
      { owner; enabled = false; steps = Own []; slot_ids = [ "only" ]; max_output_tokens = None }
    in
    (match
       Runtime_exact_output_registry.publish ~cli_runtime_ids:[] ~lanes:[ lane ]
         (F.resolver_snapshot ~source:base_path [ { F.id = "only"; base_url = server.base_url } ])
     with
     | Ok _ -> ()
     | Error error -> fail (Runtime_exact_output_registry.publication_error_to_string error));
    check bool "an off lane is not final" true
      (run_request ~base_path ~store "a9" = Exact.Not_final (Exact.Lane_unavailable Exact.Lane_off));
    check int "and nothing was sent" 0 (F.post_count server))

let test_the_cli_tail_answers_after_the_http_slots () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response (`Assoc [ "title", `String "x" ]))) in
    publish ~base_path ~cli_slots:[ F.cli_primary_runtime ] [ { F.id = "http"; base_url = server.base_url } ];
    let prompts = ref [] in
    let cli_runner : Keeper_lane_cli_oneshot.runner =
      fun ~runtime:_ ~system_prompt ~output_schema:_ ~prompt ->
      prompts := (system_prompt, prompt) :: !prompts;
      Ok (Yojson.Safe.to_string question)
    in
    let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
    (match answered_by (run_request ~runner ~base_path ~store "a10") with
     | Some (_, slot, _) -> check string "the official client answers" F.cli_primary_runtime slot
     | None -> fail "the CLI tail's matching answer must be answered");
    match !prompts with
    | [ (system_prompt, prompt) ] ->
      check string "the client gets the package's system text" "You write quiz questions." system_prompt;
      check bool "and its message first" true
        (String.starts_with ~prefix:"Write one question about the ledger." prompt)
    | prompts -> failf "expected one client call, got %d" (List.length prompts))

let conversation = [user "Find the menu."; assistant "There are two menus."; user "Choose the account menu."]

let test_http_preserves_conversation_roles () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    publish ~base_path [{F.id="http";base_url=server.base_url}];
    check bool "the conversation answers" true
      (answered_by (run_request ~messages:conversation ~base_path ~store "roles") <> None);
    match F.request_bodies server with
    | [body] ->
        let open Yojson.Safe.Util in
        let messages = Yojson.Safe.from_string body |> member "messages" |> to_list in
        check (list string) "HTTP preserves original roles before the common schema instruction"
          ["system";"user";"assistant";"user";"user"]
          (List.map (fun message -> message |> member "role" |> to_string) messages);
        check (list string) "original conversation text is unchanged"
          ["You write quiz questions.";"Find the menu.";"There are two menus.";"Choose the account menu."]
          (List.take 4 messages |> List.map (fun message -> message |> member "content" |> to_string));
        let requirement=Agent_core.Exact_output.make_output_requirement ~schema
          ~minimum_guarantee:Agent_core.Exact_output.Json_syntax in
        check string "the only appended turn is the common schema instruction"
          (Agent_core.Exact_output.schema_instruction_text requirement)
          (List.nth messages 4 |> member "content" |> to_string);
        check string "the assistant's text belongs to the assistant turn" "There are two menus."
          (List.nth messages 2 |> member "content" |> to_string)
    | bodies -> failf "expected one HTTP request, got %d" (List.length bodies))

let test_cli_refuses_assistant_without_dispatch () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let server = F.start_server ~sw ~net ~clock
      (F.Reply (F.openai_response (`Assoc ["wrong",`String "shape"]))) in
    publish ~base_path ~cli_slots:[F.cli_primary_runtime] [{F.id="http";base_url=server.base_url}];
    let cli_calls = ref 0 in
    let cli_runner : Keeper_lane_cli_oneshot.runner =
      fun ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
        incr cli_calls; Ok (Yojson.Safe.to_string question)
    in
    let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
    (* RFC exact-lane-walks-one-slot-list 3.4: the conversation skips the CLI
       slot, so the HTTP slot's answer is the lane's last word. *)
    (match run_request ~runner ~messages:conversation ~base_path ~store "cli-history" with
     | Exact.Final (Exact.Call_final (Exact.Invalid_output _)) -> ()
     | _ -> fail "a CLI slot the conversation cannot use must not keep it open");
    check int "the HTTP path was attempted" 1 (F.post_count server);
    check int "the CLI process was never entered" 0 !cli_calls)

let counted_cli_runner () =
  let cli_calls = ref 0 in
  let cli_runner : Keeper_lane_cli_oneshot.runner =
    fun ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
      incr cli_calls; Ok (Yojson.Safe.to_string question)
  in
  cli_calls, cli_runner

let red_png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"

let picture_message pictures =
  let inline (media_type, data) = `Assoc ["data", `String data; "media_type", `String media_type] in
  `Assoc [ "role", `String "user"; "text", `String "What moved?";
           "images", `List (List.map inline pictures) ]

let picture_clients = F.official_client_runtime_fixture ^ {|
[runtime.services.claude-code.models.claude-sonnet-5.capabilities]
supports-image-input = true
[runtime.services.claude-code.models.claude-opus-5-5.capabilities]
supports-image-input = false
|}

let test_cli_picture_review () =
  with_case ~cli_config:picture_clients (fun ~sw:_ ~net:_ ~clock:_ ~base_path ~store ->
    let id = F.cli_primary_runtime in
    publish ~base_path ~cli_slots:[id] [];
    let seen = ref [] in
    let cli_runner ~images : Keeper_lane_cli_oneshot.runner =
      fun ~runtime ~system_prompt ~output_schema ~prompt ->
        let parts = List.map (fun (image : Fusion_official_client.image_input) ->
          image.media_type, image.base64_data) images in
        seen := (runtime.id, system_prompt, output_schema, prompt, parts) :: !seen;
        Ok (Yojson.Safe.to_string question)
    in
    let runner = Server_lane_addon_exact.For_testing.runner_with_images ~base_path ~cli_runner in
    let guard = route_guard (fixture_runtime id).model.api_name [id] in
    let pictures =
      [ "image/png", red_png; "image/gif", "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==" ]
    in
    let messages = [picture_message pictures] in
    let run ?(messages = messages) ?(guard = guard) key =
      run_request ~base_path ~store ~runner ~messages ~guard key in
    (match run ~guard:(route_guard "different" [id]) "stale-picture" with
     | Exact.Final (Exact.Not_allowed _) -> ()
     | _ -> fail "a stale image route must be refused");
    let answer () = match answered_by (run "client-reading") with
      | Some (value, slot, _) ->
        check string "chosen client" id slot;
        check bool "accepted answer" true (value = question)
      | None -> fail "image-capable client must answer"
    in
    answer ();
    answer ();
    check bool "a reversed pair cannot reuse the answer" true
      (run ~messages:[picture_message (List.rev pictures)] "client-reading"
       = Exact.Final Exact.Request_id_reused);
    let receipt =
      match Eio_unix.run_in_systhread (fun () -> Exact.read_original_execution ~store
          ~declaration_id ~schema ~attempt_ordinal:1 (request ~messages ~guard "client-reading")) with
      | Ok (Exact.Completed_original original) -> original.receipt
      | Ok Exact.No_completed_original -> fail "missing client receipt"
      | Error detail -> fail detail in
    check (option string) "client confirmed in receipt" (Some id)
      (Keeper_exact_walk_receipt.answered_slot receipt);
    match !seen with
    | [ (client, system, output_schema, prompt, parts) ] ->
      check string "selected runtime" id client;
      check string "system" "You write quiz questions." system;
      check bool "package schema" true (Yojson.Safe.equal schema output_schema);
      let requirement = Agent_core.Exact_output.make_output_requirement ~schema
          ~minimum_guarantee:Agent_core.Exact_output.Json_syntax in
      check string "prompt with schema"
        (Keeper_lane_cli_oneshot.prompt_with_schema ~requirement ~prompt:"What moved?") prompt;
      check (list (pair string string)) "mime, bytes and order" pictures parts
    | calls -> failf "the retained question ran %d times" (List.length calls))

let test_guarded_client_selection () =
  with_case ~cli_config:picture_clients (fun ~sw:_ ~net:_ ~clock:_ ~base_path ~store ->
    let id = F.cli_primary_runtime in
    publish ~base_path ~cli_slots:[id] [];
    let calls = ref 0 in
    let run ~missing key =
      let cli_runner ~images:_ ~on_refusal : Keeper_lane_cli_oneshot.runner =
        fun ~runtime ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
          incr calls;
          if missing then on_refusal runtime.id Fusion_official_client.Selection_unavailable;
          Error (Fusion_official_client.Setup_failure "fixture")
      in
      let runner = Server_lane_addon_exact.For_testing.runner_with_selection ~base_path ~cli_runner in
      let guard = route_guard (fixture_runtime id).model.api_name [id] in
      run_request ~base_path ~store ~runner ~guard ~messages:[picture_message ["image/png", red_png]] key
    in
    let refused = Exact.Final (Exact.Call_final (Exact.Input_refused Exact.Guarded_model_unavailable)) in
    check bool "client cannot select the frozen model" true (run ~missing:true "no-model" = refused);
    check bool "refusal replays" true (run ~missing:true "no-model" = refused);
    check int "unselectable model attempted once" 1 !calls;
    match run ~missing:false "temporary-error" with
    | Exact.Not_final _ -> ()
    | Exact.Final _ -> fail "an ordinary setup failure must stay retryable")

let test_rerouted_review_ends_without_resending () =
  let cli_config = F.official_client_runtime_fixture ^ {|
[providers.review_main]
protocol = "codex-app-server"
command = "/usr/bin/true"
max-concurrent = 1
[providers.review_peer]
protocol = "codex-app-server"
command = "/usr/bin/true"
max-concurrent = 1
[runtime.orders.review]
steps = [{ service = "codex", model = "judge" }]
[runtime.services.codex]
accounts = ["review_main", "review_peer"]
[runtime.services.codex.models.judge]
max-context = 200000
[runtime.services.codex.models.judge.capabilities]
supports-image-input = true
|} in
  with_case ~cli_config (fun ~sw ~net:_ ~clock:_ ~base_path ~store ->
    let first = "review_main.judge" in
    let second = "review_peer.judge" in
    let messages = [picture_message ["image/png", red_png]] in
    let check_walk ?(late_answer=false) slots key =
      publish ~base_path ~cli_slots:slots [];
      let calls = ref [] in
      let cli_runner ~images:_ ~on_refusal : Keeper_lane_cli_oneshot.runner =
        fun ~runtime ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
          calls := runtime.id :: !calls;
          if String.equal runtime.id first then (
            on_refusal runtime.id Fusion_official_client.Turn_rerouted;
            if late_answer then Ok (Yojson.Safe.to_string question)
            else Error (Fusion_official_client.Codex_failure
              (Runtime_codex_error.Protocol_error {stage="model/rerouted";detail="fixture"})))
          else Ok (Yojson.Safe.to_string question)
      in
      let guard = route_guard (fixture_runtime first).model.api_name slots in
      let runner = Server_lane_addon_exact.For_testing.runner_with_selection ~base_path ~cli_runner in
      let run () = run_request ~base_path ~store ~runner ~guard ~messages key in
      let final = Exact.Final (Exact.Call_final (Exact.Input_refused Exact.Guarded_turn_rerouted)) in
      check bool "rerouting disqualifies the turn" true (run () = final);
      check bool "the terminal refusal is retained" true (run () = final);
      check (list string) "no fallback or replay" [first] !calls;
      let receipt =
        match Eio_unix.run_in_systhread (fun () -> Exact.read_original_execution ~store
          ~declaration_id ~schema ~attempt_ordinal:1 (request ~messages ~guard key)) with
        | Ok (Exact.Completed_original original) -> original.receipt
        | Ok Exact.No_completed_original -> fail "missing rerouted dispatch"
        | Error detail -> fail detail in
      check (option string) "the first slot received the prompt" (Some first)
        (Keeper_exact_walk_receipt.last_dispatched_slot receipt);
      check (option string) "no vote credited" None (Keeper_exact_walk_receipt.answered_slot receipt);
      check (list (pair string string)) "no second slot in dispatch evidence"
        ["Cli_rerouted", first] (receipt_steps receipt);
      check bool "the original receipt attributes the reroute" true
        (Keeper_exact_walk_receipt.rerouted receipt);
      if List.mem second slots then (
        let module Scheduler = Agent_core.Llm_provider.Slot_scheduler in
        let seats id = match Exact_lane_slots.account_scheduler (fixture_runtime id) with
          | Some seats -> seats
          | None -> fail "fixture must publish both account limits" in
        let busy = seats second in
        let admission_class = Agent_core.Llm_provider.Admission_class.Standard in
        let call = match runner ~before_dispatch:(fun _ -> Ok ()) ~after_failed_call:ignore ~admission_class
          ~lane_key:lane_id ~schema ~size_refused:[] (request ~messages ~guard "busy-peer") with
          | Ok call -> call
          | Error _ -> fail "both clients must be admitted" in
        let finished, resolve = Eio.Promise.create () in
        calls := [];
        Scheduler.with_permit ~admission_class busy (fun () ->
          (* This injected runner has no I/O. Any wait for the second
             connection would suspend the child before it resolves. *)
          Eio.Fiber.fork ~sw (fun () ->
            Eio.Promise.resolve resolve (call ~validate:(fun _ -> fail "a reroute cannot vote")));
          let state = Scheduler.snapshot busy in
          check int "second slot stays occupied" 1 state.active;
          check int "the first refusal never queues on the second slot" 0 state.queue_length;
          check int "original seat released" 0 (Scheduler.snapshot (seats first)).active;
          check (list string) "only the original dispatch" [first] !calls;
          match Eio.Promise.peek finished with
          | Some { outcome = Exact.Call_ended (Exact.Input_refused Exact.Guarded_turn_rerouted); _ } -> ()
          | _ -> fail "the refusal must be recorded before releasing the busy slot"))
    in
    check_walk [first] "rerouted-last";
    check_walk [first;second] "rerouted-first";
    check_walk ~late_answer:true [first;second] "rerouted-late-answer")

let test_picture_review_uses_only_image_targets ~history () =
  with_case ~cli_config:picture_clients (fun ~sw ~net ~clock ~base_path ~store ->
    let server = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    let first = red_png in
    let next = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let cli_calls, cli_runner = counted_cli_runner () in
    let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
    let configure supports_image_input =
      (* A text-only client cannot see even a lone picture. An image-capable
         client cannot keep a picture's position in a conversation. *)
      let client = match history with [] -> F.cli_secondary_runtime | _ :: _ -> F.cli_primary_runtime in
      publish ~base_path ~supports_image_input ~cli_slots:[client]
        [{F.id="reader"; base_url=server.base_url}] in
    let run images =
      let messages = history @ [picture_message (List.map (fun data -> "image/png", data) images)] in
      run_request ~runner ~messages ~base_path ~store "reading" in
    configure false;
    (match run [first; next] with
     | Exact.Not_final (Exact.Provider_refused (Exact.Provider_configuration_refused _)) -> ()
     | _ -> fail "no target can see the images yet");
    check int "no HTTP request without image input" 0 (F.post_count server);
    configure true;
    check bool "the original pictures can now be judged" true (answered_by (run [first; next]) <> None);
    check bool "the answer is retained for the same pictures" true (answered_by (run [first; next]) <> None);
    check bool "a changed picture needs a new request" true (run [first; first] = Exact.Final Exact.Request_id_reused);
    check bool "a reversed pair needs a new request" true (run [next; first] = Exact.Final Exact.Request_id_reused);
    check int "no text-only CLI substitute" 0 !cli_calls;
    match F.request_bodies server with
    | [body] ->
      let open Yojson.Safe.Util in
      let parts =
        Yojson.Safe.from_string body |> member "messages" |> index (1 + List.length history)
        |> member "content" |> to_list in
      (match parts with
       | caption :: pictures ->
         check string "question" "What moved?" (caption |> member "text" |> to_string);
         check (list string) "the provider receives both inline images in order"
           (List.map (fun data -> "data:image/png;base64," ^ data) [first; next])
           (List.map (fun part -> part |> member "image_url" |> member "url" |> to_string) pictures)
       | [] -> fail "image turn missing")
    | bodies -> failf "expected one HTTP request, got %d" (List.length bodies))

(* A lane with only a CLI slot has nothing a conversation can use. The
   request stays open, and a configuration event can select a capable HTTP
   slot. The same request then answers without rewriting its retained body
   or replaying input. *)
let test_a_conversation_on_a_cli_lane_waits_for_configuration () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    publish ~base_path ~cli_slots:[F.cli_primary_runtime] [];
    let cli_calls, cli_runner = counted_cli_runner () in
    let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
    (match run_request ~runner ~messages:conversation ~base_path ~store "cli-only-history" with
     | Exact.Not_final (Exact.Provider_refused (Exact.Provider_configuration_refused _)) -> ()
     | _ -> fail "a lane with no slot the conversation can use must leave it open");
    check int "the CLI process was never entered" 0 !cli_calls;
    let capable = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    publish ~base_path [{F.id="capable";base_url=capable.base_url}];
    check bool "the original request answers after configuration changes" true
      (answered_by (run_request ~runner ~messages:conversation ~base_path ~store "cli-only-history") <> None);
    check int "one capable call" 1 (F.post_count capable))

(* A CLI slot cannot answer a conversation, so it does not count as a slot
   the conversation may call now. With its HTTP slot held by Retry-After the
   lane parks the request until the stated time, and nothing is started. *)
let test_a_conversation_waits_for_its_held_http_slot_beside_a_cli_slot () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let held = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    with_a_held_slot ~base_path ~held:held.base_url (fun ~publish_beside ~release:_ ->
      publish_beside ~cli_slots:[F.cli_primary_runtime] [];
      let cli_calls, cli_runner = counted_cli_runner () in
      let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
      (match run_request ~runner ~messages:conversation ~base_path ~store "held-history" with
       | Exact.Not_final (Exact.Lane_unavailable (Exact.Every_slot_held _)) -> ()
       | _ -> fail "a conversation whose only usable slot is held must wait for it");
      check int "the held slot is not called" 0 (F.post_count held);
      check int "the CLI process was never entered" 0 !cli_calls;
      check (list string) "the host retains one deferral and no Started attempt"
        [ "every_slot_held" ] (attempt_labels ~store "held-history")))

(* A conversation whose every HTTP slot refuses it for size ends on that
   refusal: the CLI slot it skips does not keep it open. *)
let test_a_conversation_refused_for_size_ends_beside_a_cli_slot () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let sized = F.start_server ~sw ~net ~clock too_large in
    publish ~base_path ~cli_slots:[F.cli_primary_runtime] [{F.id="sized";base_url=sized.base_url}];
    let cli_calls, cli_runner = counted_cli_runner () in
    let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
    (match run_request ~runner ~messages:conversation ~base_path ~store "sized-history" with
     | Exact.Final (Exact.Call_final (Exact.Input_refused Exact.Request_body_refused)) -> ()
     | _ -> fail "a size refusal must end a conversation the CLI slot cannot answer");
    check int "the HTTP slot is sent the request once" 1 (F.post_count sized);
    check int "the CLI process was never entered" 0 !cli_calls)

let test_requested_shape_advances_http_without_replacing_baseline () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let wrong = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response (`Assoc []))) in
    let right = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    publish ~base_path [{F.id="wrong";base_url=wrong.base_url};{F.id="right";base_url=right.base_url}];
    let baseline=`Assoc ["type",`String "object";"properties",`Assoc ["question",`Assoc ["type",`String "string"]];
      "additionalProperties",`Bool false] in
    let package={package with exact_outputs=[{Types.name="author";schema=baseline;request_schema=Types.Consumer_request_schema}]} in
    let requested=`Assoc ["$schema",`String "https://json-schema.org/draft/2020-12/schema";
      "type",`String "object";"required",`List [`String "question"];
      "properties",`Assoc ["question",`Assoc ["anyOf",`List [
        `Assoc ["type",`String "string"];`Assoc ["type",`String "null"]]]]] in
    (match answered_by (run_request ~package ~schema:requested ~base_path ~store "dynamic-shape") with
     | Some (_,slot,_) -> check string "partial request-shape rejection advances the HTTP walk" "right" slot
     | None -> fail "the valid second response must answer");
    check int "first candidate dispatched once" 1 (F.post_count wrong);
    check int "second candidate dispatched once" 1 (F.post_count right))

(* An act answer with an object-or-null child, rather than the scalar
   nullable child covered by the quiz fixture above. Exercise the actual HTTP
   walk and host proof codec together. *)
type act_action = Object_action | Null_action

let test_consumer_act_answer_survives_host_proof action_kind () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let baseline=`Assoc ["type",`String "object";
      "properties",`Assoc ["twoStep",`Assoc ["type",`String "boolean";"enum",`List [`Bool false]]];
      "required",`List [`String "twoStep"];"additionalProperties",`Bool true] in
    let action_schema=`Assoc ["type",`String "object";
      "properties",`Assoc ["elementId",`Assoc ["type",`String "string"];
        "method",`Assoc ["type",`String "string"];
        "arguments",`Assoc ["type",`String "array";"items",`Assoc ["type",`String "string"]]];
      "required",`List [`String "elementId";`String "method";`String "arguments"];
      "additionalProperties",`Bool false] in
    let requested=`Assoc ["type",`String "object";
      "properties",`Assoc ["action",`Assoc ["anyOf",`List [action_schema;`Assoc ["type",`String "null"]]];
        "twoStep",`Assoc ["type",`String "boolean"]];
      "required",`List [`String "action";`String "twoStep"];"additionalProperties",`Bool false] in
    let action=match action_kind with
      | Object_action -> `Assoc ["elementId",`String "0-320";"method",`String "click";"arguments",`List []]
      | Null_action -> `Null in
    let answer=match Lane_addon_action.canonical (`Assoc ["action",action;"twoStep",`Bool false]) with
      | Ok answer -> answer | Error detail -> fail detail in
    let output={Types.name="author";schema=baseline;request_schema=Types.Consumer_request_schema} in
    let package={package with exact_outputs=[output]} in
    let original=request ~schema:requested "object-or-null-act" in
    List.iter (fun malformed ->
      check bool "initial answer rejects nested shape and package baseline violations" true
        (Result.is_error (Exact.validate_answer ~output original malformed)))
      [`Assoc ["action",`Assoc ["elementId",`String "0-320";"arguments",`List []];"twoStep",`Bool false];
       `Assoc ["action",`Assoc ["elementId",`String "0-320";"method",`Int 7;"arguments",`List []];"twoStep",`Bool false];
       `Assoc ["action",action;"twoStep",`Bool true]];
    let server=F.start_server ~sw ~net ~clock (F.Reply (F.openai_response answer)) in
    publish ~base_path [{F.id="act";base_url=server.base_url}];
    let run store=match Exact.run ~store ~declaration_id ~package
      ~runner:(Server_lane_addon_exact.runner ~base_path)
      ~authorize_request:(Server_lane_addon_exact.authorize_request ~base_path) original with
      | Ok attempt -> attempt | Error detail -> fail detail in
    let first=run store in
    let final=match first with
      | Exact.Final (Call_final (Answered {output;_}) as final) ->
          check bool "HTTP answer survives original proof publication" true (Exact.checked_json output=answer); final
      | Exact.Final _ | Exact.Not_final _ -> fail "the valid act response must answer" in
    let reopened=Lane_addon_store.create ~root:(Lane_addon_store.root store) in
    let read f=match Eio_unix.run_in_systhread f with Ok value -> value | Error detail -> fail detail in
    (match read (fun () -> Exact.read_original_execution ~store:reopened ~declaration_id
        ~schema:requested ~attempt_ordinal:1 original) with
     | Exact.Completed_original {outcome=Call_ended (Answered {output;_});_} ->
         check bool "reopened execution proof preserves the act answer" true (Exact.checked_json output=answer)
     | Exact.Completed_original _ | Exact.No_completed_original -> fail "completed original proof missing");
    check bool "retained observation uses the original consumer shape" true
      (read (fun () -> Exact.observe_retained ~store:reopened ~declaration_id ~schema:requested original)
        =Exact.Retained_terminal (Retained_call (match final with Call_final value -> value
          | Outcome_unknown | Not_allowed _ | Request_id_reused -> fail "answered final expected")));
    check bool "reopened host replay returns the original result" true (run reopened=first);
    check int "proof reads and replay never resend" 1 (F.post_count server))

let get = function Ok value -> value | Error detail -> fail detail
let test_http_flow_preserves_host_admission_class ?(revoke_while_queued=false) admission_class () =
  with_case (fun ~sw ~net ~clock ~base_path ~store:_ ->
    let module Provider = Agent_core.Llm_provider in
    let module Admission = Provider.Provider_admission in
    let server=F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    let binding=Provider.Provider_config.make
      ~kind:Provider.Provider_config.OpenAI_compat ~provider_id:"openai-responses"
      ~model_id:"gpt-5.6-luna" ~base_url:server.base_url ~request_path:"/v1/chat/completions"
      ~api_key:"synthetic-no-network"
      ~max_concurrent_requests:1 ~connect_timeout_s:F.fixture_post_connect_timeout_seconds () in
    let target : Agent_core.Exact_output.declared_target =
      {target_ref="openai-responses.admission"; binding;
       credential=Agent_core.Exact_output.Credential_resolved binding.api_key;
       body_timeout_s=Some F.fixture_post_body_timeout_seconds;
       model_declaration=Agent_core.Exact_output.No_model_declaration} in
    let snapshot=match Agent_core.Exact_output.load_resolver_snapshot
        ~catalog:(Agent_core.Exact_output.Embedded_with_targets [target]) () with
      | Ok snapshot -> snapshot | Error _ -> fail "actual admission fixture target did not load" in
    ignore (F.publish_registry ~lane_id ~slot_ids:[target.target_ref] snapshot);
    let observed=ref [] in
    let remove=Admission.install_wait_observer (fun wait -> observed:=wait::!observed) in
    Eio.Switch.on_release sw remove;
    let original=request "actual-host-admission" in
    let permitted=ref true and dispatch_checks=ref 0 and guarded=ref [] in
    let authorization : Exact.request_authorization =
      {admission_class; before_dispatch=(fun () -> incr dispatch_checks;
          if !permitted then Ok ()
          else Error (Exact.Not_now {detail="original configuration changed while awaiting admission"}));
       with_execution=(fun run -> run ()); validate_output=(fun _ -> Ok ())} in
    let call=match Server_lane_addon_exact.runner ~base_path
        ~before_dispatch:(fun dispatch -> guarded:=dispatch::!guarded;
          authorization.before_dispatch () |> Result.map_error Exact.dispatch_veto_detail)
        ~after_failed_call:ignore
        ~admission_class:authorization.admission_class ~lane_key:lane_id ~schema ~size_refused:[] original with
      | Ok call -> call | Error _ -> fail "actual HTTP runner refused the fixture lane" in
    let validate raw=match Exact.validate_answer ~output:(List.hd package.exact_outputs) original raw with
      | Error detail -> Error detail
      | Ok checked ->
        Result.map (fun () -> checked) (authorization.validate_output (Exact.checked_json checked)) in
    let finished,resolve=Eio.Promise.create () in
    Admission.with_admission ~config:binding (fun () ->
      (* This fixture target requires no remote measurement. The real runner's
         first suspension is its full endpoint's permit wait. Eio.fork runs the
         child immediately; the snapshot confirms it actually queued before the
         holder releases, without a timer or a scheduling poll. *)
      Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve resolve (call ~validate));
      match Admission.snapshot_for ~config:binding with
      | None -> fail "actual provider scheduler was not created"
      | Some state ->
        check int "one permit remains held" 1 state.active;
        check int "the real Exact flow queued before release" 1 state.queue_length;
        check int "a queued flow has not sent HTTP" 0 (F.post_count server);
        check int "a queued flow has not reached its generation guard" 0 (List.length !guarded);
        if revoke_while_queued then permitted:=false);
    let result=F.await_within_fixture_budget ~clock
      ~failure:"actual host-class HTTP flow did not finish" finished in
    check int "actual dispatch rechecks after the permit wait" 1 !dispatch_checks;
    check bool "the guard after the permit wait names the generation dispatch" true
      (!guarded=[Exact.Generation]);
    check (option string) "only a permitted original names an accepted transport"
      (if revoke_while_queued then None else Some target.target_ref)
      (Keeper_exact_walk_receipt.answered_slot result.receipt);
    (match result.outcome with
     | Exact.Call_ended (Exact.Answered {output;_}) ->
       check bool "a vetoed generation cannot answer" false revoke_while_queued;
       check bool "the real HTTP response is accepted" true (Exact.checked_json output=question)
     | Call_refused _ when revoke_while_queued -> ()
     | Call_ended (Invalid_output _ | Input_refused _ | Output_limit_reached _)
     | Call_refused _ -> fail "unexpected actual host-class HTTP outcome");
    (match !observed with
     | [wait] ->
       check bool "provider admission saw the host's actual class" true
         (wait.Admission.admission_class=admission_class);
       check string "the original bound model reached admission" binding.model_id wait.model_id;
       check bool "the queued request was granted" true (wait.outcome=Admission.Wait_granted)
     | [] | _::_ -> fail "expected one original provider admission wait");
    check int "only permitted original sends HTTP" (if revoke_while_queued then 0 else 1) (F.post_count server))

(* RFC exact-lane-walks-one-slot-list 3.4: a request a CLI slot cannot be
   asked (here an assistant turn) skips the CLI slots without taking their
   seats. Its only HTTP slot is busy and the CLI account has free seats: the
   request waits in line for the HTTP seat and is answered there, instead of
   taking the free CLI seat, passing the HTTP slot as full and ending unfit. *)
let test_a_conversation_waits_for_its_http_seat_beside_a_free_cli_seat () =
  with_case (fun ~sw ~net ~clock ~base_path ~store:_ ->
    let module Provider = Agent_core.Llm_provider in
    let module Admission = Provider.Provider_admission in
    let server=F.start_server ~sw ~net ~clock (F.Reply (F.openai_response question)) in
    let binding=Provider.Provider_config.make
      ~kind:Provider.Provider_config.OpenAI_compat ~provider_id:"openai-responses"
      ~model_id:"gpt-5.6-luna" ~base_url:server.base_url ~request_path:"/v1/chat/completions"
      ~api_key:"synthetic-no-network"
      ~max_concurrent_requests:1 ~connect_timeout_s:F.fixture_post_connect_timeout_seconds () in
    let target : Agent_core.Exact_output.declared_target =
      {target_ref="openai-responses.busy-seat"; binding;
       credential=Agent_core.Exact_output.Credential_resolved binding.api_key;
       body_timeout_s=Some F.fixture_post_body_timeout_seconds;
       model_declaration=Agent_core.Exact_output.No_model_declaration} in
    let snapshot=match Agent_core.Exact_output.load_resolver_snapshot
        ~catalog:(Agent_core.Exact_output.Embedded_with_targets [target]) () with
      | Ok snapshot -> snapshot | Error _ -> fail "busy-seat fixture target did not load" in
    ignore (F.publish_registry ~lane_id ~slot_ids:[target.target_ref]
      ~official_clients:[F.cli_primary_runtime] snapshot);
    let cli_calls=ref 0 in
    let cli_runner : Keeper_lane_cli_oneshot.runner =
      fun ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
        incr cli_calls; Ok (Yojson.Safe.to_string question) in
    let original=request ~messages:conversation "busy-http-seat" in
    let call=match Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner
        ~before_dispatch:(fun _ -> Ok ()) ~after_failed_call:ignore
        ~admission_class:Provider.Admission_class.Standard
        ~lane_key:lane_id ~schema ~size_refused:[] original with
      | Ok call -> call | Error _ -> fail "the runner refused the busy-seat lane" in
    let validate=Exact.validate_answer ~output:(List.hd package.exact_outputs) original in
    let finished,resolve=Eio.Promise.create () in
    Admission.with_admission ~config:binding (fun () ->
      Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve resolve (call ~validate));
      check bool "the call has not ended while the HTTP seat is taken" false
        (Eio.Promise.is_resolved finished);
      (match Admission.snapshot_for ~config:binding with
       | None -> fail "the provider scheduler was not created"
       | Some state -> check int "the call waits in line for the HTTP seat" 1 state.queue_length);
      check int "the CLI slot was not run" 0 !cli_calls);
    let result=F.await_within_fixture_budget ~clock
      ~failure:"the waiting call did not finish after the seat freed" finished in
    (match result.outcome with
     | Exact.Call_ended (Exact.Answered {slot;_}) ->
       check string "the HTTP slot answers once its seat frees" target.target_ref slot
     | Call_ended (Invalid_output _ | Input_refused _ | Output_limit_reached _)
     | Call_refused _ -> fail "a conversation must wait for its HTTP seat");
    check int "one HTTP request" 1 (F.post_count server);
    check int "the CLI slot was never run" 0 !cli_calls)

(* Runs [f] while every seat of [runtime_id]'s account is taken. *)
let with_busy_account runtime_id f =
  let module Scheduler = Agent_core.Llm_provider.Slot_scheduler in
  let seats = match Exact_lane_slots.account_scheduler (fixture_runtime runtime_id) with
    | Some seats -> seats
    | None -> failf "the account of %s published no seats" runtime_id in
  let count = (Scheduler.snapshot seats).max_slots in
  for _ = 1 to count do
    check bool "a free seat" true (Scheduler.try_acquire seats)
  done;
  Fun.protect
    ~finally:(fun () -> for _ = 1 to count do Scheduler.release seats done)
    (fun () -> f seats)

(* The HTTP slot's answer does not match the schema and every seat of the
   client account is taken, so the walk waits with nothing in flight. A host
   that stops there leaves a request the next run asks again. *)
let test_a_request_cut_while_its_walk_waits_is_asked_again () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let module Scheduler = Agent_core.Llm_provider.Slot_scheduler in
    let server = F.start_server ~sw ~net ~clock (F.Reply (F.openai_response (`Assoc [ "title", `String "x" ]))) in
    publish ~base_path ~cli_slots:[ F.cli_primary_runtime ] [ { F.id = "http"; base_url = server.base_url } ];
    let cli_calls, cli_runner = counted_cli_runner () in
    let runner = Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
    let run () = run_request ~runner ~base_path ~store "cut-while-waiting" in
    with_busy_account F.cli_primary_runtime (fun seats ->
      let rec until_the_walk_waits () =
        if (Scheduler.snapshot seats).queue_length = 0 then (
          Eio.Fiber.yield ();
          until_the_walk_waits ()) in
      Eio.Fiber.first
        (fun () ->
          ignore (run () : Exact.attempt);
          fail "the walk ended while every seat of the client was taken")
        until_the_walk_waits);
    check int "the HTTP slot was called before the walk waited" 1 (F.post_count server);
    check (list string) "the record holds no started attempt" [] (attempt_labels ~store "cut-while-waiting");
    (match answered_by (run ()) with
     | Some (_, slot, _) -> check string "the next run asks again" F.cli_primary_runtime slot
     | None -> fail "a request cut while its walk waited must be asked again");
    check int "the client ran once" 1 !cli_calls)

let test_returned_answer_survives_dispatch_authority_change () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let permitted=ref true in
    let server=F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ ->
      permitted:=false;
      `OK,F.openai_response question)) in
    publish ~base_path [{F.id="original";base_url=server.base_url}];
    let authorize_request ~store:_ ~declaration_id:_ ~package:_ _ =
      Ok {Exact.admission_class=Agent_core.Llm_provider.Admission_class.Background;
        before_dispatch=(fun () -> if !permitted then Ok ()
          else Error (Exact.Not_now {detail="configuration changed"}));
        with_execution=(fun run -> run ()); validate_output=(fun _ -> Ok ())} in
    let original=request "returned-before-reconfiguration" in
    let execute ()=get (Exact.run ~store ~declaration_id ~package ~authorize_request
      ~runner:(Server_lane_addon_exact.runner ~base_path) original) in
    check bool "a result from the admitted original survives later config drift" true
      (Option.is_some (answered_by (execute ())));
    check bool "retained delivery does not run the execution guard" true
      (Option.is_some (answered_by (execute ())));
    check int "neither result validation nor replay resends" 1 (F.post_count server))

(* The guard runs once when the execution starts and once before each CLI
   dispatch. Its second answer here is the one before the first CLI slot. *)
let test_cli_dispatch_veto_never_advances () =
  with_case (fun ~sw:_ ~net:_ ~clock:_ ~base_path ~store ->
    publish ~base_path ~cli_slots:[F.cli_primary_runtime;F.cli_secondary_runtime] [];
    let checks=ref 0 and calls=ref 0 in
    let authorize_request ~store:_ ~declaration_id:_ ~package:_ _ =
      Ok {Exact.admission_class=Agent_core.Llm_provider.Admission_class.Background;
        before_dispatch=(fun () -> incr checks;
          if !checks=2 then Error (Exact.Not_now {detail="original configuration changed before CLI"})
          else Ok ());
        with_execution=(fun run -> run ()); validate_output=(fun _ -> Ok ())} in
    let cli_runner : Keeper_lane_cli_oneshot.runner =
      fun ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
        incr calls;Ok (Yojson.Safe.to_string question) in
    let original=request "cli-authority-veto" in
    let execute ()=get (Exact.run ~store ~declaration_id ~package ~authorize_request
      ~runner:(Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner) original) in
    (match execute () with
     | Exact.Not_final (Exact.Provider_refused (Exact.Provider_unavailable _)) -> ()
     | Exact.Final _ | Exact.Not_final _ ->
       fail "a guard refusal before a CLI dispatch leaves the request open, as it does before HTTP");
    check int "neither the refused slot nor the later slot is sent to" 0 !calls;
    check (option string) "the retained walk names no answering slot" None
      (Keeper_exact_walk_receipt.answered_slot (original_receipt ~store "cli-authority-veto"));
    (match answered_by (execute ()) with
     | Some (_,slot,_) -> check string "the first declared slot answers once the guard allows" F.cli_primary_runtime slot
     | None -> fail "the same request must run again once the guard allows");
    check int "the allowed run sends once" 1 !calls;
    check bool "the retained answer is delivered" true (Option.is_some (answered_by (execute ())));
    check int "delivery does not send again" 1 !calls)

(* Inside a walk a replaced declaration only stops the walk. The request ends
   when the next run reads the same veto before it starts an execution. *)
let test_a_replaced_declaration_stops_a_cli_walk_and_ends_the_request_on_the_next_run () =
  with_case (fun ~sw:_ ~net:_ ~clock:_ ~base_path ~store ->
    publish ~base_path ~cli_slots:[F.cli_primary_runtime;F.cli_secondary_runtime] [];
    let checks=ref 0 and calls=ref 0 in
    let authorize_request ~store:_ ~declaration_id:_ ~package:_ _ =
      Ok {Exact.admission_class=Agent_core.Llm_provider.Admission_class.Background;
        before_dispatch=(fun () -> incr checks;
          if !checks=1 then Ok () else Error Exact.Declaration_replaced);
        with_execution=(fun run -> run ()); validate_output=(fun _ -> Ok ())} in
    let cli_runner : Keeper_lane_cli_oneshot.runner =
      fun ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
        incr calls;Ok (Yojson.Safe.to_string question) in
    let original=request "cli-walk-replaced-declaration" in
    let execute ()=get (Exact.run ~store ~declaration_id ~package ~authorize_request
      ~runner:(Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner) original) in
    (match execute () with
     | Exact.Not_final (Exact.Provider_refused (Exact.Provider_unavailable _)) -> ()
     | Exact.Final _ | Exact.Not_final _ ->
       fail "a veto before a CLI dispatch stops the walk and leaves the request open");
    (match execute () with
     | Exact.Final (Exact.Not_allowed _) -> ()
     | Exact.Final _ | Exact.Not_final _ ->
       fail "the next run ends the request whose declaration was replaced");
    check int "no CLI slot was ever sent to" 0 !calls;
    check int "the guard was asked at the first start, before the slot, and at the second start" 3 !checks)

(* An explicit synthetic CLI walk: [declared] slots with no runtime. *)
let cli_slot runtime_id = Exact_lane_slots.Cli_slot {runtime_id;runtime=None}
let synthetic_receipt ~declared walk =
  Keeper_exact_walk_receipt.of_walk ~callback_error_to_string:Fun.id ~rejection_to_string:Fun.id
    ~declared:(List.map cli_slot declared) ~excluded:[] walk
let unknown_runtime runtime_id = Exact_lane_walk.Failed {slot=cli_slot runtime_id;
  failure=Exact_lane_slots.Cli_failed {runtime_id;failure=Keeper_lane_cli_oneshot.Unknown_runtime {runtime_id}}}

let test_cli_stop_before_dispatch_receipt () =
  let module Receipt = Keeper_exact_walk_receipt in
  let stopped=Exact_lane_walk.Stopped {slot=cli_slot "stopped";
    stop=Exact_lane_slots.Record_failed "explicit synthetic guard refusal";
    passed=[Exact_lane_walk.Ruled_out (unknown_runtime "unresolved")]} in
  (match synthetic_receipt ~declared:["unresolved";"stopped";"later"] stopped with
   | Error detail -> fail detail
   | Ok receipt ->
     check bool "a stop before dispatch survives its strict encoding" true
       (match Receipt.of_json (Receipt.to_json receipt) with
        | Ok decoded -> Yojson.Safe.equal (Receipt.to_json decoded) (Receipt.to_json receipt)
        | Error _ -> false);
     check (option string) "a stop names no answering slot" None (Receipt.answered_slot receipt);
     check (list (pair string string)) "the stopped slot ends the steps"
       ["Cli_failed","unresolved";"Stopped_before_visit","stopped"] (receipt_steps receipt);
     let with_steps edit=change_field "steps" (function
       | `List steps -> `List (edit steps)
       | _ -> fail "the receipt has no steps") (Receipt.to_json receipt) in
     let later_failed=`List [`String "Cli_failed";
       `Assoc ["runtime_id",`String "later";"cause",`List [`String "Invalid_json_answer"]]] in
     check bool "the stopped slot was not sent to" true
       (Result.is_error (Receipt.of_json (with_steps (fun steps ->
          List.filteri (fun i _ -> i<>1) steps@[`List [`String "Cli_failed";
            `Assoc ["runtime_id",`String "stopped";"cause",`List [`String "Invalid_json_answer"]]]]))));
     check bool "no slot is visited after the stop" true
       (Result.is_error (Receipt.of_json (with_steps (fun steps -> steps@[later_failed]))));
     check bool "the stopped slot is itself a step" true
       (Result.is_error (Receipt.of_json (with_steps (List.filteri (fun i _ -> i<>1))))))

let test_terminal_cli_dispatch_receipt () =
  let module Receipt = Keeper_exact_walk_receipt in
  let module Walk = Exact_lane_walk in
  let id = "first" in
  let slot = cli_slot id in
  let fail_on runtime_id = Keeper_lane_cli_oneshot.Execution_failed
    {runtime_id;cause=Fusion_official_client.Codex_failure
      (Runtime_codex_error.Protocol_error {stage="turn";detail="fixture"})} in
  let failed = Walk.Failed {slot;failure=Exact_lane_slots.Cli_failed
    {runtime_id=id;failure=fail_on id}} in
  let old declared walk =
    let receipt = get (synthetic_receipt ~declared walk) in
    let json = Receipt.to_json receipt in
    let decoded = get (Receipt.of_json json) in
    check bool "a different stop does not imply a reroute" false (Receipt.rerouted decoded);
    check bool "prior dispatched failure is preserved" true (Yojson.Safe.equal json (Receipt.to_json decoded));
    check (option string) "a prior attempt still names its last dispatch"
      (Some id) (Receipt.last_dispatched_slot decoded)
  in
  old [id] (Walk.Exhausted {passed=[failed];standing=Walk.Not_every_slot_resting});
  old [id;"peer"] (Walk.Stopped {slot=cli_slot "peer";passed=[Walk.Ruled_out failed];
    stop=Exact_lane_slots.Record_failed "unavailable"});
  let stop failure = synthetic_receipt ~declared:[id;"peer"]
    (Walk.Stopped {slot;passed=[];stop=Exact_lane_slots.Cli_rerouted {runtime_id=id;failure}}) in
  check bool "a stop must identify the client that received the turn" true
    (Result.is_error (stop (fail_on "peer")));
  check bool "a client that never ran cannot report a reroute" true
    (Result.is_error (stop (Keeper_lane_cli_oneshot.Unknown_runtime {runtime_id=id})))

let test_worker_names_do_not_grant_background () =
  with_case (fun ~sw:_ ~net:_ ~clock:_ ~base_path ~store ->
    let original=request "named-like-librarian" in
    let authorization=match Server_lane_addon_exact.authorize_request ~base_path ~store
        ~declaration_id:"librarian" ~package:{package with id="librarian"} original with
      | Ok authorization -> authorization
      | Error (Exact.Unowned {reason=detail} | Exact.Undecided {detail}) -> fail detail in
    check bool "worker package and installation names are no Background grant" true
      (authorization.admission_class=Agent_core.Llm_provider.Admission_class.Standard))

let test_original_mixed_failure_proof () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let size=F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ ->
      `Request_entity_too_large,refusal_body "invalid_request_error")) in
    let quota=F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ ->
      `Too_many_requests,refusal_body "rate_limit_error")) in
    publish ~base_path [{F.id="size";base_url=size.base_url};{F.id="quota";base_url=quota.base_url}];
    ignore (run_request ~base_path ~store "mixed-original");
    let reopened=Lane_addon_store.create ~root:(Lane_addon_store.root store) in
    let receipt=original_receipt ~store:reopened "mixed-original" in
    check bool "each slot's own answer to the request survives the reopen" true
      (List.map (fun ((slot : Keeper_exact_walk_receipt.http_slot),answer) -> slot.slot_id,answer)
         (Keeper_exact_walk_receipt.http_slot_answers receipt)
       = ["size",Keeper_exact_walk_receipt.Input_size_refused;"quota",Keeper_exact_walk_receipt.Other_answer]);
    let wire=Keeper_exact_walk_receipt.to_json receipt in
    let missing_step=change_field "steps" (function `List (_::rest) -> `List rest
      | _ -> fail "the receipt has no steps") wire in
    check bool "a missing actual predecessor outcome cannot become exhaustion" true
      (Result.is_error (Keeper_exact_walk_receipt.of_json missing_step));
    List.iter (fun (field,replacement) ->
      let contradictory=change_step 0 (change_field "flow" (change_field "attempts" (function
        | `List (`Assoc attempt::rest) -> `List (`Assoc
            (List.map (fun (key,value) -> key,if key=field then replacement else value) attempt)::rest)
        | _ -> fail "missing real generation attempt"))) wire in
      check bool "a contradictory original generation state refuses" true
        (Result.is_error (Keeper_exact_walk_receipt.of_json contradictory)))
      ["dispatch_count",`Int 0;"phase",`List [`String "Fresh"];"generation_sent",`Bool false];
    check int "receipt consumption did not replay size provider" 1 (F.post_count size);
    check int "receipt consumption did not replay quota provider" 1 (F.post_count quota))

let test_original_cli_prior_failure_proof () =
  with_case (fun ~sw ~net ~clock ~base_path ~store ->
    let size=F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ ->
      `Request_entity_too_large,refusal_body "invalid_request_error")) in
    publish ~base_path ~cli_slots:[F.cli_primary_runtime;F.cli_secondary_runtime]
      [{F.id="size";base_url=size.base_url}];
    let calls=ref [] in
    let cli_runner : Keeper_lane_cli_oneshot.runner = fun ~runtime:{Runtime_instance.id=runtime_id;_} ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
      calls:=runtime_id::!calls;
      Ok (if runtime_id=F.cli_primary_runtime then "not JSON" else Yojson.Safe.to_string question) in
    let runner=Server_lane_addon_exact.For_testing.runner ~base_path ~cli_runner in
    ignore (run_request ~runner ~base_path ~store "cli-original-proof");
    let receipt=original_receipt ~store "cli-original-proof" in
    check (option string) "the actual later official client answered" (Some F.cli_secondary_runtime)
      (Keeper_exact_walk_receipt.answered_slot receipt);
    check (list string) "actual official-client visits retain failed predecessor" [F.cli_primary_runtime;F.cli_secondary_runtime]
      (List.rev !calls);
    check (list (pair string string)) "the failed earlier CLI JSON remains a step after success"
      ["Http_flow","size";"Cli_failed",F.cli_primary_runtime;"Cli_answered",F.cli_secondary_runtime]
      (receipt_steps receipt);
    let reversed=change_field "steps" (function `List steps -> `List (List.rev steps)
      | _ -> fail "the receipt has no steps") (Keeper_exact_walk_receipt.to_json receipt) in
    check bool "reversed original steps refuse" true
      (Result.is_error (Keeper_exact_walk_receipt.of_json reversed)))

let test_original_undispatched_cli_visit_order () =
  let module Receipt = Keeper_exact_walk_receipt in
  let original=match synthetic_receipt ~declared:["unresolved-a";"unresolved-b"]
      (Exact_lane_walk.Exhausted {passed=[unknown_runtime "unresolved-b";unknown_runtime "unresolved-a"];
        standing=Exact_lane_walk.Not_every_slot_resting}) with
    | Ok receipt -> receipt | Error detail -> fail detail in
  check bool "actual visits may differ from configured order without inventing dispatch" true
    (Result.is_ok (Receipt.of_json (Receipt.to_json original)));
  check (list string) "the steps keep the actual order" ["unresolved-b";"unresolved-a"]
    (List.map snd (receipt_steps original));
  let missing=change_field "steps" (function `List (_::rest) -> `List rest
    | _ -> fail "the receipt has no steps") (Receipt.to_json original) in
  check bool "an exhausted walk cannot hide a declared slot" true
    (Result.is_error (Receipt.of_json missing))

let () =
  run "lane add-on exact runner"
    [ ( "runner"
      , [ test_case "a review binds the model and admitted ordered seats" `Quick test_admitted_model_and_order_are_bound_to_a_review
        ; test_case "a guard without slots follows the accounts of its model" `Quick
            test_a_guard_without_slots_follows_the_accounts_of_its_model
        ; test_case "the official client sees only its pinned prompt" `Quick test_cli_guard_is_checked_before_the_prompt
        ; test_case "undispatched CLI failures preserve actual order" `Quick test_original_undispatched_cli_visit_order
        ; test_case "actual mixed failure proof survives Store reopen" `Quick test_original_mixed_failure_proof
        ; test_case "actual CLI success retains prior failure" `Quick test_original_cli_prior_failure_proof
        ; test_case "queued generation rechecks execution authority after permit" `Quick
            (test_http_flow_preserves_host_admission_class ~revoke_while_queued:true Agent_core.Llm_provider.Admission_class.Background)
        ; test_case "returned output survives later configuration changes" `Quick test_returned_answer_survives_dispatch_authority_change
        ; test_case "a CLI authority veto sends nothing and leaves the request open" `Quick test_cli_dispatch_veto_never_advances
        ; test_case "a replaced declaration stops a CLI walk and ends the request on the next run" `Quick
            test_a_replaced_declaration_stops_a_cli_walk_and_ends_the_request_on_the_next_run
        ; test_case "a CLI stop before dispatch leaves the stopped slot without a step" `Quick test_cli_stop_before_dispatch_receipt
        ; test_case "a CLI reroute requires the dispatch and preserves prior receipts" `Quick
            test_terminal_cli_dispatch_receipt
        ; test_case "an answer that matches the schema is answered" `Quick test_an_answer_that_matches_the_schema_is_answered
        ; test_case "original response observations follow each visit" `Quick test_original_response_observations_are_bound_to_each_visit
        ; test_case "original Responses parse failure keeps wire status" `Quick test_original_responses_parse_failure_keeps_wire_status
        ; test_case "original incomplete Responses body stays unobserved" `Quick test_original_incomplete_responses_body_stays_unobserved
        ; test_case "an answer outside the schema advances" `Quick test_an_answer_outside_the_schema_advances
        ; test_case "every answer outside the schema is invalid_output" `Quick
            test_every_answer_outside_the_schema_is_invalid_output
        ; test_case "output limit retains its original strict terminal" `Quick test_output_limit_retains_an_original_distinct_terminal
        ; test_case "output limit advances to the later HTTP candidate" `Quick test_output_limit_still_advances_to_a_valid_http_candidate
        ; test_case "transient outranks output limit" `Quick (test_output_limit_does_not_override_another_refusal Busy)
        ; test_case "authentication outranks output limit" `Quick (test_output_limit_does_not_override_another_refusal Auth)
        ; test_case "configuration outranks output limit" `Quick (test_output_limit_does_not_override_another_refusal Configuration)
        ; test_case "input refusal outranks output limit" `Quick (test_output_limit_does_not_override_another_refusal Input)
        ; test_case "missing measurement does not prove oversized input" `Quick test_measurement_failure_is_not_a_terminal_input_size_refusal
        ; test_case "output limit still allows the original CLI answer" `Quick (test_output_limit_keeps_the_original_cli_tail ~valid:true)
        ; test_case "an unusable CLI answer retains original output-limit evidence" `Quick (test_output_limit_keeps_the_original_cli_tail ~valid:false)
        ; test_case "expired evidence is not a terminal input refusal" `Quick (test_original_capacity_evidence_keeps_its_retry_meaning Expired)
        ; test_case "future evidence is not a terminal input refusal" `Quick (test_original_capacity_evidence_keeps_its_retry_meaning Not_yet_valid)
        ; test_case "unknown capacity boundary is not a terminal input refusal" `Quick (test_original_capacity_evidence_keeps_its_retry_meaning Boundary_unknown)
        ; test_case "measured input rejection stays terminal" `Quick (test_original_capacity_evidence_keeps_its_retry_meaning Input_rejected)
        ; test_case "a refused input is final" `Quick test_a_refused_input_is_final
        ; test_case "a size refusal after an unnamed one ends the walk" `Quick
            (test_a_slot_that_names_the_size_decides_the_refusal ~size_first:false)
        ; test_case "a size refusal before an unnamed one ends the walk" `Quick
            (test_a_slot_that_names_the_size_decides_the_refusal ~size_first:true)
        ; test_case "the proof says which slots refused the input" `Quick
            test_the_proof_says_which_slots_refused_the_input
        ; test_case "a rate limit is not final and is sent again" `Quick test_a_rate_limit_is_not_final_and_is_sent_again
        ; test_case "provider error type is not exposed" `Quick test_provider_error_type_is_not_exposed_in_the_refusal_detail
        ; test_case "an auth refusal is not final" `Quick test_an_auth_refusal_is_not_final
        ; test_case "a slot that may pass keeps the request open" `Quick test_a_slot_that_may_pass_keeps_the_request_open
        ; test_case "a lane whose every slot waits starts nothing" `Quick test_a_lane_whose_every_slot_waits_starts_nothing
        ; test_case "a changed usage report wakes its held exact slot" `Quick
            test_model_pool_wakes_exact
        ; test_case "no wake before the reset starts a call" `Quick test_no_wake_before_the_reset_starts_a_call
        ; test_case "a held slot keeps the request open without a call" `Quick
            test_a_held_slot_keeps_the_request_open_without_a_call
        ; test_case "a size refusal is not sent again while a slot waits" `Quick
            test_a_size_refusal_is_not_sent_again_while_a_slot_waits
        ; test_case "an unnamed refusal is sent again while a slot waits" `Quick
            test_an_unnamed_refusal_is_sent_again_while_a_slot_waits
        ; test_case "a slot with another target is sent the request" `Quick
            test_a_slot_with_another_target_is_sent_the_request
        ; test_case "a slot is sent the request under another schema" `Quick
            test_a_slot_is_sent_the_request_under_another_schema
        ; test_case "the newest answer of a slot decides" `Quick test_the_newest_answer_of_a_slot_decides
        ; test_case "a left-out slot is an exclusion in the receipt" `Quick
            test_a_left_out_slot_is_an_exclusion_in_the_receipt
        ; test_case "an HTTP lane whose every slot waits starts nothing" `Quick
            test_an_http_lane_whose_every_slot_waits_starts_nothing
        ; test_case "a held CLI slot survives the retained receipt" `Quick
            test_a_held_cli_slot_survives_the_retained_receipt
        ; test_case "an unconfigured lane sends nothing" `Quick test_an_unconfigured_lane_sends_nothing
        ; test_case "an off lane sends nothing" `Quick test_an_off_lane_sends_nothing
        ; test_case "the cli tail answers after the http slots" `Quick test_the_cli_tail_answers_after_the_http_slots
        ; test_case "HTTP preserves conversation roles" `Quick test_http_preserves_conversation_roles
        ; test_case "one picture turn reaches the pinned client intact and replays once" `Quick
            test_cli_picture_review
        ; test_case "guarded model selection failure is distinct from a transient error" `Quick
            test_guarded_client_selection
        ; test_case "a rerouted vote never reaches a second slot or replays" `Quick
            test_rerouted_review_ends_without_resending
        ; test_case "successive user turns with pictures keep their separate positions" `Quick
            (test_picture_review_uses_only_image_targets ~history:[user "Check the next pair."])
        ; test_case "picture evidence stays with the request through reconfiguration and replay" `Quick
            (test_picture_review_uses_only_image_targets ~history:[])
        ; test_case "earlier assistant history cannot hide later picture evidence" `Quick
            (test_picture_review_uses_only_image_targets
               ~history:[user "Check the next pair."; assistant "Ready."])
        ; test_case "CLI refuses assistant history before dispatch" `Quick test_cli_refuses_assistant_without_dispatch
        ; test_case "a conversation on a CLI lane waits for configuration" `Quick
            test_a_conversation_on_a_cli_lane_waits_for_configuration
        ; test_case "a conversation waits for its held HTTP slot beside a CLI slot" `Quick
            test_a_conversation_waits_for_its_held_http_slot_beside_a_cli_slot
        ; test_case "a conversation refused for size ends beside a CLI slot" `Quick
            test_a_conversation_refused_for_size_ends_beside_a_cli_slot
        ; test_case "a conversation waits for its HTTP seat beside a free CLI seat" `Quick
            test_a_conversation_waits_for_its_http_seat_beside_a_free_cli_seat
        ; test_case "a request cut while its walk waits is asked again" `Quick
            test_a_request_cut_while_its_walk_waits_is_asked_again
        ; test_case "request shape advances HTTP without replacing baseline" `Quick test_requested_shape_advances_http_without_replacing_baseline
        ; test_case "act object survives HTTP proof reopen and Browser delivery" `Quick
            (test_consumer_act_answer_survives_host_proof Object_action)
        ; test_case "act null survives HTTP proof reopen and Browser delivery" `Quick
            (test_consumer_act_answer_survives_host_proof Null_action)
        ; test_case "real HTTP admission preserves trusted Background" `Quick
            (test_http_flow_preserves_host_admission_class Agent_core.Llm_provider.Admission_class.Background)
        ; test_case "real HTTP admission preserves trusted Standard" `Quick
            (test_http_flow_preserves_host_admission_class Agent_core.Llm_provider.Admission_class.Standard)
        ; test_case "worker names cannot select Background" `Quick test_worker_names_do_not_grant_background ] ) ]
