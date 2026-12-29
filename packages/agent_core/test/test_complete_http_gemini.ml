open Alcotest
open Llm_provider
open Test_complete_http_fixture

(* Gemini reports [usageMetadata.totalTokenCount] beside the counts the backend
   folds into [output_tokens]. That fold assumes the provider counts thoughts
   outside [candidatesTokenCount], which is a convention rather than a
   documented guarantee, so both paths carry a disagreement as a telemetry
   observation instead of failing the response or re-summing. These cases pin
   the three properties the fold relies on: stream and sync land the same
   verdict on the same field, the verdict never changes [usage], and a response
   that disagrees on several chunks keeps the first one. *)
let gemini_usage_response ?finish_reason ?(total = 400) () =
  let finish =
    match finish_reason with
    | Some reason -> Printf.sprintf {|,"finishReason":"%s"|} reason
    | None -> ""
  in
  Printf.sprintf
    {|{"candidates":[{"content":{"role":"model","parts":[{"text":"hi"}]}%s}],"usageMetadata":{"promptTokenCount":100,"candidatesTokenCount":40,"thoughtsTokenCount":260,"totalTokenCount":%d}}|}
    finish total
;;

let test_gemini_total_token_mismatch_same_on_both_paths () =
  List.iter
    (fun stream ->
      List.iter
        (fun (total, expected) ->
          Eio_main.run (fun env ->
            try
              Eio.Switch.run (fun sw ->
                let body = gemini_usage_response ~finish_reason:"STOP" ~total () in
                let body = if stream then "data: " ^ body ^ "\n\n" else body in
                let endpoint = start_mock_server ~sw ~net:env#net body in
                let config = gemini_observation_config endpoint in
                let result =
                  if stream
                  then
                    (Complete.complete_stream ~net:env#net ~config ~messages
                       ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
                  else
                    (Complete.complete ~net:env#net ~config ~messages ())
                      .Llm_provider.Completion_outcome.result
                in
                (match result with
                 | Error _ ->
                   fail
                     (Printf.sprintf "%s path failed on a usage observation"
                        (if stream then "stream" else "sync"))
                 | Ok response ->
                   (match response.Types.usage with
                    | Some usage ->
                      check int "input tokens are untouched" 100 usage.input_tokens;
                      check int "output tokens keep the thoughts fold" 300
                        usage.output_tokens
                    | None -> fail "expected usage");
                   (match response.Types.telemetry with
                    | Some telemetry ->
                      check bool "the same field carries the verdict" true
                        (telemetry.Types.total_token_mismatch = expected)
                    | None -> fail "expected telemetry");
                   check bool "a disagreement does not change the stop reason" true
                     (response.Types.stop_reason = Types.EndTurn));
                Eio.Switch.fail sw Exit)
            with Exit -> ()))
        [ 500, Some (400, 500); 400, None ])
    [ false; true ]
;;

let test_gemini_total_token_mismatch_keeps_the_first_verdict () =
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let first = gemini_usage_response ~total:500 () in
        let second = gemini_usage_response ~finish_reason:"STOP" ~total:400 () in
        let body = "data: " ^ first ^ "\n\ndata: " ^ second ^ "\n\n" in
        let endpoint = start_mock_server ~sw ~net:env#net body in
        let config = gemini_observation_config endpoint in
        let result =
          (Complete.complete_stream ~net:env#net ~config ~messages
             ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
        in
        (match result with
         | Error _ -> fail "stream failed on a usage observation"
         | Ok response ->
           (match response.Types.telemetry with
            | Some telemetry ->
              check bool "one response records the first disagreement only" true
                (telemetry.Types.total_token_mismatch = Some (400, 500))
            | None -> fail "expected telemetry"));
        Eio.Switch.fail sw Exit)
    with Exit -> ())
;;

let cached_resource_refusal code resource_name =
  Printf.sprintf
    {|{"error":{"code":%d,"details":[{"@type":"type.googleapis.com/google.rpc.ResourceInfo","resourceName":%S}]}}|}
    code resource_name
;;

let test_gemini_explicit_cache_lifecycle_and_tool_use_prompt_tokens () =
  let large_system = String.make 5000 's' in
  let tools =
    [ `Assoc
        [ "name", `String "search_docs"
        ; "description", `String "Search project documentation"
        ; "input_schema", `Assoc [ "type", `String "object" ]
        ]
    ]
  in
  let start_gemini_cache_server
        ~sw
        ~net
        ~evict_mode
        ~lookup_mode
        ~lookup_count
        ~create_count
        ~create_headers
        ~seen_bodies
        ~stream
    =
    let port = fresh_port () in
    let handler _conn req body =
      let request_body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
      let path = Cohttp.Request.uri req |> Uri.path in
      if String.equal path "/v1beta/cachedContents/cache-001"
      then (
        incr lookup_count;
        check bool "lookup is a GET" true (Cohttp.Request.meth req = `GET);
        check string "lookup carries no prompt" "" request_body;
        let header name = Cohttp.Header.get (Cohttp.Request.headers req) name in
        check (option string) "same credential" (Some "fixture-key") (header "x-goog-api-key");
        check (option string) "same quota project" (Some "proj-42") (header "x-goog-user-project");
        let status, body =
          match !lookup_mode with
          | `Live -> `OK, {|{"name":"cachedContents/cache-001","expireTime":"2099-01-01T00:00:00Z"}|}
          | `Gone -> `Not_found, {|{"error":{"code":404,"status":"NOT_FOUND"}}|}
          | `Denied -> `Forbidden, {|{"error":{"code":403,"status":"PERMISSION_DENIED"}}|}
          | `Expired -> `OK, {|{"name":"cachedContents/cache-001","expireTime":"2020-01-01T00:00:00Z"}|}
          | `Wrong -> `OK, {|{"name":"cachedContents/other","expireTime":"2020-01-01T00:00:00Z"}|}
          | `Transient -> `Service_unavailable, "{}"
          | `Unrelated -> `Not_found, "no route"
          | `Policy ->
            `Forbidden, {|{"error":{"code":403,"status":"PERMISSION_DENIED","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"SERVICE_DISABLED"}]}}|}
        in
        Cohttp_eio.Server.respond_string ~status ~body ())
      else if String.ends_with ~suffix:"/cachedContents" path
      then (
        incr create_count;
        create_headers := Cohttp.Header.to_list (Cohttp.Request.headers req);
        let json = Yojson.Safe.from_string request_body in
        let open Yojson.Safe.Util in
        check string "cachedContents model prefix" "models/fixture-gemini"
          (json |> member "model" |> to_string);
        check string "cachedContents ttl" "300s" (json |> member "ttl" |> to_string);
        check bool "cachedContents carries systemInstruction" true
          (json |> member "systemInstruction" <> `Null);
        check bool "cachedContents carries tools" true
          (json |> member "tools" <> `Null);
        Cohttp_eio.Server.respond_string
          ~status:`OK
          ~body:{|{"name":"cachedContents/cache-001","expireTime":"2099-01-01T00:00:00Z"}|}
          ())
      else (
        seen_bodies := request_body :: !seen_bodies;
        let json = Yojson.Safe.from_string request_body in
        let has_cached = Yojson.Safe.Util.(member "cachedContent" json <> `Null) in
        match !evict_mode, has_cached with
        | `Evict_404, true ->
          Cohttp_eio.Server.respond_string
            ~status:`Not_found
            ~body:(cached_resource_refusal 404 "cachedContents/cache-001")
            ()
        | `Evict_403, true ->
          Cohttp_eio.Server.respond_string
            ~status:`Forbidden
            ~body:(cached_resource_refusal 403 "cachedContents/cache-001")
            ()
        | `Missing_model, true ->
          Cohttp_eio.Server.respond_string ~status:`Not_found
            ~body:(cached_resource_refusal 404 "models/unknown") ()
        | `Other_cache, true ->
          Cohttp_eio.Server.respond_string ~status:`Not_found
            ~body:(cached_resource_refusal 404 "cachedContents/other") ()
        | `Prose, true ->
          Cohttp_eio.Server.respond_string ~status:`Forbidden
            ~body:{|{"error":{"code":403,"status":"PERMISSION_DENIED","message":"CachedContent not found (or permission denied)"}}|} ()
        | `Expired_400, true ->
          Cohttp_eio.Server.respond_string ~status:`Bad_request
            ~body:{|{"error":{"code":400,"status":"INVALID_ARGUMENT","message":"Cache content 42 is expired.","details":[]}}|} ()
        | `Opaque_404, true ->
          Cohttp_eio.Server.respond_string ~status:`Not_found
            ~body:{|{"error":{"code":404,"status":"NOT_FOUND"}}|} ()
        | `Description, true ->
          Cohttp_eio.Server.respond_string ~status:`Bad_request
            ~body:{|{"error":{"code":400,"details":[{"@type":"type.googleapis.com/google.rpc.BadRequest","fieldViolations":[{"field":"model","description":"cannot use cachedContent"}]}]}}|} ()
        | `Invalid_field, true ->
          Cohttp_eio.Server.respond_string ~status:`Bad_request
            ~body:{|{"error":{"code":400,"details":[{"@type":"type.googleapis.com/google.rpc.BadRequest","fieldViolations":[{"field":"cachedContent"}]}]}}|} ()
        | `None, true
        | (`None | `Evict_404 | `Evict_403 | `Prose | `Expired_400 | `Opaque_404 | `Invalid_field
          | `Missing_model | `Other_cache | `Description), false ->
          let resp_json =
            {|{"candidates":[{"content":{"role":"model","parts":[{"text":"cached-ok"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":100,"toolUsePromptTokenCount":14,"candidatesTokenCount":20,"thoughtsTokenCount":10,"cachedContentTokenCount":80,"totalTokenCount":144},"modelVersion":"fixture-gemini"}|}
          in
          let body = if stream then "data: " ^ resp_json ^ "\n\n" else resp_json in
          Cohttp_eio.Server.respond_string ~status:`OK ~body ())
    in
    let socket =
      Eio.Net.listen
        net
        ~sw
        ~backlog:8
        ~reuse_addr:true
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
    in
    let server = Cohttp_eio.Server.make ~callback:handler () in
    Eio.Fiber.fork ~sw (fun () ->
      Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
    Printf.sprintf "http://127.0.0.1:%d" port
  in
  List.iter
    (fun (stream, use_serialized) ->
       Gemini_context_cache.clear_for_tests ();
       Eio_main.run (fun env ->
         try
           Eio.Switch.run (fun sw ->
             let evict_mode = ref `None in
             let lookup_mode = ref `Live in
             let lookup_count = ref 0 in
             let create_count = ref 0 in
             let create_headers = ref [] in
             let seen_bodies = ref [] in
             let endpoint =
               start_gemini_cache_server
                 ~sw
                 ~net:env#net
                 ~evict_mode
                 ~lookup_mode
                 ~lookup_count
                 ~create_count
                 ~create_headers
                 ~seen_bodies
                 ~stream
             in
             let config =
               Provider_config.make
                 ~kind:Provider_config.Gemini
                 ~model_id:"fixture-gemini"
                 ~base_url:(endpoint ^ "/v1beta")
                 ~api_key:"fixture-key"
                 ~headers:[ "x-goog-user-project", "proj-42" ]
                 ~system_prompt:large_system
                 ~explicit_context_cache_ttl_s:300
                 ~model_capabilities_override:Capabilities.gemini_capabilities
                 ()
             in
             let run_call_observed ~trace_context =
               let wire_obs = ref [] in
               let statuses = ref [] in
               let request_wire_observer obs =
                 wire_obs := obs :: !wire_obs;
                 Ok ()
               in
               let metrics =
                 { Metrics.noop with
                   on_http_status = (fun ~provider:_ ~model_id:_ ~status ->
                     statuses := status :: !statuses)
                 }
               in
               let outcome =
                 if use_serialized
                 then (
                   let serialized =
                     match
                       Complete.admit_request_body
                         ~stream
                         (Complete.prepare_request ~config ~messages ~tools ~trace_context ())
                     with
                     | Ok s -> s
                     | Error _ -> fail "admit_request_body failed"
                   in
                   if stream
                   then
                     Complete.complete_stream_serialized
                       ~net:env#net
                       ~metrics
                       ~request_wire_observer
                       serialized
                       ~on_event:(fun _ -> ())
                       ()
                   else
                     Complete.complete_serialized
                       ~net:env#net
                       ~metrics
                       ~request_wire_observer
                       serialized
                       ())
                 else if stream
                 then
                   Complete.complete_stream
                     ~net:env#net
                     ~metrics
                     ~request_wire_observer
                     ~config
                     ~messages
                     ~tools
                     ~trace_context
                     ~on_event:(fun _ -> ())
                     ()
                 else
                   Complete.complete
                     ~net:env#net
                     ~metrics
                     ~request_wire_observer
                     ~config
                     ~messages
                     ~tools
                     ~trace_context
                     ()
               in
               outcome, List.rev !wire_obs, List.rev !statuses
             in
             let label = Printf.sprintf "stream=%b serialized=%b" stream use_serialized in
             let trace_turn_1 =
               [ "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
               ; "tracestate", "masc=turn1"
               ]
             in
             let trace_turn_2 =
               [ "traceparent", "00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-bbbbbbbbbbbbbbbb-01"
               ; "tracestate", "masc=turn2"
               ]
             in
             let trace_turn_3 =
               [ "traceparent", "00-cccccccccccccccccccccccccccccccc-dddddddddddddddd-01" ]
             in
             (* Turn 1: cold create + dispatch with cachedContent *)
             let outcome1, obs1, statuses1 = run_call_observed ~trace_context:trace_turn_1 in
             (match outcome1.Llm_provider.Completion_outcome.result with
              | Error _ -> fail (label ^ ": turn 1 failed")
              | Ok resp ->
                check int (label ^ ": create called once on cold turn") 1 !create_count;
                check bool (label ^ ": create POST includes custom header") true
                  (List.exists
                     (fun (k, v) ->
                        String.equal (String.lowercase_ascii k) "x-goog-user-project"
                        && String.equal v "proj-42")
                     !create_headers);
                check bool (label ^ ": create POST forwards traceparent header") true
                  (List.exists
                     (fun (k, v) ->
                        String.equal (String.lowercase_ascii k) "traceparent"
                        && String.equal v "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")
                     !create_headers);
                check int (label ^ ": single content-type header on create POST") 1
                  (List.length
                     (List.filter
                        (fun (k, _) ->
                           String.equal (String.lowercase_ascii k) "content-type")
                        !create_headers));
                check int (label ^ ": turn 1 emits one wire observation") 1 (List.length obs1);
                check (list int) (label ^ ": turn 1 status") [ 200 ] statuses1;
                (match resp.Types.usage with
                 | Some u ->
                   check int (label ^ ": input_tokens folds toolUsePromptTokenCount") 114
                     u.input_tokens;
                   check int (label ^ ": cache_read_input_tokens") 80 u.cache_read_input_tokens;
                   check int (label ^ ": output_tokens folds thoughts") 30 u.output_tokens
                 | None -> fail (label ^ ": expected usage"));
                (match resp.Types.telemetry with
                 | Some t ->
                   check (option int) (label ^ ": telemetry.tool_use_prompt_tokens") (Some 14)
                     t.tool_use_prompt_tokens;
                   check bool (label ^ ": total_token_mismatch agrees") true
                     (t.total_token_mismatch = None)
                 | None -> fail (label ^ ": expected telemetry")));
             let body1 = Yojson.Safe.from_string (List.hd !seen_bodies) in
             check string (label ^ ": turn 1 sends cachedContent") "cachedContents/cache-001"
               Yojson.Safe.Util.(body1 |> member "cachedContent" |> to_string);
             check bool (label ^ ": turn 1 omits systemInstruction") true
               Yojson.Safe.Util.(body1 |> member "systemInstruction" = `Null);
             check bool (label ^ ": turn 1 omits tools") true
               Yojson.Safe.Util.(body1 |> member "tools" = `Null);
             (* Turn 2: warm reuse across distinct per-span trace_context without second POST /cachedContents *)
             let outcome2, obs2, statuses2 = run_call_observed ~trace_context:trace_turn_2 in
             (match outcome2.Llm_provider.Completion_outcome.result with
              | Error _ -> fail (label ^ ": turn 2 failed")
              | Ok _ ->
                check int (label ^ ": create still called only once on warm reuse") 1 !create_count;
                check int (label ^ ": turn 2 emits one wire observation") 1 (List.length obs2);
                check (list int) (label ^ ": turn 2 status") [ 200 ] statuses2);
             (* The request itself is evidence. An unrelated refusal stays
                visible, does not send the prefix again, and leaves a warm cache. *)
             List.iter (fun (mode, expected, lookup) ->
               evict_mode := mode;
               lookup_mode := Option.value ~default:`Live lookup;
               let lookups = !lookup_count in
               let before = List.length !seen_bodies in
               let refusal, observations, statuses = run_call_observed ~trace_context:trace_turn_2 in
               check bool (label ^ ": original refusal") true
                 (Result.is_error refusal.Llm_provider.Completion_outcome.result);
               check (list int) (label ^ ": status preserved") [expected] statuses;
               check int (label ^ ": one wire observation") 1 (List.length observations);
               check int (label ^ ": only inspect ambiguous refusals")
                 (lookups + Bool.to_int (Option.is_some lookup)) !lookup_count;
               check int (label ^ ": no implicit replay") (before + 1) (List.length !seen_bodies);
               evict_mode := `None;
               let reused, _, _ = run_call_observed ~trace_context:trace_turn_2 in
               check bool (label ^ ": still usable") true
                 (Result.is_ok reused.Llm_provider.Completion_outcome.result);
               check int (label ^ ": no replacement created") 1 !create_count)
               [ `Missing_model, 404, None; `Other_cache, 404, None; `Description, 400, None
               ; `Prose, 403, Some `Live; `Expired_400, 400, Some `Wrong
               ; `Opaque_404, 404, Some `Transient; `Prose, 403, Some `Policy
               ; `Prose, 403, Some `Unrelated; `Expired_400, 400, Some `Live
               ];
             evict_mode := `Invalid_field;
             let before_field = List.length !seen_bodies in
             let plain, _, _ = run_call_observed ~trace_context:trace_turn_2 in
             check bool (label ^ ": refused field retries plain") true
               (Result.is_ok plain.Llm_provider.Completion_outcome.result);
             check int (label ^ ": only one retry") (before_field + 2) (List.length !seen_bodies);
             evict_mode := `None;
             ignore (run_call_observed ~trace_context:trace_turn_2);
             check int (label ^ ": a field error did not evict the handle") 1 !create_count;
             (* Turn 3: stale cachedContent (404 on sync, 403 on stream) -> invalidate + implicit retry
                with ONE wire observation matching final provenance and ZERO spurious 404/403 status *)
             evict_mode := if stream then `Evict_403 else `Evict_404;
             let outcome3, obs3, statuses3 = run_call_observed ~trace_context:trace_turn_3 in
             (match outcome3.Llm_provider.Completion_outcome.result with
              | Error _ -> fail (label ^ ": turn 3 fallback failed")
              | Ok _ -> ());
             check int (label ^ ": fallback emits exactly ONE wire observation") 1
               (List.length obs3);
             check (list int) (label ^ ": fallback suppresses spurious 404/403 status") [ 200 ]
               statuses3;
             let fallback_raw = List.hd !seen_bodies in
             (match outcome3.request_provenance, obs3 with
              | Completion_outcome.Serialized sealed, [ observed ] ->
                check string (label ^ ": fallback provenance matches implicit retry body")
                  (Agent_core_sha256.hex fallback_raw)
                  (Agent_core_sha256.to_hex sealed.body_sha256);
                check bool (label ^ ": fallback wire observation matches final provenance") true
                  (String.equal observed.body_sha256
                     (Agent_core_sha256.to_hex sealed.body_sha256))
              | _ -> fail (label ^ ": expected single serialized provenance and observation"));
             let fallback_body = Yojson.Safe.from_string fallback_raw in
             check bool (label ^ ": fallback omits cachedContent") true
               Yojson.Safe.Util.(fallback_body |> member "cachedContent" = `Null);
             check bool (label ^ ": fallback restores systemInstruction") true
               Yojson.Safe.Util.(fallback_body |> member "systemInstruction" <> `Null);
             check bool (label ^ ": fallback restores tools") true
               Yojson.Safe.Util.(fallback_body |> member "tools" <> `Null);
             evict_mode := `None;
             ignore (run_call_observed ~trace_context:trace_turn_3);
             check int (label ^ ": exact rejected resource replaced once") 2 !create_count;
             List.iter (fun (mode, lookup) ->
               evict_mode := mode;
               lookup_mode := lookup;
               let created, reads, sent = !create_count, !lookup_count, List.length !seen_bodies in
               let recovered, observations, statuses = run_call_observed ~trace_context:trace_turn_3 in
               check bool (label ^ ": confirmed stale cache recovers") true
                 (Result.is_ok recovered.Llm_provider.Completion_outcome.result);
               check int (label ^ ": one metadata read") (reads + 1) !lookup_count;
               check int (label ^ ": plain generation once") (sent + 2) (List.length !seen_bodies);
               let plain_body = Yojson.Safe.from_string (List.hd !seen_bodies) in
               check bool (label ^ ": restored prefix on plain generation") true
                 Yojson.Safe.Util.(member "cachedContent" plain_body = `Null
                                   && member "systemInstruction" plain_body <> `Null);
               check int (label ^ ": metadata not counted as generation") 1 (List.length observations);
               check (list int) (label ^ ": final status") [200] statuses;
               evict_mode := `None;
               let next, _, _ = run_call_observed ~trace_context:trace_turn_3 in
               check bool (label ^ ": next turn succeeds") true
                 (Result.is_ok next.Llm_provider.Completion_outcome.result);
               check int (label ^ ": next turn replaces the handle") (created + 1) !create_count)
               [ `Prose, `Gone; `Opaque_404, `Denied; `Expired_400, `Expired ];
             (* Invalid non-positive explicit_context_cache_ttl_s fails closed *)
             let invalid_cfg =
               { config with explicit_context_cache_ttl_s = Some 0 }
             in
             (match Complete_common.request_admission invalid_cfg with
              | Error _ -> ()
              | Ok () -> fail "non-positive explicit_context_cache_ttl_s must fail closed");
             Eio.Switch.fail sw Exit)
         with Exit -> ()))
    [ false, false; true, false; false, true; true, true ];
  Gemini_context_cache.clear_for_tests ()
;;

let test_gemini_single_auth_resolve_and_bearer_rotation () =
  let large_system = String.make 5000 'a' in
  List.iter
    (fun stream ->
       Gemini_context_cache.clear_for_tests ();
       Eio_main.run (fun env ->
         try
           Eio.Switch.run (fun sw ->
             let evict_next = ref false in
             let create_count = ref 0 in
             let create_auths = ref [] in
             let gen_auths = ref [] in
             let port = fresh_port () in
             let handler _conn req body =
               let req_body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
               let path = Cohttp.Request.uri req |> Uri.path in
               let auth =
                 Cohttp.Header.get (Cohttp.Request.headers req) "authorization"
                 |> Option.value ~default:""
               in
               if String.ends_with ~suffix:"/cachedContents" path
               then (
                 incr create_count;
                 create_auths := auth :: !create_auths;
                 Cohttp_eio.Server.respond_string
                   ~status:`OK
                   ~body:{|{"name":"cachedContents/vertex-001","expireTime":"2099-01-01T00:00:00Z"}|}
                   ())
               else (
                 gen_auths := auth :: !gen_auths;
                 let json = Yojson.Safe.from_string req_body in
                 let has_cached = Yojson.Safe.Util.(member "cachedContent" json <> `Null) in
                 if !evict_next && has_cached
                 then
                   Cohttp_eio.Server.respond_string
                     ~status:`Not_found
                     ~body:(cached_resource_refusal 404 "cachedContents/vertex-001")
                     ()
                 else (
                   let resp_json =
                     {|{"candidates":[{"content":{"role":"model","parts":[{"text":"vertex-ok"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":50,"candidatesTokenCount":5,"totalTokenCount":55},"modelVersion":"fixture-gemini"}|}
                   in
                   let body = if stream then "data: " ^ resp_json ^ "\n\n" else resp_json in
                   Cohttp_eio.Server.respond_string ~status:`OK ~body ()))
             in
             let socket =
               Eio.Net.listen
                 env#net
                 ~sw
                 ~backlog:8
                 ~reuse_addr:true
                 (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
             in
             let server = Cohttp_eio.Server.make ~callback:handler () in
             Eio.Fiber.fork ~sw (fun () ->
               Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
             let resolve_calls = ref 0 in
             let current_token = ref "fixture-oauth-hour-1" in
             let credential_source =
               Provider_config.Refreshable_credential
                 (fun () ->
                    incr resolve_calls;
                    Ok (Secret.of_string !current_token))
             in
             let config =
               Provider_config.make
                 ~kind:Provider_config.Gemini
                 ~model_id:"fixture-gemini"
                 ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
                 ~auth_scheme:Provider_config.Bearer_token
                 ~credential_source
                 ~system_prompt:large_system
                 ~explicit_context_cache_ttl_s:300
                 ~model_capabilities_override:Capabilities.gemini_capabilities
                 ()
             in
             let run_turn () =
               if stream
               then
                 (Complete.complete_stream
                    ~net:env#net
                    ~config
                    ~messages
                    ~on_event:(fun _ -> ())
                    ())
                   .Llm_provider.Completion_outcome.result
               else
                 (Complete.complete ~net:env#net ~config ~messages ())
                   .Llm_provider.Completion_outcome.result
             in
             let label = Printf.sprintf "stream=%b" stream in
             (* Turn 1: cold create + generateContent must resolve auth headers ONCE *)
             (match run_turn () with
              | Ok _ -> ()
              | Error _ -> fail (label ^ ": turn 1 failed"));
             check int (label ^ ": turn 1 resolves auth_headers exactly once") 1 !resolve_calls;
             check int (label ^ ": turn 1 creates cachedContents once") 1 !create_count;
             check (list string) (label ^ ": create saw hour-1 bearer")
               [ "Bearer fixture-oauth-hour-1" ] !create_auths;
             check (list string) (label ^ ": generate saw identical hour-1 bearer")
               [ "Bearer fixture-oauth-hour-1" ] !gen_auths;
             (* Turn 2: rotate OAuth token -> MUST reuse cachedContents without creating a second one *)
             current_token := "fixture-oauth-hour-2";
             (match run_turn () with
              | Ok _ -> ()
              | Error _ -> fail (label ^ ": turn 2 failed"));
             check int (label ^ ": turn 2 resolves auth_headers once (total 2)") 2 !resolve_calls;
             check int (label ^ ": rotating bearer token reuses cachedContents (still 1 create)")
               1 !create_count;
             check string (label ^ ": turn 2 generate used rotated hour-2 bearer")
               "Bearer fixture-oauth-hour-2" (List.hd !gen_auths);
             (* Turn 3: stale 404 fallback must ALSO reuse the single resolved auth_headers *)
             evict_next := true;
             current_token := "fixture-oauth-hour-3";
             (match run_turn () with
              | Ok _ -> ()
              | Error _ -> fail (label ^ ": turn 3 fallback failed"));
             check int (label ^ ": turn 3 fallback resolves auth_headers once (total 3)")
               3 !resolve_calls;
             Eio.Switch.fail sw Exit)
         with Exit -> ()))
    [ false; true ];
  Gemini_context_cache.clear_for_tests ()
;;

let test_gemini_401_invalidates_and_recovers_once () =
  let large_system = String.make 5000 'z' in
  List.iter
    (fun stream ->
       Gemini_context_cache.clear_for_tests ();
       Eio_main.run (fun env ->
         try
           Eio.Switch.run (fun sw ->
             let cached_token = ref (Some "fixture-revoked-token") in
             let invalidations = ref 0 in
             let refreshes = ref 0 in
             let create_calls = ref 0 in
             let gen_calls = ref 0 in
             let received_posts = ref 0 in
             let port = fresh_port () in
             let handler _conn req _body =
               if Cohttp.Request.meth req = `POST then incr received_posts;
               let path = Cohttp.Request.uri req |> Uri.path in
               let auth =
                 Cohttp.Header.get (Cohttp.Request.headers req) "authorization"
                 |> Option.value ~default:""
               in
               if String.ends_with ~suffix:"/cachedContents" path
               then (
                 incr create_calls;
                 if String.equal auth "Bearer fixture-fresh-token"
                 then
                   Cohttp_eio.Server.respond_string
                     ~status:`OK
                     ~body:{|{"name":"cachedContents/recovered-1","expireTime":"2099-01-01T00:00:00Z"}|}
                     ()
                 else
                   Cohttp_eio.Server.respond_string
                     ~status:`Unauthorized
                     ~body:{|{"error":{"code":401,"message":"token expired"}}|}
                     ())
               else (
                 incr gen_calls;
                 if String.equal auth "Bearer fixture-fresh-token"
                 then (
                   let resp_json =
                     {|{"candidates":[{"content":{"role":"model","parts":[{"text":"recovered-ok"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":2,"totalTokenCount":12},"modelVersion":"fixture-gemini"}|}
                   in
                   let body = if stream then "data: " ^ resp_json ^ "\n\n" else resp_json in
                   Cohttp_eio.Server.respond_string ~status:`OK ~body ())
                 else
                   Cohttp_eio.Server.respond_string
                     ~status:`Unauthorized
                     ~body:{|{"error":{"code":401,"message":"token expired"}}|}
                     ())
             in
             let socket =
               Eio.Net.listen
                 env#net
                 ~sw
                 ~backlog:8
                 ~reuse_addr:true
                 (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
             in
             let server = Cohttp_eio.Server.make ~callback:handler () in
             Eio.Fiber.fork ~sw (fun () ->
               Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
             let credential_source =
               Provider_config.make_refreshable_credential
                 ~invalidate:(fun () ->
                   incr invalidations;
                   cached_token := None)
                 (fun () ->
                    match !cached_token with
                    | Some tok -> Ok (Secret.of_string tok)
                    | None ->
                      incr refreshes;
                      cached_token := Some "fixture-fresh-token";
                      Ok (Secret.of_string "fixture-fresh-token"))
             in
             let config =
               Provider_config.make
                 ~kind:Provider_config.Gemini
                 ~model_id:"fixture-gemini"
                 ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
                 ~auth_scheme:Provider_config.Bearer_token
                 ~credential_source
                 ~system_prompt:large_system
                 ~explicit_context_cache_ttl_s:300
                 ~model_capabilities_override:Capabilities.gemini_capabilities
                 ()
             in
             let run_turn () =
               let statuses = ref [] in
               let metrics =
                 { Metrics.noop with
                   on_http_status = (fun ~provider:_ ~model_id:_ ~status ->
                     statuses := status :: !statuses)
                 }
               in
               let counts = Http_request_observer.Dispatch_counts.create () in
               let before = !received_posts in
               let res = Http_request_observer.with_dispatch_counter counts (fun () ->
                 if stream
                 then
                   (Complete.complete_stream
                      ~net:env#net
                      ~metrics
                      ~config
                      ~messages
                      ~on_event:(fun _ -> ())
                      ())
                     .Llm_provider.Completion_outcome.result
                 else
                   (Complete.complete ~net:env#net ~metrics ~config ~messages ())
                     .Llm_provider.Completion_outcome.result
               ) in
               let snapshot = Http_request_observer.Dispatch_counts.snapshot counts in
               let received = !received_posts - before in
               check int "native POST entries match the HTTP receiver" received snapshot.dispatched;
               check int "every actual HTTP response supplied headers" received snapshot.response_headers_received;
               res, List.rev !statuses
             in
             let label = Printf.sprintf "stream=%b" stream in
             (* Turn 1: stale token hits 401 on /cachedContents -> invalidates ONCE,
                refreshes immediately, and dispatches generateContent ONCE with the
                fresh token (zero doomed 401 generation RTT and zero double invalidation). *)
             let res1, statuses1 = run_turn () in
             (match res1 with
              | Ok _ -> ()
              | Error _ -> fail (label ^ ": turn 1 should recover from 401"));
             check int (label ^ ": invalidator called exactly once on 401") 1 !invalidations;
             check int (label ^ ": exactly one fresh token fetch") 1 !refreshes;
             check int (label ^ ": generateContent skipped doomed stale-token RTT") 1 !gen_calls;
             check (list int) (label ^ ": suppresses premature 401 status") [ 200 ] statuses1;
             (* Turn 2: 401 on /cachedContents was NOT negative-cached, so now creates cache! *)
             let res2, _ = run_turn () in
             (match res2 with
              | Ok _ -> ()
              | Error _ -> fail (label ^ ": turn 2 failed"));
             check int (label ^ ": 401 was not negative-cached (2nd create succeeded)")
               2 !create_calls;
             Eio.Switch.fail sw Exit)
         with Exit -> ()))
    [ false; true ];
  Gemini_context_cache.clear_for_tests ()
;;

let test_stream_non_cached_401_budget_and_knob_labels () =
  let large_system = String.make 5000 'q' in
  (* 1. Non-cached streaming 401 retry deducts first-attempt elapsed time from first_event_timeout_s *)
  Eio_main.run (fun env ->
    try
      Eio.Time.with_timeout_exn env#clock 5.0 @@ fun () ->
      Eio.Switch.run (fun sw ->
        let clock = Eio_mock.Clock.make () in
        let first_event_timeout_s = 0.35 in
        let cached_token = ref (Some "fixture-stale-noncached") in
        let invalidations = ref 0 in
        let gen_calls = ref 0 in
        let port = fresh_port () in
        let handler _conn req _body =
          incr gen_calls;
          let auth =
            Cohttp.Header.get (Cohttp.Request.headers req) "authorization"
            |> Option.value ~default:""
          in
          if String.equal auth "Bearer fixture-stale-noncached"
          then (
            Eio_mock.Clock.set_time clock 0.20;
            Cohttp_eio.Server.respond_string
              ~status:`Unauthorized
              ~body:{|{"error":{"code":401,"message":"expired"}}|}
              ())
          else (
            (* The retry reached the server, so the first request has
               already spent part of the turn budget. Fire the actual
               deadline the client armed, keeping these headers pending. *)
            Eio_mock.Clock.advance clock;
            Eio.Fiber.await_cancel ())
        in
        let socket =
          Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let credential_source =
          Provider_config.make_refreshable_credential
            ~invalidate:(fun () ->
              incr invalidations;
              cached_token := None)
            (fun () ->
               match !cached_token with
               | Some tok -> Ok (Secret.of_string tok)
               | None ->
                 cached_token := Some "fixture-fresh-noncached";
                 Ok (Secret.of_string "fixture-fresh-noncached"))
        in
        let config =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:"fixture-gemini-no-cache"
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~auth_scheme:Provider_config.Bearer_token
            ~credential_source
            ~model_capabilities_override:
              { Capabilities.gemini_capabilities with
                prompt_cache_wire = Capabilities.No_prompt_cache_wire
              }
            ()
        in
        let counts = Http_request_observer.Dispatch_counts.create () in
        let res = Http_request_observer.with_dispatch_counter counts (fun () ->
          (Complete.complete_stream
             ~net:env#net
             ~clock
             ~first_event_timeout_s
             ~config
             ~messages
             ~on_event:(fun _ -> ())
             ())
            .Llm_provider.Completion_outcome.result)
        in
        let observed = Http_request_observer.Dispatch_counts.snapshot counts in
        check int "both physical dispatches entered" !gen_calls observed.dispatched;
        check int "only the 401 headers arrived within the window" 1 observed.response_headers_received;
        (match res with
         | Error (Http_error.TimeoutError { phase = Http_error.First_token; _ }) -> ()
         | _ -> fail "non-cached stream 401 retry must deduct elapsed time and time out");
        check (float 1e-9) "the retry kept the turn's first-event deadline"
          first_event_timeout_s (Eio.Time.now clock);
        check int "non-cached 401 invalidated once" 1 !invalidations;
        check int "non-cached 401 retried once before hitting deducted budget" 2 !gen_calls;
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  (* 2. body_timeout_s-only exhaustion reports body_timeout_s_exceeded in Streaming_summary,
        and non-positive streaming timeouts fail closed with AcceptRejected before /cachedContents *)
  Gemini_context_cache.clear_for_tests ();
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let create_calls = ref 0 in
        let port = fresh_port () in
        let handler _conn req _body =
          let path = Cohttp.Request.uri req |> Uri.path in
          if String.ends_with ~suffix:"/cachedContents" path
          then (
            incr create_calls;
            Eio.Time.sleep env#clock 0.25;
            Cohttp_eio.Server.respond_string
              ~status:`OK
              ~body:{|{"name":"cachedContents/slow-body","expireTime":"2099-01-01T00:00:00Z"}|}
              ())
          else
            Cohttp_eio.Server.respond_string
              ~status:`OK
              ~body:
                ("data: "
                 ^ {|{"candidates":[{"content":{"role":"model","parts":[{"text":"ok"}]},"finishReason":"STOP"}]}|}
                 ^ "\n\n")
              ()
        in
        let socket =
          Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let config =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:"fixture-gemini"
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~api_key:"fixture-key"
            ~system_prompt:large_system
            ~explicit_context_cache_ttl_s:300
            ~model_capabilities_override:Capabilities.gemini_capabilities
            ()
        in
        (* 2c: invalid non-positive first_event_timeout_s & body_timeout_s reject before /cachedContents *)
        (match
           (Complete.complete_stream
              ~net:env#net
              ~clock:env#clock
              ~first_event_timeout_s:0.0
              ~config
              ~messages
              ~on_event:(fun _ -> ())
              ())
             .Llm_provider.Completion_outcome.result
         with
         | Error (Http_error.AcceptRejected _) -> ()
         | _ -> fail "non-positive first_event_timeout_s must fail with AcceptRejected");
        (match
           (Complete.complete_stream
              ~net:env#net
              ~clock:env#clock
              ~body_timeout_s:(-1.0)
              ~config
              ~messages
              ~on_event:(fun _ -> ())
              ())
             .Llm_provider.Completion_outcome.result
         with
         | Error (Http_error.AcceptRejected _) -> ()
         | _ -> fail "negative body_timeout_s must fail with AcceptRejected");
        check int "invalid streaming deadlines never call POST /cachedContents" 0 !create_calls;
        (* 2b: body_timeout_s-only exhaustion carries body_timeout_s_exceeded terminal label *)
        let summaries = ref [] in
        let on_telemetry = function
          | Telemetry_event.Streaming_summary { terminal; _ } ->
            summaries := terminal :: !summaries
          | _ -> ()
        in
        (match
           (Complete.complete_stream
              ~net:env#net
              ~clock:env#clock
              ~body_timeout_s:0.08
              ~on_telemetry
              ~config
              ~messages
              ~on_event:(fun _ -> ())
              ())
             .Llm_provider.Completion_outcome.result
         with
         | Error (Http_error.TimeoutError { phase = Http_error.First_token; message }) ->
           check bool "message names body_timeout_s" true
             (String.starts_with ~prefix:"body_timeout_s" message)
         | _ -> fail "body_timeout_s-only exhaustion must return First_token TimeoutError");
        (match !summaries with
         | [ Telemetry_event.Terminal_error label ] ->
           check string "summary terminal names body_timeout_s_exceeded"
             "body_timeout_s_exceeded:awaiting_first_event" label
         | _ -> fail "expected single Streaming_summary with body_timeout_s_exceeded");
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  Gemini_context_cache.clear_for_tests ()
;;

let test_gemini_context_cache_single_flight_and_cancellation () =
  Gemini_context_cache.clear_for_tests ();
  let large_system = String.make 5000 'c' in
  let prefix =
    Backend_gemini.extract_cacheable_prefix
      ~config:
        (Provider_config.make
           ~kind:Provider_config.Gemini
           ~model_id:"fixture-gemini"
           ~base_url:"http://127.0.0.1/v1beta"
           ~system_prompt:large_system
           ())
      ~messages
      ()
    |> Result.get_ok
  in
  (* 1. N=6 concurrent Eio fibers coalesce into ONE outbound POST /cachedContents *)
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let create_calls = Atomic.make 0 in
        let leader_entered, mark_leader_entered = Eio.Promise.create () in
        let gate, open_gate = Eio.Promise.create () in
        let port = fresh_port () in
        let handler _conn _req _body =
          let n = Atomic.fetch_and_add create_calls 1 + 1 in
          if n = 1
          then (
            Eio.Promise.resolve mark_leader_entered ();
            Eio.Promise.await gate);
          Cohttp_eio.Server.respond_string
            ~status:`OK
            ~body:
              (Printf.sprintf
                 {|{"name":"cachedContents/coalesced-%d","expireTime":"2099-01-01T00:00:00Z"}|}
                 n)
            ()
        in
        let socket =
          Eio.Net.listen
            env#net
            ~sw
            ~backlog:16
            ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let config =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:"fixture-gemini"
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~api_key:"fixture-key"
            ~system_prompt:large_system
            ~explicit_context_cache_ttl_s:300
            ~model_capabilities_override:Capabilities.gemini_capabilities
            ()
        in
        let results = Array.make 6 None in
        Eio.Switch.run (fun work_sw ->
          for i = 0 to 5 do
            Eio.Fiber.fork ~sw:work_sw (fun () ->
              results.(i)
              <- Gemini_context_cache.resolve_or_create
                   ~net:env#net
                   ~clock:env#clock
                   ~config
                   ~auth_headers:[ "x-goog-api-key", "fixture-key" ]
                   ~ttl_s:300
                   ~prefix
                   ())
          done;
          Eio.Promise.await leader_entered;
          Eio.Fiber.yield ();
          Eio.Fiber.yield ();
          Eio.Promise.resolve open_gate ());
        check int "6 concurrent fibers trigger exactly 1 POST /cachedContents"
          1 (Atomic.get create_calls);
        Array.iter
          (fun res ->
             match res with
             | Some (h : Gemini_context_cache.handle) ->
               check string "all fibers receive shared resource_name"
                 "cachedContents/coalesced-1" h.resource_name
             | None -> fail "expected Some coalesced handle")
          results;
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  (* 2. Leader cancellation cleans up in-flight slot so waiter wakes with None (never hangs)
        and subsequent caller creates cleanly *)
  Gemini_context_cache.clear_for_tests ();
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let create_calls = Atomic.make 0 in
        let leader_entered, mark_leader_entered = Eio.Promise.create () in
        let never_gate, _ = Eio.Promise.create () in
        let port = fresh_port () in
        let handler _conn _req _body =
          let n = Atomic.fetch_and_add create_calls 1 + 1 in
          if n = 1
          then (
            Eio.Promise.resolve mark_leader_entered ();
            Eio.Promise.await never_gate);
          Cohttp_eio.Server.respond_string
            ~status:`OK
            ~body:{|{"name":"cachedContents/after-cancel","expireTime":"2099-01-01T00:00:00Z"}|}
            ()
        in
        let socket =
          Eio.Net.listen
            env#net
            ~sw
            ~backlog:16
            ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let config =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:"fixture-gemini"
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~api_key:"fixture-key"
            ~system_prompt:large_system
            ~explicit_context_cache_ttl_s:300
            ~model_capabilities_override:Capabilities.gemini_capabilities
            ()
        in
        let waiter_done, resolve_waiter_done = Eio.Promise.create () in
        let leader_cancelled = ref false in
        Eio.Switch.run (fun outer_sw ->
          let cancel_leader_promise, cancel_leader = Eio.Promise.create () in
          Eio.Fiber.fork ~sw:outer_sw (fun () ->
            try
              Eio.Switch.run (fun leader_sw ->
                Eio.Fiber.fork ~sw:leader_sw (fun () ->
                  Eio.Promise.await cancel_leader_promise;
                  Eio.Switch.fail leader_sw Exit);
                ignore
                  (Gemini_context_cache.resolve_or_create
                     ~net:env#net
                     ~clock:env#clock
                     ~config
                     ~auth_headers:[ "x-goog-api-key", "fixture-key" ]
                     ~ttl_s:300
                     ~prefix
                     ()
                   : Gemini_context_cache.handle option))
            with Exit -> leader_cancelled := true);
          Eio.Promise.await leader_entered;
          Eio.Fiber.fork ~sw:outer_sw (fun () ->
            let r =
              Gemini_context_cache.resolve_or_create
                ~net:env#net
                ~clock:env#clock
                ~config
                ~auth_headers:[ "x-goog-api-key", "fixture-key" ]
                ~ttl_s:300
                ~prefix
                ()
            in
            Eio.Promise.resolve resolve_waiter_done r);
          Eio.Fiber.yield ();
          Eio.Fiber.yield ();
          Eio.Promise.resolve cancel_leader ();
          let waiter_res =
            match
              Eio.Time.with_timeout env#clock 2.0 (fun () ->
                Ok (Eio.Promise.await waiter_done))
            with
            | Ok r -> r
            | Error `Timeout -> fail "waiter hung after leader cancellation!"
          in
          check bool "waiter woke with None after leader cancellation" true
            (Option.is_none waiter_res));
        check bool "leader switch cancelled" true !leader_cancelled;
        (* Subsequent call succeeds cleanly because in-flight slot was evicted *)
        (match
           Gemini_context_cache.resolve_or_create
             ~net:env#net
             ~clock:env#clock
             ~config
             ~auth_headers:[ "x-goog-api-key", "fixture-key" ]
             ~ttl_s:300
             ~prefix
             ()
         with
         | Some h ->
           check string "post-cancel call creates cache cleanly"
             "cachedContents/after-cancel" h.resource_name
         | None -> fail "expected post-cancel resolve_or_create to succeed");
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  Gemini_context_cache.clear_for_tests ()
;;

let test_gemini_context_cache_negative_4xx_and_transient_retry () =
  Gemini_context_cache.clear_for_tests ();
  let large_system = String.make 5000 'n' in
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let status_to_return = ref `Bad_request in
        let create_calls = ref 0 in
        let port = fresh_port () in
        let handler _conn _req _body =
          incr create_calls;
          match !status_to_return with
          | `OK ->
            Cohttp_eio.Server.respond_string
              ~status:`OK
              ~body:{|{"name":"cachedContents/live-1","expireTime":"2099-01-01T00:00:00Z"}|}
              ()
          | (`Bad_request | `Internal_server_error | `Too_many_requests | `Forbidden | `Unauthorized) as st ->
            Cohttp_eio.Server.respond_string
              ~status:st
              ~body:{|{"error":{"message":"simulated error"}}|}
              ()
        in
        let socket =
          Eio.Net.listen
            env#net
            ~sw
            ~backlog:8
            ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let mk_config tag =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:("fixture-gemini-" ^ tag)
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~api_key:"fixture-key"
            ~system_prompt:large_system
            ~explicit_context_cache_ttl_s:300
            ~model_capabilities_override:Capabilities.gemini_capabilities
            ()
        in
        let resolve ?negative_ttl_s config =
          let prefix =
            Backend_gemini.extract_cacheable_prefix ~config ~messages () |> Result.get_ok
          in
          Gemini_context_cache.resolve_or_create
            ~net:env#net
            ~clock:env#clock
            ?negative_ttl_s
            ~config
            ~auth_headers:[ "x-goog-api-key", "fixture-key" ]
            ~ttl_s:300
            ~prefix
            ()
        in
        (* 1. Permanent 400 INVALID_ARGUMENT is negative-cached *)
        status_to_return := `Bad_request;
        let cfg_400 = mk_config "400" in
        check bool "first 400 returns None" true (Option.is_none (resolve cfg_400));
        check int "first 400 sent 1 POST" 1 !create_calls;
        check bool "second call skips POST via negative cache" true
          (Option.is_none (resolve cfg_400));
        check int "still 1 POST on negative cache hit" 1 !create_calls;
        (* Negative TTL expiry allows retry *)
        let cfg_400_short = mk_config "400-short" in
        create_calls := 0;
        check bool "short-neg first 400 returns None" true
          (Option.is_none (resolve ~negative_ttl_s:0.03 cfg_400_short));
        check int "short-neg sent 1 POST" 1 !create_calls;
        Eio.Time.sleep env#clock 0.05;
        status_to_return := `OK;
        (match resolve ~negative_ttl_s:0.03 cfg_400_short with
         | Some h ->
           check string "recovered after negative TTL expiry" "cachedContents/live-1" h.resource_name;
           Gemini_context_cache.invalidate { h with resource_name = "cachedContents/retired" };
           check bool "late refusal does not evict the replacement" true
             (resolve cfg_400_short = Some h)
         | None -> fail "expected retry after negative TTL expiry");
        check int "retried after negative TTL expiry" 2 !create_calls;
        (* 2. 500, 429, 403, 401 are NEVER negative-cached *)
        List.iter
          (fun (tag, status) ->
             create_calls := 0;
             status_to_return := status;
             let cfg = mk_config tag in
             check bool (tag ^ ": first returns None") true (Option.is_none (resolve cfg));
             check bool (tag ^ ": second returns None") true (Option.is_none (resolve cfg));
             check int (tag ^ ": NOT negative-cached (2 POSTs)") 2 !create_calls)
          [ "500", `Internal_server_error
          ; "429", `Too_many_requests
          ; "403", `Forbidden
          ; "401", `Unauthorized
          ];
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  Gemini_context_cache.clear_for_tests ()
;;

let test_gemini_explicit_cache_timeout_budget_deduction () =
  let large_system = String.make 5000 't' in
  (* Case A: Sync body_timeout_s exhausted during /cachedContents -> TimeoutError, 0 generateContent calls *)
  Gemini_context_cache.clear_for_tests ();
  Eio_main.run (fun env ->
    try
      Eio.Switch.run (fun sw ->
        let gen_calls = ref 0 in
        let port = fresh_port () in
        let handler _conn req _body =
          let path = Cohttp.Request.uri req |> Uri.path in
          if String.ends_with ~suffix:"/cachedContents" path
          then (
            Eio.Time.sleep env#clock 0.18;
            Cohttp_eio.Server.respond_string
              ~status:`OK
              ~body:{|{"name":"cachedContents/slow-1","expireTime":"2099-01-01T00:00:00Z"}|}
              ())
          else (
            incr gen_calls;
            Cohttp_eio.Server.respond_string
              ~status:`OK
              ~body:{|{"candidates":[{"content":{"role":"model","parts":[{"text":"late"}]},"finishReason":"STOP"}]}|}
              ())
        in
        let socket =
          Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
        in
        let server = Cohttp_eio.Server.make ~callback:handler () in
        Eio.Fiber.fork ~sw (fun () ->
          Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
        let config =
          Provider_config.make
            ~kind:Provider_config.Gemini
            ~model_id:"fixture-gemini"
            ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
            ~api_key:"fixture-key"
            ~system_prompt:large_system
            ~explicit_context_cache_ttl_s:300
            ~model_capabilities_override:Capabilities.gemini_capabilities
            ()
        in
        let res =
          (Complete.complete
             ~net:env#net
             ~clock:env#clock
             ~body_timeout_s:0.06
             ~config
             ~messages
             ())
            .Llm_provider.Completion_outcome.result
        in
        (match res with
         | Error (Http_error.TimeoutError { phase = Http_error.Non_streaming_body; _ }) -> ()
         | _ -> fail "sync: expected Non_streaming_body TimeoutError when cache exhausts budget");
        check int "sync: generateContent skipped when body budget exhausted" 0 !gen_calls;
        (* Stream: first_event_timeout_s exhausted during /cachedContents -> First_token TimeoutError, 0 generateContent *)
        Gemini_context_cache.clear_for_tests ();
        let sres =
          (Complete.complete_stream
             ~net:env#net
             ~clock:env#clock
             ~first_event_timeout_s:0.06
             ~config
             ~messages
             ~on_event:(fun _ -> ())
             ())
            .Llm_provider.Completion_outcome.result
        in
        (match sres with
         | Error (Http_error.TimeoutError { phase = Http_error.First_token; _ }) -> ()
         | _ -> fail "stream: expected First_token TimeoutError when cache exhausts budget");
        check int "stream: streamGenerateContent skipped when first_event budget exhausted"
          0 !gen_calls;
        Eio.Switch.fail sw Exit)
    with Exit -> ());
  (* Case B: Partial budget spent by /cachedContents (0.09s) leaves only 0.06s of 0.15s budget,
     so a 0.12s generateContent / streamGenerateContent MUST time out instead of getting a fresh 0.15s! *)
  List.iter
    (fun stream ->
       Gemini_context_cache.clear_for_tests ();
       Eio_main.run (fun env ->
         try
           Eio.Switch.run (fun sw ->
             let port = fresh_port () in
             let handler _conn req _body =
               let path = Cohttp.Request.uri req |> Uri.path in
               if String.ends_with ~suffix:"/cachedContents" path
               then (
                 Eio.Time.sleep env#clock 0.09;
                 Cohttp_eio.Server.respond_string
                   ~status:`OK
                   ~body:{|{"name":"cachedContents/partial-1","expireTime":"2099-01-01T00:00:00Z"}|}
                   ())
               else (
                 Eio.Time.sleep env#clock 0.12;
                 let resp_json =
                   {|{"candidates":[{"content":{"role":"model","parts":[{"text":"too-slow"}]},"finishReason":"STOP"}]}|}
                 in
                 let body = if stream then "data: " ^ resp_json ^ "\n\n" else resp_json in
                 Cohttp_eio.Server.respond_string ~status:`OK ~body ())
             in
             let socket =
               Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
                 (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
             in
             let server = Cohttp_eio.Server.make ~callback:handler () in
             Eio.Fiber.fork ~sw (fun () ->
               Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
             let config =
               Provider_config.make
                 ~kind:Provider_config.Gemini
                 ~model_id:"fixture-gemini"
                 ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1beta" port)
                 ~api_key:"fixture-key"
                 ~system_prompt:large_system
                 ~explicit_context_cache_ttl_s:300
                 ~model_capabilities_override:Capabilities.gemini_capabilities
                 ()
             in
             if stream
             then (
               let res =
                 (Complete.complete_stream
                    ~net:env#net
                    ~clock:env#clock
                    ~first_event_timeout_s:0.15
                    ~config
                    ~messages
                    ~on_event:(fun _ -> ())
                    ())
                   .Llm_provider.Completion_outcome.result
               in
               match res with
               | Error (Http_error.TimeoutError { phase = Http_error.First_token; _ }) -> ()
               | _ -> fail "stream: expected First_token TimeoutError from deducted budget")
             else (
               let res =
                 (Complete.complete
                    ~net:env#net
                    ~clock:env#clock
                    ~body_timeout_s:0.15
                    ~config
                    ~messages
                    ())
                   .Llm_provider.Completion_outcome.result
               in
               match res with
               | Error (Http_error.TimeoutError { phase = Http_error.Non_streaming_body; _ }) -> ()
               | _ -> fail "sync: expected Non_streaming_body TimeoutError from deducted budget");
             Eio.Switch.fail sw Exit)
         with Exit -> ()))
    [ false; true ];
  Gemini_context_cache.clear_for_tests ()
;;

let suites =
  [ ( "Gemini usage total observation"
    , [ test_case "sync and stream carry the same verdict" `Quick
            test_gemini_total_token_mismatch_same_on_both_paths
      ; test_case "one response keeps the first disagreement" `Quick
            test_gemini_total_token_mismatch_keeps_the_first_verdict
      ; test_case
            "explicit cachedContents create/reuse/404-fallback + toolUsePromptTokenCount"
            `Quick
            test_gemini_explicit_cache_lifecycle_and_tool_use_prompt_tokens
      ; test_case
            "explicit cachedContents single auth resolve and bearer rotation stability"
            `Quick
            test_gemini_single_auth_resolve_and_bearer_rotation
      ; test_case
            "refreshable credential 401 invalidates and recovers once"
            `Quick
            test_gemini_401_invalidates_and_recovers_once
      ; test_case
            "stream non-cached 401 budget deduction, body_timeout_s knob label, and invalid \
             deadline preflight"
            `Quick
            test_stream_non_cached_401_budget_and_knob_labels
      ; test_case
            "explicit cachedContents single-flight coalescing and leader cancellation"
            `Quick
            test_gemini_context_cache_single_flight_and_cancellation
      ; test_case
            "explicit cachedContents negative 4xx cache vs transient retry"
            `Quick
            test_gemini_context_cache_negative_4xx_and_transient_retry
      ; test_case
            "explicit cachedContents timeout budget deduction (sync and stream)"
            `Quick
            test_gemini_explicit_cache_timeout_budget_deduction
      ] )
  ]
