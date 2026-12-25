open Alcotest
open Llm_provider
open Test_complete_http_fixture

(* ── complete with cache ─────────────────────────────── *)

let test_complete_cache_store_and_hit () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let received = ref None and requests = ref 0 in
    let url = start_mock_server ~sw ~net:env#net ~capture_body:received
        ~on_request:(fun () -> incr requests) (anthropic_response "cached") in
    let config = make_config url in
    let store : (string, Yojson.Safe.t) Hashtbl.t = Hashtbl.create 4 in
    let cache : Cache.t =
      { get = (fun ~key -> Hashtbl.find_opt store key)
      ; set = (fun ~key ~ttl_sec:_ value -> Hashtbl.replace store key value)
      }
    in
    let first = Complete.complete ~sw ~net:env#net ~config ~messages ~cache () in
    (match first.result with
     | Ok _ -> check bool "stored in cache" true (Hashtbl.length store > 0)
     | Error _ -> fail "expected Ok first call");
    let second = Complete.complete ~sw ~net:env#net ~config ~messages ~cache () in
    (match first.request_provenance, second.request_provenance with
     | Completion_outcome.Serialized sent, Completion_outcome.Cache_reused lookup ->
       check string "cache lookup uses same body digest" sent.body_sha256 lookup.body_sha256;
       check bool "cache lookup preserves exact output decision" true
         (sent.output_token_receipt = lookup.output_token_receipt);
       let body = match !received with Some body -> body
         | None -> fail "cache miss never reached peer" in
       check string "public miss describes actual peer body"
         (Agent_core_sha256.hex body) sent.body_sha256
     | (Completion_outcome.Not_serialized | Completion_outcome.Cache_reused _
       | Completion_outcome.External_unobserved | Completion_outcome.Interrupted_unobserved), _
     | Completion_outcome.Serialized _, (Completion_outcome.Not_serialized
       | Completion_outcome.Serialized _ | Completion_outcome.External_unobserved
       | Completion_outcome.Interrupted_unobserved) ->
       fail "cache reuse must be distinct from a dispatched request");
    check int "cache hit made no second HTTP request" 1 !requests;
    match second.result with
    | Ok resp ->
      let text =
        List.filter_map
          (function
            | Llm_provider.Types.Text s -> Some s
            | _ -> None)
          resp.content
        |> String.concat ""
      in
      check string "from cache" "cached" text;
      Eio.Switch.fail sw Exit
    | Error _ -> fail "expected Ok second call"
  with
  | Exit -> ()
;;

let with_response_cache_server ?(response_body = anthropic_response "cached") f =
  Eio_main.run @@ fun env ->
  try
    Eio.Switch.run @@ fun sw ->
    let captured = ref None in
    let bodies = ref [] in
    let url = start_mock_server ~sw ~net:env#net ~capture_body:captured
        ~on_request:(fun () -> bodies := Option.get !captured :: !bodies) response_body in
    let store = Hashtbl.create 4 in
    let cache : Cache.t =
      { get = (fun ~key -> Hashtbl.find_opt store key)
      ; set = (fun ~key ~ttl_sec value ->
          check int "response cache TTL is unchanged" Constants.Cache.default_ttl_sec ttl_sec;
          Hashtbl.replace store key value)
      } in
    f ~sw ~net:env#net ~url ~cache ~bodies;
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_shared_admission_keeps_http_cache_replay_credential_scoped () =
  with_response_cache_server @@ fun ~sw ~net ~url ~cache ~bodies ->
  let account = match Provider_config.Admission_account.of_string "shared-cache-test" with
    | Ok account -> account
    | Error detail -> fail detail
  in
  let base = make_config url in
  let run key =
    let config = { base with api_key = Secret.of_string key;
                   admission_account = Some account; max_concurrent_requests = Some 1 } in
    let outcome = Complete.complete ~sw ~net ~config ~messages ~cache () in
    (match outcome.result with Ok _ -> () | Error _ -> fail "fixture completion failed");
    match outcome.request_provenance with
    | Completion_outcome.Serialized _ -> false
    | Completion_outcome.Cache_reused _ -> true
    | Completion_outcome.Not_serialized | Completion_outcome.External_unobserved
    | Completion_outcome.Interrupted_unobserved -> fail "expected an HTTP dispatch or a cache hit"
  in
  check (list bool) "each credential reuses its own answer"
    [false; true; false; true; true]
    (List.map run ["key-one"; "key-one"; "key-two"; "key-one"; "key-two"]);
  check int "one HTTP request per credential" 2 (List.length !bodies)
;;

let with_response_cache_catalog f =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    Llm_provider.Catalog_snapshot.publish previous) f
;;

let response_cache_catalog ~ceiling ~replay =
  match Model_catalog.of_toml_string ~source:"response cache projection fixture"
      (Printf.sprintf {|[[models]]
model_id = "response-cache-model"
base = "anthropic"
max_context_tokens = 4096
max_output_tokens = %d
reasoning_replay = "%s"
|} ceiling replay) with
  | Ok catalog -> catalog
  | Error detail -> fail detail
;;

let require_cached_response = function
  | Ok response -> response
  | Error _ -> fail "response-cache completion failed"
;;

let test_response_cache_tracks_catalog_defaults () =
  with_response_cache_catalog @@ fun () ->
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:64 ~replay:"preserve_always"))) ~providers:(None)));
  with_response_cache_server @@ fun ~sw ~net ~url ~cache ~bodies ->
  let config = Provider_config.make ~kind:Anthropic ~model_id:"response-cache-model"
      ~base_url:url ~request_path:"/v1/messages" () in
  let run () = (Complete.complete ~sw ~net ~config ~messages ~cache ()).Llm_provider.Completion_outcome.result |> require_cached_response in
  ignore (run ());
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:16 ~replay:"preserve_always"))) ~providers:(None)));
  ignore (run ());
  ignore (run ());
  check int "changed resolved body misses; identical body hits" 2 (List.length !bodies);
  let ceilings = List.rev !bodies |> List.map (fun body ->
    Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "max_tokens" |> to_int)) in
  check (list int) "each dispatched body has its own resolved ceiling" [64;16] ceilings
;;

let test_response_cache_tracks_reasoning_source_projection () =
  with_response_cache_catalog @@ fun () ->
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:64 ~replay:"preserve_always"))) ~providers:(None)));
  with_response_cache_server @@ fun ~sw ~net ~url ~cache ~bodies ->
  let config = Provider_config.make ~kind:Anthropic ~model_id:"response-cache-model"
      ~base_url:url ~request_path:"/v1/messages" ~max_tokens:64 () in
  let source = Reasoning_dialect.reasoning_source_for_provider_config config |> Result.get_ok in
  let foreign = Reasoning_dialect.reasoning_source_for_provider_config
      { config with model_id = "foreign-model" } |> Result.get_ok in
  let prior_content =
    [ Types.Thinking { signature = Some "opaque-signed-history"; content = "prior reasoning" }
    ; Types.Text "prior answer" ] in
  (* The producing request had no earlier history, so the digest the record
     side stamps is the one over an empty message list. The foreign case keeps
     it, so only the reasoning source differs between the two histories. *)
  let prefix_metadata =
    match
      Backend_anthropic.transmitted_reasoning_prefix
        ~config ~messages:[] ~tools:[] ~response_content:prior_content ()
    with
    | Some prefix -> Types.Reasoning_prefix.metadata prefix
    | None -> fail "the producing request records no reasoning prefix"
  in
  let history metadata : Types.message list =
    [ { (Types.assistant_msg "prior answer") with metadata; content = prior_content }
    ; Types.user_msg "continue" ] in
  let matching = history (Types.Reasoning_source.metadata source @ prefix_metadata) in
  let mismatching = history (Types.Reasoning_source.metadata foreign @ prefix_metadata) in
  check bool "canonical content alone cannot distinguish source" true
    (List.map Api_common.message_to_json matching = List.map Api_common.message_to_json mismatching);
  let run messages = (Complete.complete ~sw ~net ~config ~messages ~cache ()).Llm_provider.Completion_outcome.result |> require_cached_response in
  ignore (run matching);
  ignore (run mismatching);
  ignore (run (history []));
  ignore (run matching);
  check int "source changes miss; identical projected bodies hit" 2 (List.length !bodies);
  let has_thinking body =
    let open Yojson.Safe.Util in
    Yojson.Safe.from_string body |> member "messages" |> to_list
    |> List.exists (fun message -> message |> member "content" |> to_list
       |> List.exists (fun block -> member "type" block = `String "thinking")) in
  check (list bool) "matching source keeps signed history; foreign or absent source strips it"
    [true;false] (List.rev_map has_thinking !bodies)
;;

let test_response_cache_does_not_restamp_cached_reasoning () =
  with_response_cache_catalog @@ fun () ->
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:64 ~replay:"preserve_always"))) ~providers:(None)));
  let response_body = {|{"id":"cached-reasoning","type":"message","role":"assistant","model":"response-cache-model","content":[{"type":"thinking","thinking":"original reasoning","signature":"original-signature"},{"type":"text","text":"answer"}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":5}}|} in
  with_response_cache_server ~response_body @@ fun ~sw ~net ~url ~cache ~bodies ->
  let config = Provider_config.make ~kind:Anthropic ~model_id:"response-cache-model"
      ~base_url:url ~request_path:"/v1/messages" ~max_tokens:64 () in
  let run () = (Complete.complete ~sw ~net ~config ~messages ~cache ()).Llm_provider.Completion_outcome.result |> require_cached_response in
  let original = run () in
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:64 ~replay:"no_replay"))) ~providers:(None)));
  let current_source = Reasoning_dialect.reasoning_source_for_provider_config config |> Result.get_ok in
  let cached = run () in
  check int "unchanged effective body reuses the stored response" 1 (List.length !bodies);
  check bool "cached signed content is unchanged" true (cached.content = original.content);
  (* A hit replays the original call's telemetry, including its reasoning
     source, but not the three latency figures: they describe a network round
     trip this call never made (#42728). *)
  let without_latency (t : Types.inference_telemetry) =
    { t with request_latency_ms = None; ttfrc_ms = None; prefill_ms = None } in
  check bool "the stored call measured a network latency" true
    (match original.telemetry with
     | Some t -> Option.is_some t.request_latency_ms
     | None -> false);
  check bool "a hit carries no latency of its own" true
    (match cached.telemetry with
     | Some t -> t = without_latency t
     | None -> false);
  check bool "cache retains original telemetry apart from latency" true
    (cached.telemetry = Option.map without_latency original.telemetry);
  let original_source = Option.bind original.telemetry (fun telemetry -> telemetry.reasoning_source)
      |> Option.get in
  check bool "fixture changed the current source" false
    (Types.Reasoning_source.equal original_source current_source);
  let assistant = match Types.assistant_message_of_response cached with
    | Ok message -> message
    | Error error -> fail (Types.show_assistant_message_error error) in
  match Types.Reasoning_source.classify assistant.metadata with
  | Present actual -> check bool "cached reasoning keeps its original source" true
      (Types.Reasoning_source.equal original_source actual)
  | Absent | Invalid | Duplicate -> fail "cached reasoning lost its original source"
;;

let test_response_cache_reuses_admitted_body_without_dispatch_on_hit () =
  with_response_cache_catalog @@ fun () ->
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:64 ~replay:"preserve_always"))) ~providers:(None)));
  with_response_cache_server @@ fun ~sw ~net ~url ~cache ~bodies ->
  let config = Provider_config.make ~kind:Anthropic ~model_id:"response-cache-model"
      ~base_url:url ~request_path:"/v1/messages" () in
  let serialized = Complete.prepare_request ~config ~messages ()
      |> Complete.admit_request_body ~stream:false |> Result.get_ok in
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((response_cache_catalog ~ceiling:16 ~replay:"no_replay"))) ~providers:(None)));
  let observations = ref [] in
  let observer observation = observations := observation :: !observations; Ok () in
  let run () = (Complete.complete_serialized ~sw ~net serialized ~cache
      ~request_wire_observer:observer ()).Llm_provider.Completion_outcome.result |> require_cached_response in
  ignore (run ());
  ignore (run ());
  check int "admitted body cache hit does not dispatch" 1 (List.length !bodies);
  check int "admitted body cache hit does not emit a dispatch observation" 1 (List.length !observations);
  let body = List.hd !bodies in
  check int "dispatch reuses the previously admitted 64-token body" 64
    Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "max_tokens" |> to_int);
  let observation = List.hd !observations in
  let observed = Request_wire_observer.observation ~capture_id:None ~provider:observation.provider
      ~model:observation.model ~http_codec:observation.http_codec ~stream:false ~body in
  check string "dispatch evidence matches the cached body" observed.body_sha256 observation.body_sha256
;;

let suites =
  [ ( "cache"
    , [ test_case "store and hit" `Quick test_complete_cache_store_and_hit
      ; test_case "catalog defaults are part of the HTTP identity" `Quick
          test_response_cache_tracks_catalog_defaults
      ; test_case "shared admission keeps HTTP cache replay credential-scoped" `Quick
          test_shared_admission_keeps_http_cache_replay_credential_scoped
      ; test_case "reasoning source projects into HTTP cache identity" `Quick
          test_response_cache_tracks_reasoning_source_projection
      ; test_case "cached reasoning is not restamped" `Quick
          test_response_cache_does_not_restamp_cached_reasoning
      ; test_case "admitted body is reused and cache hits skip dispatch" `Quick
          test_response_cache_reuses_admitted_body_without_dispatch_on_hit
      ] )
  ]
