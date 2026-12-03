(** Tests for Llm_provider.Cache — fingerprinting, serialization roundtrip,
    and cache backend interface contract. Covers the 80 uncovered bisect points. *)

module Cache = Llm_provider.Cache
module PC = Llm_provider.Provider_config
module Types = Llm_provider.Types
module Api_common = Llm_provider.Api_common
open Llm_provider.Types

(* ── Helpers ─────────────────────────────────────────────── *)

let make_config ?(model_id = "test-model") () =
  PC.make ~kind:Anthropic ~model_id ~base_url:"http://localhost" ()
;;

let simple_response ?(id = "resp-1") ?(model = "test-model") content =
  let source =
    match Llm_provider.Reasoning_dialect.reasoning_source_for_provider_config
        (make_config ~model_id:model ()) with
    | Ok source -> source
    | Error detail -> Alcotest.fail detail in
  { id; model; unreadable_tool_uses = []; stop_reason = EndTurn; content; usage = None
  ; telemetry = Some { default_inference_telemetry with reasoning_source = Some source } }
;;

let response_with_usage ?(id = "resp-u") ?(model = "test-model") content =
  { id
  ; model
  ; unreadable_tool_uses = []
  ; stop_reason = EndTurn
  ; content
  ; usage =
      Some
        { input_tokens = 100
        ; output_tokens = 50
        ; cache_creation_input_tokens = 20
        ; cache_read_input_tokens = 10
        ; cost_usd = None
        }
  ; telemetry = None
  }
;;

(* ── request_fingerprint ─────────────────────────────────── *)

let test_fingerprint_deterministic () =
  let config = make_config () in
  let msgs = [ user_msg "hello" ] in
  let k1 = Cache.request_fingerprint ~config ~messages:msgs () in
  let k2 = Cache.request_fingerprint ~config ~messages:msgs () in
  Alcotest.(check string) "same inputs = same key" k1 k2
;;

let test_fingerprint_different_messages () =
  let config = make_config () in
  let k1 = Cache.request_fingerprint ~config ~messages:[ user_msg "hello" ] () in
  let k2 = Cache.request_fingerprint ~config ~messages:[ user_msg "world" ] () in
  Alcotest.(check bool) "different messages = different key" true (k1 <> k2)
;;

(* The key decides whether a stored response may answer a later request, so a
   field that changes the request must change the key. These four are the ones
   #27906 reproduced against; the exhaustive destructuring in [cache.ml] is
   what keeps a fifth from being forgotten. *)
let test_fingerprint_separates_request_shaping_fields () =
  let msgs = [ user_msg "same" ] in
  let key config = Cache.request_fingerprint ~config ~messages:msgs () in
  let base = make_config () in
  let differs label other =
    Alcotest.(check bool) label true (key base <> key other)
  in
  differs
    "max_tokens changes the key"
    { base with PC.max_tokens = Some 4096 };
  differs
    "temperature changes the key"
    { base with PC.temperature = Some 0.9 };
  differs
    "system_prompt changes the key"
    { base with PC.system_prompt = Some "you are terse" };
  differs
    "response_format changes the key"
    { base with PC.response_format = JsonMode };
  differs
    "provider_only changes the key"
    { base with PC.provider_only = [ "alibaba/us-east-1" ] };
  differs
    "provider_ignore changes the key"
    { base with PC.provider_ignore = [ "amazon-bedrock" ] }
;;

let test_response_cache_key_respects_credentials_with_shared_admission () =
  let account = match PC.Admission_account.of_string "capacity" with
    | Ok account -> account
    | Error detail -> Alcotest.fail detail
  in
  let original = { (make_config ()) with
    api_key = Llm_provider.Secret.of_string "first-test-credential";
    max_concurrent_requests = Some 1 } in
  let named = { original with admission_account = Some account } in
  let rotated = { named with api_key = Llm_provider.Secret.of_string "second-test-credential" } in
  let key config =
    Cache.http_request_fingerprint ~config ~messages:[ user_msg "hello" ]
      ~http_codec:(Llm_provider.Provider_http_codec.of_config config) ~body:"{}" ()
  in
  Alcotest.(check string) "the same request keeps its key when assigned a queue"
    (key original) (key named);
  Alcotest.(check bool) "distinct credentials sharing capacity have distinct response keys"
    false (String.equal (key named) (key rotated))
;;

let test_response_cache_scope_vector () =
  let secret = Llm_provider.Secret.of_string "cache-scope-fixture" in
  let request = Agent_core_sha256.digest_string "canonical request fixture" in
  match Llm_provider.Secret.identity secret with
  | None -> Alcotest.fail "expected a credential identity"
  | Some identity ->
    let scoped = Llm_provider.Secret.scope_response_cache_digest identity request in
    Alcotest.(check string) "full credential and request digest"
      "92518325b4475297e66027b3627733e20aaefb5238cbbc338b195296591fa1e4" (Agent_core_sha256.to_hex scoped)
;;

let test_cache_binds_the_full_credential_to_the_request () =
  let base = make_config () in
  let key config = Cache.request_fingerprint ~config ~messages:[ user_msg "hello" ] () in
  let credential = Llm_provider.Secret.of_string "cache-identity-fixture" in
  match Agent_core_sha256.consistent_of_hex_opt (key base), Llm_provider.Secret.identity credential with
  | Some request, Some identity ->
    let expected = Llm_provider.Secret.scope_response_cache_digest identity request in
    Alcotest.(check string) "request fingerprint binds the full credential"
      (Agent_core_sha256.to_hex expected) (key { base with api_key = credential })
  | _ -> Alcotest.fail "expected a request digest and a non-empty fixture credential"
;;

let test_fingerprint_system_prompt_cache_prefix_normalization () =
  let msgs = [ user_msg "same" ] in
  let key config = Cache.request_fingerprint ~config ~messages:msgs () in
  let anthropic_base =
    PC.make
      ~kind:Anthropic
      ~model_id:"claude-sonnet-4-6"
      ~base_url:"http://localhost"
      ~system_prompt:"stable prefix\ndynamic tail"
      ~cache_system_prompt:true
      ()
  in
  let anthropic_split =
    { anthropic_base with PC.system_prompt_cache_prefix = Some "stable prefix" }
  in
  Alcotest.(check bool)
    "effective Anthropic prefix split changes the key"
    true
    (key anthropic_base <> key anthropic_split);
  let anthropic_non_prefix =
    { anthropic_base with PC.system_prompt_cache_prefix = Some "unrelated prefix" }
  in
  Alcotest.(check string)
    "non-matching prefix hint is ignored in key"
    (key anthropic_base)
    (key anthropic_non_prefix);
  let anthropic_full_equal =
    { anthropic_base with
      PC.system_prompt_cache_prefix = Some "stable prefix\ndynamic tail"
    }
  in
  Alcotest.(check string)
    "prefix equal to full system prompt is ignored in key"
    (key anthropic_base)
    (key anthropic_full_equal);
  let anthropic_no_cache =
    { anthropic_base with PC.cache_system_prompt = false }
  in
  let anthropic_no_cache_with_hint =
    { anthropic_no_cache with PC.system_prompt_cache_prefix = Some "stable prefix" }
  in
  Alcotest.(check string)
    "disabled system caching ignores prefix hint in key"
    (key anthropic_no_cache)
    (key anthropic_no_cache_with_hint);
  let openai_base =
    PC.make
      ~kind:OpenAI_compat
      ~model_id:"gpt-5"
      ~base_url:"http://localhost"
      ~system_prompt:"stable prefix\ndynamic tail"
      ~cache_system_prompt:true
      ()
  in
  let openai_with_hint =
    { openai_base with PC.system_prompt_cache_prefix = Some "stable prefix" }
  in
  Alcotest.(check string)
    "non-Anthropic kind ignores prefix hint in key"
    (key openai_base)
    (key openai_with_hint)
;;

let test_fingerprint_different_models () =
  let c1 = make_config ~model_id:"model-a" () in
  let c2 = make_config ~model_id:"model-b" () in
  let msgs = [ user_msg "same" ] in
  let k1 = Cache.request_fingerprint ~config:c1 ~messages:msgs () in
  let k2 = Cache.request_fingerprint ~config:c2 ~messages:msgs () in
  Alcotest.(check bool) "different models = different key" true (k1 <> k2)
;;

let test_fingerprint_with_tools () =
  let config = make_config () in
  let msgs = [ user_msg "hi" ] in
  let tool = `Assoc [ "name", `String "calc" ] in
  let k1 = Cache.request_fingerprint ~config ~messages:msgs () in
  let k2 = Cache.request_fingerprint ~config ~messages:msgs ~tools:[ tool ] () in
  Alcotest.(check bool) "tools change key" true (k1 <> k2)
;;

let test_fingerprint_empty_tools_vs_none () =
  let config = make_config () in
  let msgs = [ user_msg "hi" ] in
  let k1 = Cache.request_fingerprint ~config ~messages:msgs () in
  let k2 = Cache.request_fingerprint ~config ~messages:msgs ~tools:[] () in
  Alcotest.(check string) "empty tools = no tools (default)" k1 k2
;;

let test_fingerprint_multiple_messages () =
  let config = make_config () in
  let msgs = [ user_msg "hello"; assistant_msg "hi"; user_msg "how?" ] in
  let k = Cache.request_fingerprint ~config ~messages:msgs () in
  Alcotest.(check bool) "key is hex string" true (String.length k > 0)
;;

let test_fingerprint_hex_format () =
  let config = make_config () in
  let k = Cache.request_fingerprint ~config ~messages:[ user_msg "x" ] () in
  match Agent_core_sha256.consistent_of_hex_opt k with
  | Some digest -> Alcotest.(check string) "canonical SHA-256 key" k (Agent_core_sha256.to_hex digest)
  | None -> Alcotest.fail "expected a SHA-256 cache key"
;;

let test_fingerprint_message_roles () =
  let config = make_config () in
  let k1 = Cache.request_fingerprint ~config ~messages:[ user_msg "hi" ] () in
  let k2 = Cache.request_fingerprint ~config ~messages:[ assistant_msg "hi" ] () in
  Alcotest.(check bool) "different roles = different key" true (k1 <> k2)
;;

let test_fingerprint_tool_use_blocks () =
  let config = make_config () in
  let msg name =
    { origin = Llm_provider.Types.Conversation;  role = Assistant
    ; content = [ ToolUse { id = "call_1"; name; input = `Assoc [ "q", `String "x" ] } ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  let k1 = Cache.request_fingerprint ~config ~messages:[ msg "search" ] () in
  let k2 = Cache.request_fingerprint ~config ~messages:[ msg "lookup" ] () in
  Alcotest.(check bool) "tool_use changes key" true (k1 <> k2)
;;

let test_fingerprint_redacted_thinking_blocks () =
  let config = make_config () in
  let msg data =
    { origin = Llm_provider.Types.Conversation;  role = Assistant
    ; content = [ RedactedThinking data; Text "visible" ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  let k1 = Cache.request_fingerprint ~config ~messages:[ msg "encrypted-a" ] () in
  let k2 = Cache.request_fingerprint ~config ~messages:[ msg "encrypted-b" ] () in
  Alcotest.(check bool) "redacted_thinking changes key" true (k1 <> k2)
;;

(* ── response_to_json / response_of_json roundtrip ───────── *)

let test_roundtrip_text () =
  let resp = simple_response [ Text "hello world" ] in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    Alcotest.(check string) "id" resp.id r.id;
    Alcotest.(check string) "model" resp.model r.model;
    (match r.content with
     | [ Text s ] -> Alcotest.(check string) "text" "hello world" s
     | _ -> Alcotest.fail "expected single Text block")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_thinking () =
  let resp =
    simple_response
      [ Thinking { signature = None; content = "let me think..." }; Text "answer" ]
  in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    Alcotest.(check int) "2 blocks" 2 (List.length r.content);
    (match List.hd r.content with
     | Thinking { content; _ } ->
       Alcotest.(check string) "thinking" "let me think..." content
     | _ -> Alcotest.fail "expected Thinking block")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_tool_use () =
  let resp =
    { (simple_response
         [ ToolUse
             { id = "tu_1"; name = "search"; input = `Assoc [ "q", `String "test" ] }
         ])
      with
      stop_reason = StopToolUse
    }
  in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.content with
     | [ ToolUse { id; name; input } ] ->
       Alcotest.(check string) "id" "tu_1" id;
       Alcotest.(check string) "name" "search" name;
       Alcotest.(check string) "input" {|{"q":"test"}|} (Yojson.Safe.to_string input)
     | _ -> Alcotest.fail "expected single ToolUse block")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_tool_result () =
  let resp =
    simple_response
      [ ToolResult
          { tool_use_id = "tu_1"
          ; content = "result data"
          ; outcome = Tool_succeeded
          ; json = None
          ; content_blocks = None
          }
      ]
  in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.content with
     | [ ToolResult { tool_use_id; content; outcome; _ } ] ->
       Alcotest.(check string) "tool_use_id" "tu_1" tool_use_id;
       Alcotest.(check string) "content" "result data" content;
       Alcotest.(check bool) "not error" false (tool_result_outcome_is_error outcome)
     | _ -> Alcotest.fail "expected single ToolResult block")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_tool_result_error () =
  let resp =
    simple_response
      [ ToolResult
          { tool_use_id = "tu_2"
          ; content = "failed"
          ; outcome =
              Tool_failed { failure_kind = Reported_tool_error; error_class = None }
          ; json = None
          ; content_blocks = None
          }
      ]
  in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.content with
     | [ ToolResult { outcome; _ } ] ->
       Alcotest.(check bool) "is error" true (tool_result_outcome_is_error outcome)
     | _ -> Alcotest.fail "expected ToolResult block")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_tool_result_content_blocks () =
  let blocks =
    [ Text "preview"
    ; Image { media_type = "image/png"; source = Base64 "abc" }
    ; Thinking { content = "tool data"; signature = Some "tool-signature" }
    ]
  in
  let resp =
    simple_response
      [ ToolResult
          { tool_use_id = "tu_blocks"
          ; content = "preview\ntool data"
          ; outcome = Tool_succeeded
          ; json = None
          ; content_blocks = Some blocks
          }
      ]
  in
  let resp = { resp with telemetry = None } in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.content with
     | [ ToolResult { tool_use_id; content; content_blocks = Some restored; _ } ] ->
       Alcotest.(check string) "tool_use_id" "tu_blocks" tool_use_id;
       Alcotest.(check string) "content from textual blocks" "preview\ntool data" content;
       Alcotest.(check bool) "all nested tool data and signatures are preserved" true
         (restored = blocks)
     | [ ToolResult { content_blocks = None; _ } ] ->
       Alcotest.fail "expected structured content_blocks to survive cache roundtrip"
     | _ -> Alcotest.fail "expected ToolResult block")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_with_usage () =
  let resp = response_with_usage [ Text "hi" ] in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.usage with
     | Some u ->
       Alcotest.(check int) "input_tokens" 100 u.input_tokens;
       Alcotest.(check int) "output_tokens" 50 u.output_tokens;
       Alcotest.(check int) "cache_creation" 20 u.cache_creation_input_tokens;
       Alcotest.(check int) "cache_read" 10 u.cache_read_input_tokens
     | None -> Alcotest.fail "expected usage")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_with_usage_cost () =
  let resp =
    { id = "resp-cost"
    ; model = "claude-sonnet-5"
    ; unreadable_tool_uses = []
    ; stop_reason = EndTurn
    ; content = [ Text "hi" ]
    ; usage =
        Some
          { input_tokens = 100
          ; output_tokens = 50
          ; cache_creation_input_tokens = 20
          ; cache_read_input_tokens = 10
          ; cost_usd = Some 0.1234
          }
    ; telemetry = None
    }
  in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some { usage = Some u; _ } ->
    Alcotest.(check (option (float 0.0001))) "cost roundtrip" (Some 0.1234) u.cost_usd
  | _ -> Alcotest.fail "expected usage with cost"
;;

let test_roundtrip_no_usage () =
  let resp = simple_response [ Text "no usage" ] in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r -> Alcotest.(check bool) "no usage" true (Option.is_none r.usage)
  | None -> Alcotest.fail "roundtrip failed"
;;

(* ── stop_reason roundtrip ───────────────────────────────── *)

let test_roundtrip_stop_end_turn () =
  let resp = { (simple_response [ Text "done" ]) with stop_reason = EndTurn } in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.stop_reason with
     | EndTurn -> ()
     | _ -> Alcotest.fail "expected EndTurn")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_stop_tool_use () =
  let resp = { (simple_response [ Text "tool" ]) with stop_reason = StopToolUse } in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.stop_reason with
     | StopToolUse -> ()
     | _ -> Alcotest.fail "expected StopToolUse")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_stop_max_tokens () =
  let resp = { (simple_response [ Text "max" ]) with stop_reason = MaxTokens } in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.stop_reason with
     | MaxTokens -> ()
     | _ -> Alcotest.fail "expected MaxTokens")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_stop_sequence () =
  let resp = { (simple_response [ Text "seq" ]) with stop_reason = StopSequence } in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.stop_reason with
     | StopSequence -> ()
     | _ -> Alcotest.fail "expected StopSequence")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_stop_unknown () =
  let resp = { (simple_response [ Text "?" ]) with stop_reason = Unknown "custom" } in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.stop_reason with
     | Unknown s -> Alcotest.(check string) "reason" "custom" s
     | _ -> Alcotest.fail "expected Unknown")
  | None -> Alcotest.fail "roundtrip failed"
;;

(* ── content_block edge cases (via roundtrip) ────────────── *)

let test_roundtrip_redacted_thinking () =
  let resp = simple_response [ RedactedThinking "secret" ] in
  let json = Cache.response_to_json resp in
  let open Yojson.Safe.Util in
  (match json |> member "content" |> to_list with
   | [ block ] ->
     Alcotest.(check string)
       "type"
       "redacted_thinking"
       (block |> member "type" |> to_string);
     Alcotest.(check string) "data" "secret" (block |> member "data" |> to_string)
   | _ -> Alcotest.fail "expected serialized redacted_thinking block");
  match Cache.response_of_json json with
  | Some r ->
    (match r.content with
     | [ RedactedThinking data ] -> Alcotest.(check string) "redacted data" "secret" data
     | _ -> Alcotest.fail "expected redacted_thinking roundtrip")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_binary_block () =
  let resp =
    simple_response
      [ Image { media_type = "image/png"; source = Base64 "base64data" } ]
  in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.content with
     | [ Image { media_type = "image/png"; source = Base64 "base64data" } ]
       -> ()
     | _ -> Alcotest.fail "expected image block to roundtrip")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_mixed_content () =
  let resp =
    simple_response
      [ Thinking { signature = None; content = "hmm" }
      ; Text "answer"
      ; ToolUse { id = "tu_1"; name = "calc"; input = `Int 42 }
      ]
  in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r -> Alcotest.(check int) "3 blocks preserved" 3 (List.length r.content)
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_document_block () =
  let resp =
    simple_response
      [ Document
          { media_type = "application/pdf"; source = Base64 "pdf-data" }
      ]
  in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.content with
     | [ Document
           { media_type = "application/pdf"; source = Base64 "pdf-data" }
       ] -> ()
     | _ -> Alcotest.fail "expected document block to roundtrip")
  | None -> Alcotest.fail "roundtrip failed"
;;

let test_roundtrip_audio_block () =
  let resp =
    simple_response
      [ Audio { media_type = "audio/mp3"; source = Base64 "audio-data" } ]
  in
  let json = Cache.response_to_json resp in
  match Cache.response_of_json json with
  | Some r ->
    (match r.content with
     | [ Audio { media_type = "audio/mp3"; source = Base64 "audio-data" } ]
       -> ()
     | _ -> Alcotest.fail "expected audio block to roundtrip")
  | None -> Alcotest.fail "roundtrip failed"
;;

(* ── response_of_json: malformed / incompatible ──────────── *)

let test_of_json_wrong_version () =
  let json =
    `Assoc
      [ "v", `String "99"
      ; "id", `String "x"
      ; "model", `String "m"
      ; "stop_reason", `String "end_turn"
      ; "content", `List []
      ; "usage", `Null
      ]
  in
  Alcotest.(check bool)
    "wrong version = None"
    true
    (Option.is_none (Cache.response_of_json json))
;;

let test_of_json_missing_fields () =
  let json = `Assoc [ "v", `String "1" ] in
  Alcotest.(check bool)
    "missing fields = None"
    true
    (Option.is_none (Cache.response_of_json json))
;;

let test_of_json_garbage () =
  Alcotest.(check bool)
    "garbage = None"
    true
    (Option.is_none (Cache.response_of_json (`String "not json")))
;;

let test_of_json_null () =
  Alcotest.(check bool) "null = None" true (Option.is_none (Cache.response_of_json `Null))
;;

let test_of_json_rejects_corrupt_provenance () =
  let valid = Cache.response_to_json (simple_response [Text "visible"]) in
  let fields = Yojson.Safe.Util.to_assoc valid in
  let replace key value = `Assoc ((key, value) :: List.remove_assoc key fields) in
  Alcotest.(check bool) "plain text needs no reasoning source" true
    (Option.is_some (Cache.response_of_json (replace "telemetry" `Null)));
  let reasoning = Cache.response_to_json
      (simple_response [Thinking {content = "private"; signature = Some "signed"}])
      |> Yojson.Safe.Util.to_assoc in
  let with_reasoning_telemetry telemetry =
    `Assoc (("telemetry", telemetry) :: List.remove_assoc "telemetry" reasoning) in
  let cases =
    [ "missing telemetry", `Assoc (List.remove_assoc "telemetry" fields)
    ; "invalid telemetry", replace "telemetry" (`String "not telemetry")
    ; "invalid reasoning source", replace "telemetry"
        (Types.inference_telemetry_to_yojson Types.default_inference_telemetry
         |> Yojson.Safe.Util.to_assoc
         |> fun fields -> `Assoc (("reasoning_source", `Assoc []) :: List.remove_assoc "reasoning_source" fields))
    ; "mixed malformed thinking", replace "content"
        (`List [Api_common.content_block_to_json (Text "visible");
                `Assoc ["type", `String "thinking"; "thinking", `Int 42]])
    ; "reasoning without telemetry", with_reasoning_telemetry `Null
    ; "reasoning without source", with_reasoning_telemetry
        (Types.inference_telemetry_to_yojson Types.default_inference_telemetry)
    ] in
  List.iter (fun (label, json) ->
    Alcotest.(check bool) (label ^ " is a cache miss") true
      (Option.is_none (Cache.response_of_json json))) cases
;;

(* ── Cache backend interface (t) ─────────────────────────── *)

let test_cache_hit () =
  let store = Hashtbl.create 16 in
  let cache : Cache.t =
    { get = (fun ~key -> Hashtbl.find_opt store key)
    ; set = (fun ~key ~ttl_sec:_ value -> Hashtbl.replace store key value)
    }
  in
  let resp = simple_response [ Text "cached" ] in
  let json = Cache.response_to_json resp in
  cache.set ~key:"k1" ~ttl_sec:60 json;
  match cache.get ~key:"k1" with
  | Some j ->
    (match Cache.response_of_json j with
     | Some r ->
       (match r.content with
        | [ Text s ] -> Alcotest.(check string) "cached text" "cached" s
        | _ -> Alcotest.fail "wrong content")
     | None -> Alcotest.fail "deserialization failed")
  | None -> Alcotest.fail "cache miss"
;;

let test_cache_miss () =
  let cache : Cache.t =
    { get = (fun ~key:_ -> None); set = (fun ~key:_ ~ttl_sec:_ _value -> ()) }
  in
  Alcotest.(check bool) "miss" true (Option.is_none (cache.get ~key:"nonexistent"))
;;

let test_cache_overwrite () =
  let store = Hashtbl.create 16 in
  let cache : Cache.t =
    { get = (fun ~key -> Hashtbl.find_opt store key)
    ; set = (fun ~key ~ttl_sec:_ value -> Hashtbl.replace store key value)
    }
  in
  let r1 = simple_response [ Text "first" ] in
  let r2 = simple_response [ Text "second" ] in
  cache.set ~key:"k" ~ttl_sec:60 (Cache.response_to_json r1);
  cache.set ~key:"k" ~ttl_sec:60 (Cache.response_to_json r2);
  match cache.get ~key:"k" with
  | Some j ->
    (match Cache.response_of_json j with
     | Some r ->
       (match r.content with
        | [ Text s ] -> Alcotest.(check string) "overwritten" "second" s
        | _ -> Alcotest.fail "wrong content")
     | None -> Alcotest.fail "deserialization failed")
  | None -> Alcotest.fail "cache miss"
;;

(* ── Full integration: fingerprint + store + retrieve ───── *)

let test_full_cache_flow () =
  let store = Hashtbl.create 16 in
  let cache : Cache.t =
    { get = (fun ~key -> Hashtbl.find_opt store key)
    ; set = (fun ~key ~ttl_sec:_ value -> Hashtbl.replace store key value)
    }
  in
  let config = make_config () in
  let msgs = [ user_msg "what is 2+2?" ] in
  let key = Cache.request_fingerprint ~config ~messages:msgs () in
  (* Miss *)
  Alcotest.(check bool) "initial miss" true (Option.is_none (cache.get ~key));
  (* Store *)
  let resp = simple_response [ Text "4" ] in
  cache.set ~key ~ttl_sec:300 (Cache.response_to_json resp);
  (* Hit *)
  match cache.get ~key with
  | Some j ->
    (match Cache.response_of_json j with
     | Some r ->
       (match r.content with
        | [ Text s ] -> Alcotest.(check string) "answer" "4" s
        | _ -> Alcotest.fail "wrong content")
     | None -> Alcotest.fail "deserialization failed")
  | None -> Alcotest.fail "expected cache hit"
;;

(* ── Runner ──────────────────────────────────────────────── *)

let () =
  Alcotest.run
    "llm_cache"
    [ ( "fingerprint"
      , [ Alcotest.test_case "deterministic" `Quick test_fingerprint_deterministic
        ; Alcotest.test_case
            "different messages"
            `Quick
            test_fingerprint_different_messages
        ; Alcotest.test_case "different models" `Quick test_fingerprint_different_models
        ; Alcotest.test_case "request-shaping fields separate keys" `Quick
            test_fingerprint_separates_request_shaping_fields
        ; Alcotest.test_case "shared admission keeps credential-specific response keys" `Quick
            test_response_cache_key_respects_credentials_with_shared_admission
        ; Alcotest.test_case "credential scope SHA-256 vector" `Quick test_response_cache_scope_vector
        ; Alcotest.test_case "the request digest binds the full credential" `Quick
            test_cache_binds_the_full_credential_to_the_request
        ; Alcotest.test_case "system_prompt_cache_prefix normalization" `Quick
            test_fingerprint_system_prompt_cache_prefix_normalization
        ; Alcotest.test_case "with tools" `Quick test_fingerprint_with_tools
        ; Alcotest.test_case
            "empty tools vs none"
            `Quick
            test_fingerprint_empty_tools_vs_none
        ; Alcotest.test_case "multiple messages" `Quick test_fingerprint_multiple_messages
        ; Alcotest.test_case "hex format" `Quick test_fingerprint_hex_format
        ; Alcotest.test_case "message roles" `Quick test_fingerprint_message_roles
        ; Alcotest.test_case "tool_use blocks" `Quick test_fingerprint_tool_use_blocks
        ; Alcotest.test_case
            "redacted_thinking blocks"
            `Quick
            test_fingerprint_redacted_thinking_blocks
        ] )
    ; ( "roundtrip_content"
      , [ Alcotest.test_case "text" `Quick test_roundtrip_text
        ; Alcotest.test_case "thinking" `Quick test_roundtrip_thinking
        ; Alcotest.test_case "tool_use" `Quick test_roundtrip_tool_use
        ; Alcotest.test_case "tool_result" `Quick test_roundtrip_tool_result
        ; Alcotest.test_case "tool_result error" `Quick test_roundtrip_tool_result_error
        ; Alcotest.test_case
            "tool_result content_blocks"
            `Quick
            test_roundtrip_tool_result_content_blocks
        ; Alcotest.test_case "redacted_thinking" `Quick test_roundtrip_redacted_thinking
        ; Alcotest.test_case "binary image" `Quick test_roundtrip_binary_block
        ; Alcotest.test_case "document" `Quick test_roundtrip_document_block
        ; Alcotest.test_case "audio" `Quick test_roundtrip_audio_block
        ; Alcotest.test_case "mixed content" `Quick test_roundtrip_mixed_content
        ] )
    ; ( "roundtrip_stop_reason"
      , [ Alcotest.test_case "end_turn" `Quick test_roundtrip_stop_end_turn
        ; Alcotest.test_case "tool_use" `Quick test_roundtrip_stop_tool_use
        ; Alcotest.test_case "max_tokens" `Quick test_roundtrip_stop_max_tokens
        ; Alcotest.test_case "stop_sequence" `Quick test_roundtrip_stop_sequence
        ; Alcotest.test_case "unknown" `Quick test_roundtrip_stop_unknown
        ] )
    ; ( "roundtrip_usage"
      , [ Alcotest.test_case "with usage" `Quick test_roundtrip_with_usage
        ; Alcotest.test_case "with usage cost" `Quick test_roundtrip_with_usage_cost
        ; Alcotest.test_case "no usage" `Quick test_roundtrip_no_usage
        ] )
    ; ( "deserialization_errors"
      , [ Alcotest.test_case "wrong version" `Quick test_of_json_wrong_version
        ; Alcotest.test_case "missing fields" `Quick test_of_json_missing_fields
        ; Alcotest.test_case "garbage" `Quick test_of_json_garbage
        ; Alcotest.test_case "null" `Quick test_of_json_null
        ; Alcotest.test_case "corrupt provenance is a miss" `Quick
            test_of_json_rejects_corrupt_provenance
        ] )
    ; ( "cache_backend"
      , [ Alcotest.test_case "hit" `Quick test_cache_hit
        ; Alcotest.test_case "miss" `Quick test_cache_miss
        ; Alcotest.test_case "overwrite" `Quick test_cache_overwrite
        ] )
    ; "integration", [ Alcotest.test_case "full cache flow" `Quick test_full_cache_flow ]
    ]
;;
