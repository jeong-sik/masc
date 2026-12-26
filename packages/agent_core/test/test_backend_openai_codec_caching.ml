open Llm_provider
open Types
open Test_backend_openai_codec_fixture

module Parse = Backend_openai_parse
module Responses = Backend_openai_responses

let test_cache_session_wire_emission_and_validation () =
  let messages = [ msg User [ Text "hello" ] ] in
  let chat_fields config =
    Backend_openai_request.build_request ~config ~messages ()
    |> Yojson.Safe.from_string
    |> Yojson.Safe.Util.to_assoc
  in
  let responses_fields config =
    Responses.build_request ~config ~messages ()
    |> Yojson.Safe.from_string
    |> Yojson.Safe.Util.to_assoc
  in
  (* OpenRouter emits top-level "session_id" and never "prompt_cache_key". *)
  let or_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openrouter"
      ~model_id:"anthropic/claude-opus-5"
      ~base_url:"https://openrouter.ai/api/v1"
      ~cache_session_key:"  keeper-trace-123  "
      ()
  in
  let or_body = chat_fields or_cfg in
  check_bool "openrouter emits trimmed session_id" true
    (List.assoc_opt "session_id" or_body = Some (`String "keeper-trace-123"));
  check_bool "openrouter omits prompt_cache_key" false
    (List.mem_assoc "prompt_cache_key" or_body);
  (* OpenAI Chat and Mistral emit "prompt_cache_key" and never "session_id". *)
  List.iter
    (fun (provider_id, model_id, base_url) ->
       let cfg =
         Provider_config.make
           ~kind:OpenAI_compat
           ~provider_id
           ~model_id
           ~base_url
           ~cache_session_key:"keeper-trace-456"
           ()
       in
       let body = chat_fields cfg in
       check_bool (provider_id ^ " emits prompt_cache_key") true
         (List.assoc_opt "prompt_cache_key" body = Some (`String "keeper-trace-456"));
       check_bool (provider_id ^ " omits session_id") false
         (List.mem_assoc "session_id" body))
    [ "openai", "gpt-5.5", "https://api.openai.com/v1"
    ; "mistral", "mistral-large-4", "https://api.mistral.ai/v1"
    ; "glm", "glm-5", "https://api.z.ai/api/paas/v4"
    ; "glm-coding", "glm-5.3-flash", "https://api.z.ai/api/coding/paas/v4"
    ];
  (* OpenAI Responses emits "prompt_cache_key". *)
  let resp_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai-responses"
      ~model_id:"gpt-5.6-sol"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~cache_session_key:"keeper-trace-resp"
      ()
  in
  let resp_body = responses_fields resp_cfg in
  check_bool "openai-responses emits prompt_cache_key" true
    (List.assoc_opt "prompt_cache_key" resp_body = Some (`String "keeper-trace-resp"));
  check_bool "openai-responses omits session_id" false
    (List.mem_assoc "session_id" resp_body);
  (* Providers with No_cache_session_wire and anonymous endpoints emit neither key. *)
  List.iter
    (fun (label, provider_id, kind) ->
       let cfg =
         Provider_config.make
           ~kind
           ?provider_id
           ~model_id:"m"
           ~base_url:"https://example.invalid"
           ~cache_session_key:"keeper-trace-unused"
           ()
       in
       let body = chat_fields cfg in
       check_bool (label ^ " omits session_id") false (List.mem_assoc "session_id" body);
       check_bool (label ^ " omits prompt_cache_key") false
         (List.mem_assoc "prompt_cache_key" body))
    [ "deepseek", Some "deepseek", Provider_config.OpenAI_compat
    ; "xai", Some "xai", Provider_config.OpenAI_compat
    ; "anonymous", None, Provider_config.OpenAI_compat
    ];
  (* Blank and >256-byte keys are omitted; exact 256-byte key is emitted. *)
  let key_256 = String.make 256 'k' in
  let key_257 = String.make 257 'k' in
  let or_256 = chat_fields { or_cfg with cache_session_key = Some key_256 } in
  check_bool "256-byte session_id emitted" true
    (List.assoc_opt "session_id" or_256 = Some (`String key_256));
  List.iter
    (fun (label, cache_session_key) ->
       let body = chat_fields { or_cfg with cache_session_key } in
       check_bool (label ^ " omits session_id") false (List.mem_assoc "session_id" body);
       let rbody = responses_fields { resp_cfg with cache_session_key } in
       check_bool (label ^ " omits prompt_cache_key") false
         (List.mem_assoc "prompt_cache_key" rbody))
    [ "none", None; "blank", Some "   \t "; "over-256", Some key_257 ]
;;

let test_responses_developer_carrier_and_explicit_cache_opt_out () =
  let messages = [ msg User [ Text "hello" ] ] in
  let responses_json config =
    Responses.build_request ~config ~messages () |> Yojson.Safe.from_string
  in
  let sol_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai-responses"
      ~model_id:"gpt-5.6-sol"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~system_prompt:"You are concise."
      ~cache_system_prompt:true
      ()
  in
  (* Declared GPT-5.6+ Responses row with no previous_response_id prepends a
     developer message at input[0], omits top-level instructions, and omits
     prompt_cache_options when cache_system_prompt = true. *)
  let warm = responses_json sol_cfg in
  let warm_fields = Yojson.Safe.Util.to_assoc warm in
  check_bool "developer carrier omits top-level instructions" false
    (List.mem_assoc "instructions" warm_fields);
  check_bool "cache_system_prompt=true omits prompt_cache_options" false
    (List.mem_assoc "prompt_cache_options" warm_fields);
  let warm_input = member "input" warm |> to_list in
  check_int "input has developer + user items" 2 (List.length warm_input);
  let dev_item = List.nth warm_input 0 in
  check_string "input[0] role is developer" "developer" (member "role" dev_item |> to_string);
  (match member "content" dev_item |> to_list with
   | [ part ] ->
     check_string "developer part type" "input_text" (member "type" part |> to_string);
     check_string "developer part text" "You are concise." (member "text" part |> to_string)
   | _ -> Alcotest.fail "expected single input_text part in developer item");
  check_string "input[1] role is user" "user"
    (List.nth warm_input 1 |> member "role" |> to_string);
  (* When previous_response_id is present, Responses falls back to top-level
     instructions and never prepends a developer message into input. *)
  let chained =
    responses_json { sol_cfg with previous_response_id = Some "resp_prev_9" }
  in
  check_string "previous_response_id keeps top-level instructions" "You are concise."
    (member "instructions" chained |> to_string);
  let chained_input = member "input" chained |> to_list in
  check_int "chained input keeps user item only" 1 (List.length chained_input);
  check_string "chained input[0] is user" "user"
    (List.nth chained_input 0 |> member "role" |> to_string);
  (* When cache_system_prompt = false on a row declaring
     supports_explicit_cache_opt_out, emit prompt_cache_options = {mode:"explicit"}. *)
  let one_shot = responses_json { sol_cfg with cache_system_prompt = false } in
  check_string "1-shot opt-out sets explicit mode" "explicit"
    (member "prompt_cache_options" one_shot |> member "mode" |> to_string);
  (* Blank system_prompt omits both developer item and instructions. *)
  let blank_sys = responses_json { sol_cfg with system_prompt = Some "   " } in
  check_bool "blank system prompt omits instructions" false
    (List.mem_assoc "instructions" (Yojson.Safe.Util.to_assoc blank_sys));
  check_int "blank system prompt adds no developer item" 1
    (member "input" blank_sys |> to_list |> List.length);
  (* Non-declared Responses model stays byte-identical: keeps top-level
     instructions and never emits prompt_cache_options. *)
  let legacy_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~system_prompt:"Legacy system."
      ~cache_system_prompt:false
      ()
  in
  let legacy = responses_json legacy_cfg in
  let legacy_fields = Yojson.Safe.Util.to_assoc legacy in
  check_string "non-declared Responses keeps instructions" "Legacy system."
    (member "instructions" legacy |> to_string);
  check_bool "non-declared Responses omits prompt_cache_options" false
    (List.mem_assoc "prompt_cache_options" legacy_fields);
  check_int "non-declared Responses input has user only" 1
    (member "input" legacy |> to_list |> List.length)
;;

let test_responses_pre_system_context_explicit_breakpoint () =
  let expected_bp = `Assoc [ "mode", `String "explicit" ] in
  let sys_ctx text : message =
    { origin = Types.System_context
    ; role = User
    ; content = [ Text text ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  let responses_json config messages =
    Responses.build_request ~config ~messages () |> Yojson.Safe.from_string
  in
  let gpt62_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai-responses"
      ~model_id:"gpt-6.2-sol"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~system_prompt:"Stable system instructions."
      ~cache_system_prompt:true
      ()
  in
  let rec count_breakpoints = function
    | `Assoc fields ->
      let self = if List.mem_assoc "prompt_cache_breakpoint" fields then 1 else 0 in
      List.fold_left (fun acc (_, v) -> acc + count_breakpoints v) self fields
    | `List items ->
      List.fold_left (fun acc v -> acc + count_breakpoints v) 0 items
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> 0
  in
  let check_explicit_mode label json =
    let pco = member "prompt_cache_options" json |> Yojson.Safe.Util.to_assoc in
    check_bool (label ^ " sets prompt_cache_options.mode=explicit") true
      (List.assoc_opt "mode" pco = Some (`String "explicit"));
    check_bool (label ^ " omits ttl on prompt_cache_options") false
      (List.mem_assoc "ttl" pco)
  in
  let check_no_explicit_mode label json =
    let fields = Yojson.Safe.Util.to_assoc json in
    check_bool (label ^ " omits prompt_cache_options") false
      (List.mem_assoc "prompt_cache_options" fields);
    check_int (label ^ " has 0 breakpoints") 0 (count_breakpoints json)
  in
  (* 1. Trailing System_context after User message marks the User input_text part. *)
  let after_user =
    responses_json gpt62_cfg [ msg User [ Text "turn input" ]; sys_ctx "ephemeral world state" ]
  in
  check_explicit_mode "after user" after_user;
  check_int "after user has exactly 1 breakpoint" 1 (count_breakpoints after_user);
  (match member "input" after_user |> to_list with
   | [ dev; usr; ext ] ->
     check_int "developer unmarked" 0 (count_breakpoints dev);
     check_int "trailing ext unmarked" 0 (count_breakpoints ext);
     (match member "content" usr |> to_list with
      | [ part ] ->
        check_bool "user input_text marked with explicit breakpoint" true
          (List.assoc_opt "prompt_cache_breakpoint" (Yojson.Safe.Util.to_assoc part)
           = Some expected_bp)
      | _ -> Alcotest.fail "expected single user content part")
   | _ -> Alcotest.fail "expected [developer; user; ext]");
  (* 2. Trailing System_context after string function_call_output converts output to [input_text]. *)
  let after_tool_str =
    responses_json
      gpt62_cfg
      [ msg User [ Text "run tool" ]
      ; msg Assistant [ ToolUse { id = "call_1"; name = "read"; input = `Assoc [] } ]
      ; msg
          Tool
          [ ToolResult
              { tool_use_id = "call_1"
              ; content = "tool text"
              ; outcome = Tool_succeeded
              ; json = None
              ; content_blocks = None
              }
          ]
      ; sys_ctx "ephemeral ext"
      ]
  in
  check_explicit_mode "after string tool result" after_tool_str;
  check_int "after string tool result has 1 breakpoint" 1 (count_breakpoints after_tool_str);
  (match member "input" after_tool_str |> to_list with
   | [ _dev; _usr; _call; tool_out; ext ] ->
     check_int "tool_out marked" 1 (count_breakpoints tool_out);
     check_int "ext unmarked" 0 (count_breakpoints ext);
     (match member "output" tool_out |> to_list with
      | [ part ] ->
        let pf = Yojson.Safe.Util.to_assoc part in
        check_bool "output converted to input_text" true
          (List.assoc_opt "type" pf = Some (`String "input_text"));
        check_bool "output text preserved" true
          (List.assoc_opt "text" pf = Some (`String "tool text"));
        check_bool "output carries explicit breakpoint" true
          (List.assoc_opt "prompt_cache_breakpoint" pf = Some expected_bp)
      | _ -> Alcotest.fail "expected single input_text part in function_call_output.output")
   | _ -> Alcotest.fail "expected 5 items for string tool result");
  (* 3. Trailing System_context after array function_call_output (with image) marks last eligible part. *)
  let img_block =
    Image
      { media_type = "image/png"
      ; source = Url "https://example.invalid/chart.png"
      }
  in
  let after_tool_arr =
    responses_json
      gpt62_cfg
      [ msg User [ Text "inspect" ]
      ; msg Assistant [ ToolUse { id = "call_2"; name = "view"; input = `Assoc [] } ]
      ; msg
          Tool
          [ ToolResult
              { tool_use_id = "call_2"
              ; content = ""
              ; outcome = Tool_succeeded
              ; json = None
              ; content_blocks = Some [ Text "caption"; img_block ]
              }
          ]
      ; sys_ctx "ephemeral ext"
      ]
  in
  check_explicit_mode "after array tool result" after_tool_arr;
  check_int "after array tool result has 1 breakpoint" 1 (count_breakpoints after_tool_arr);
  (match member "input" after_tool_arr |> to_list with
   | [ _dev; _usr; _call; tool_out; _ext ] ->
     (match member "output" tool_out |> to_list with
      | [ p1; p2 ] ->
        check_int "first tool output part unmarked" 0 (count_breakpoints p1);
        check_bool "last tool output image part marked" true
          (List.assoc_opt "prompt_cache_breakpoint" (Yojson.Safe.Util.to_assoc p2)
           = Some expected_bp)
      | _ -> Alcotest.fail "expected 2 parts in image tool output")
   | _ -> Alcotest.fail "expected 5 items for array tool result");
  (* 4. P0 output_text exclusion: Assistant before System_context walks backward to User (NEVER marks assistant output_text!). *)
  let after_assistant =
    responses_json
      gpt62_cfg
      [ msg User [ Text "earlier user" ]
      ; msg Assistant [ Text "assistant reply" ]
      ; sys_ctx "ephemeral ext"
      ]
  in
  check_explicit_mode "after assistant" after_assistant;
  check_int "after assistant has 1 breakpoint" 1 (count_breakpoints after_assistant);
  (match member "input" after_assistant |> to_list with
   | [ _dev; usr; asst; ext ] ->
     check_int "assistant output_text NEVER marked" 0 (count_breakpoints asst);
     check_int "preceding user marked" 1 (count_breakpoints usr);
     check_int "ext unmarked" 0 (count_breakpoints ext)
   | _ -> Alcotest.fail "expected [developer; user; assistant; ext]");
  (* 5. Developer-only prefix (System_context with no prior conversation) marks developer item. *)
  let dev_only = responses_json gpt62_cfg [ sys_ctx "ephemeral ext" ] in
  check_explicit_mode "developer-only prefix" dev_only;
  check_int "developer-only prefix has 1 breakpoint" 1 (count_breakpoints dev_only);
  (match member "input" dev_only |> to_list with
   | [ dev; ext ] ->
     check_int "developer marked" 1 (count_breakpoints dev);
     check_int "ext unmarked" 0 (count_breakpoints ext)
   | _ -> Alcotest.fail "expected [developer; ext]");
  (* 6. No eligible prefix item (no system_prompt, assistant only before ext) -> stays implicit (NEVER 0-bp explicit!). *)
  let no_eligible =
    responses_json
      { gpt62_cfg with system_prompt = None }
      [ msg Assistant [ Text "assistant only" ]; sys_ctx "ephemeral ext" ]
  in
  check_no_explicit_mode "no eligible prefix item stays implicit" no_eligible;
  (* 7. Mid-history System_context (not strictly trailing) -> stays implicit. *)
  let mid_history =
    responses_json
      gpt62_cfg
      [ sys_ctx "earlier ext"; msg User [ Text "user" ]; sys_ctx "trailing ext" ]
  in
  check_no_explicit_mode "mid-history System_context stays implicit" mid_history;
  (* 8. previous_response_id = Some _ -> stays implicit and keeps instructions. *)
  let with_prev =
    responses_json
      { gpt62_cfg with previous_response_id = Some "resp_prev_99" }
      [ msg User [ Text "follow up" ]; sys_ctx "ephemeral ext" ]
  in
  check_no_explicit_mode "previous_response_id stays implicit" with_prev;
  check_string "previous_response_id keeps instructions" "Stable system instructions."
    (member "instructions" with_prev |> to_string);
  (* 9. Pre-5.6 model (supports_explicit_cache_opt_out = false) -> untouched implicit mode. *)
  let legacy_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openai"
      ~model_id:"gpt-5.5"
      ~base_url:"https://api.openai.com"
      ~request_path:"/v1/responses"
      ~system_prompt:"Legacy system."
      ~cache_system_prompt:true
      ()
  in
  check_no_explicit_mode
    "pre-5.6 model stays implicit"
    (responses_json legacy_cfg [ msg User [ Text "hi" ]; sys_ctx "ext" ]);
  (* 10. cache_system_prompt = false (1-shot opt-out) still emits explicit mode with 0 breakpoints. *)
  let opt_out =
    responses_json
      { gpt62_cfg with cache_system_prompt = false }
      [ msg User [ Text "one-shot" ]; sys_ctx "ext" ]
  in
  check_explicit_mode "1-shot opt-out keeps explicit mode" opt_out;
  check_int "1-shot opt-out keeps 0 breakpoints" 0 (count_breakpoints opt_out)
;;

let test_openrouter_top_level_cache_control_and_1h_pricing () =
  let messages = [ msg User [ Text "hello" ] ] in
  let chat_json config =
    Backend_openai_request.build_request ~config ~messages () |> Yojson.Safe.from_string
  in
  let or_claude_cfg =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openrouter"
      ~model_id:"anthropic/claude-opus-5"
      ~base_url:"https://openrouter.ai/api/v1"
      ~cache_system_prompt:true
      ()
  in
  (* 5m default emits top-level {"type":"ephemeral"} with no "ttl". *)
  let body_5m = chat_json or_claude_cfg in
  let cc_5m = member "cache_control" body_5m in
  check_string "5m cache_control.type" "ephemeral" (member "type" cc_5m |> to_string);
  check_bool "5m cache_control omits ttl" false
    (List.mem_assoc "ttl" (Yojson.Safe.Util.to_assoc cc_5m));
  (* 1h extended TTL emits top-level {"type":"ephemeral","ttl":"1h"}. *)
  let or_claude_1h = { or_claude_cfg with cache_extended_ttl = true } in
  let body_1h = chat_json or_claude_1h in
  let cc_1h = member "cache_control" body_1h in
  check_string "1h cache_control.type" "ephemeral" (member "type" cc_1h |> to_string);
  check_string "1h cache_control.ttl" "1h" (member "ttl" cc_1h |> to_string);
  (* Pricing uses cache_write_multiplier (1.25x) for 5m and cache_write_1h_multiplier (2.0x) for 1h. *)
  let write_usage : Types.api_usage =
    { input_tokens = 1_000_000
    ; output_tokens = 0
    ; cache_creation_input_tokens = 1_000_000
    ; cache_read_input_tokens = 0
    ; cost_usd = None
    }
  in
  let priced_5m =
    Pricing.annotate_usage_cost
      ~source:(Provider_config.pricing_source or_claude_cfg)
      ~model_id:"anthropic/claude-opus-5"
      write_usage
  in
  let priced_1h =
    Pricing.annotate_usage_cost
      ~source:(Provider_config.pricing_source or_claude_1h)
      ~model_id:"anthropic/claude-opus-5"
      write_usage
  in
  Alcotest.(check (option (float 0.0001)))
    "5m OpenRouter Claude cache write uses 1.25x ($6.25/1M)"
    (Some 6.25)
    priced_5m.cost_usd;
  Alcotest.(check (option (float 0.0001)))
    "1h OpenRouter Claude cache write uses 2.0x ($10.0/1M)"
    (Some 10.0)
    priced_1h.cost_usd;
  (* cache_system_prompt = false omits cache_control even when cache_extended_ttl = true. *)
  let body_off =
    chat_json { or_claude_1h with cache_system_prompt = false }
    |> Yojson.Safe.Util.to_assoc
  in
  check_bool "cache_system_prompt=false omits cache_control" false
    (List.mem_assoc "cache_control" body_off);
  (* Non-Anthropic OpenRouter models and non-OpenRouter providers omit cache_control. *)
  List.iter
    (fun (label, kind, provider_id, model_id, base_url) ->
       let cfg =
         Provider_config.make
           ~kind
           ?provider_id
           ~model_id
           ~base_url
           ~cache_system_prompt:true
           ~cache_extended_ttl:true
           ()
       in
       let fields = chat_json cfg |> Yojson.Safe.Util.to_assoc in
       check_bool (label ^ " omits cache_control") false
         (List.mem_assoc "cache_control" fields))
    [ "openrouter gpt", Provider_config.OpenAI_compat, Some "openrouter", "openai/gpt-5.6-sol", "https://openrouter.ai/api/v1"
    ; "openrouter deepseek 1214", Provider_config.OpenAI_compat, Some "openrouter", "deepseek/deepseek-v4.1-flash-1214", "https://openrouter.ai/api/v1"
    ; "openrouter deepseek", Provider_config.OpenAI_compat, Some "openrouter", "deepseek/deepseek-v4.1-flash-1017", "https://openrouter.ai/api/v1"
    ; "openrouter gemini", Provider_config.OpenAI_compat, Some "openrouter", "google/gemini-3.8-flash", "https://openrouter.ai/api/v1"
    ; "direct openai", Provider_config.OpenAI_compat, Some "openai", "gpt-5.5", "https://api.openai.com/v1"
    ; "direct mistral", Provider_config.OpenAI_compat, Some "mistral", "mistral-large-4", "https://api.mistral.ai/v1"
    ; "anonymous compat", Provider_config.OpenAI_compat, None, "anthropic/claude-opus-5", "https://example.invalid/v1"
    ]
;;

let test_openrouter_provider_routing_filter_serialization () =
  let messages = [ msg User [ Text "hello" ] ] in
  let chat_json config =
    Backend_openai_request.build_request ~config ~messages () |> Yojson.Safe.from_string
  in
  let or_base =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openrouter"
      ~model_id:"qwen/qwen3.8-max-0902"
      ~base_url:"https://openrouter.ai/api/v1"
      ()
  in
  (* Empty lists omit "provider" entirely (never emit {} or []). *)
  let base_fields = chat_json or_base |> Yojson.Safe.Util.to_assoc in
  check_bool "empty provider filters omit provider field" false
    (List.mem_assoc "provider" base_fields);
  (* provider_only emits {"only": [...]} without "ignore", "order", or "sort". *)
  let only_body = chat_json { or_base with provider_only = [ "alibaba/us-east-1" ] } in
  let only_obj = member "provider" only_body |> Yojson.Safe.Util.to_assoc in
  check_bool "only present" true
    (List.assoc_opt "only" only_obj = Some (`List [ `String "alibaba/us-east-1" ]));
  List.iter
    (fun k -> check_bool ("only omits " ^ k) false (List.mem_assoc k only_obj))
    [ "ignore"; "order"; "sort" ];
  (* provider_ignore emits {"ignore": [...]} without "only". *)
  let ignore_body = chat_json { or_base with provider_ignore = [ "amazon-bedrock" ] } in
  let ignore_obj = member "provider" ignore_body |> Yojson.Safe.Util.to_assoc in
  check_bool "ignore present" true
    (List.assoc_opt "ignore" ignore_obj = Some (`List [ `String "amazon-bedrock" ]));
  check_bool "ignore omits only" false (List.mem_assoc "only" ignore_obj);
  (* Disjoint only + ignore emits both under "provider". *)
  let both_body =
    chat_json
      { or_base with
        provider_only = [ "alibaba/us-east-1"; "deepinfra" ]
      ; provider_ignore = [ "amazon-bedrock" ]
      }
  in
  let both_obj = member "provider" both_body |> Yojson.Safe.Util.to_assoc in
  check_bool "both carries only" true
    (List.assoc_opt "only" both_obj
     = Some (`List [ `String "alibaba/us-east-1"; `String "deepinfra" ]));
  check_bool "both carries ignore" true
    (List.assoc_opt "ignore" both_obj = Some (`List [ `String "amazon-bedrock" ]));
  (* Providers with supports_provider_routing_filter = false never emit "provider". *)
  List.iter
    (fun (label, kind, provider_id, model_id, base_url) ->
       let cfg =
         Provider_config.make
           ~kind
           ?provider_id
           ~model_id
           ~base_url
           ~provider_only:[ "alibaba/us-east-1" ]
           ~provider_ignore:[ "amazon-bedrock" ]
           ()
       in
       let fields = chat_json cfg |> Yojson.Safe.Util.to_assoc in
       check_bool (label ^ " omits provider filter") false (List.mem_assoc "provider" fields))
    [ "direct openai", Provider_config.OpenAI_compat, Some "openai", "gpt-5.5", "https://api.openai.com/v1"
    ; "direct mistral", Provider_config.OpenAI_compat, Some "mistral", "mistral-large-4", "https://api.mistral.ai/v1"
    ; "anonymous compat", Provider_config.OpenAI_compat, None, "qwen/qwen3.8-max-0902", "https://example.invalid/v1"
    ]
;;

let test_openrouter_pre_ext_breakpoints_and_gpt_explicit_opt_out () =
  let sys_ctx text =
    { (msg User [ Text text ]) with Types.origin = Types.System_context }
  in
  let chat_json ~config ~messages =
    Backend_openai_request.build_request ~config ~messages () |> Yojson.Safe.from_string
  in
  let msg_part_field field msg_json =
    match member "content" msg_json with
    | `List parts ->
      List.find_map
        (function
          | `Assoc kv -> List.assoc_opt field kv
          | _ -> None)
        parts
    | _ -> None
  in
  let or_claude =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openrouter"
      ~model_id:"anthropic/claude-opus-5"
      ~base_url:"https://openrouter.ai/api/v1"
      ~cache_system_prompt:true
      ()
  in
  (* Part A.1: Claude pre-ext on user message (5m) omits top-level cache_control. *)
  let claude_user =
    chat_json ~config:or_claude ~messages:[ msg User [ Text "hi" ]; sys_ctx "ephemeral" ]
  in
  check_bool "Claude pre-ext omits top-level cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc claude_user));
  let cu_msgs = member "messages" claude_user |> to_list in
  check_int "Claude pre-ext preserves message count" 2 (List.length cu_msgs);
  check_bool "Claude pre-ext marks user text part" true
    (msg_part_field "cache_control" (List.nth cu_msgs 0)
     = Some (`Assoc [ "type", `String "ephemeral" ]));
  check_bool "Claude trailing ext carries no cache_control" true
    (msg_part_field "cache_control" (List.nth cu_msgs 1) = None);
  (* Part A.2: Claude 1h TTL on pre-ext block breakpoint. *)
  let claude_1h =
    chat_json
      ~config:{ or_claude with cache_extended_ttl = true }
      ~messages:[ msg User [ Text "hi" ]; sys_ctx "ephemeral" ]
  in
  check_bool "Claude 1h pre-ext omits top-level cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc claude_1h));
  check_bool "Claude 1h pre-ext sets ttl=1h on block" true
    (msg_part_field "cache_control" (List.nth (member "messages" claude_1h |> to_list) 0)
     = Some (`Assoc [ "type", `String "ephemeral"; "ttl", `String "1h" ]));
  (* Part A.3: Claude pre-ext on tool role message. *)
  let tool_msgs =
    [ msg User [ Text "check" ]
    ; msg Assistant [ ToolUse { id = "call_1"; name = "ls"; input = `Assoc [] } ]
    ; msg Tool
        [ ToolResult
            { tool_use_id = "call_1"
            ; content = "file_a.ml"
            ; outcome = Tool_succeeded
            ; json = None
            ; content_blocks = None
            }
        ]
    ; sys_ctx "ephemeral"
    ]
  in
  let claude_tool = chat_json ~config:or_claude ~messages:tool_msgs in
  let ct_msgs = member "messages" claude_tool |> to_list in
  check_bool "Claude tool pre-ext omits top-level cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc claude_tool));
  check_string "tool message stays role=tool" "tool"
    (List.nth ct_msgs 2 |> member "role" |> to_string);
  check_bool "Claude tool pre-ext marks tool message" true
    (msg_part_field "cache_control" (List.nth ct_msgs 2)
     = Some (`Assoc [ "type", `String "ephemeral" ]));
  (* Part A.4: Claude pre-ext on non-blank assistant message. *)
  let claude_asst =
    chat_json
      ~config:or_claude
      ~messages:[ msg User [ Text "q" ]; msg Assistant [ Text "reply" ]; sys_ctx "ext" ]
  in
  let ca_msgs = member "messages" claude_asst |> to_list in
  check_bool "Claude marks non-blank assistant" true
    (msg_part_field "cache_control" (List.nth ca_msgs 1)
     = Some (`Assoc [ "type", `String "ephemeral" ]));
  (* Part A.5: Claude walks backward past content:null assistant, blank assistant,
     and image-only user to mark earlier non-blank user text. *)
  let claude_skip =
    chat_json
      ~config:or_claude
      ~messages:
        [ msg User [ Text "stable user" ]
        ; msg Assistant [ ToolUse { id = "call_2"; name = "noop"; input = `Assoc [] } ]
        ; msg Assistant [ Text "   " ]
        ; msg User [ Image { media_type = "image/png"; source = Types.Base64 "png" } ]
        ; sys_ctx "ext"
        ]
  in
  let cs_msgs = member "messages" claude_skip |> to_list in
  check_bool "Claude skip omits top-level cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc claude_skip));
  check_bool "Claude skip marks stable user message" true
    (msg_part_field "cache_control" (List.nth cs_msgs 0)
     = Some (`Assoc [ "type", `String "ephemeral" ]));
  (* Part A.6: Claude system-only prefix before trailing System_context. *)
  let claude_sys_only =
    chat_json
      ~config:{ or_claude with system_prompt = Some "System rules." }
      ~messages:[ sys_ctx "ext" ]
  in
  let cso_msgs = member "messages" claude_sys_only |> to_list in
  check_bool "Claude system-only pre-ext omits top-level cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc claude_sys_only));
  check_string "first message is system" "system"
    (List.nth cso_msgs 0 |> member "role" |> to_string);
  check_bool "Claude system-only marks system message" true
    (msg_part_field "cache_control" (List.nth cso_msgs 0)
     = Some (`Assoc [ "type", `String "ephemeral" ]));
  (* Part A.7: Claude mid-history System_context falls back to top-level cache_control. *)
  let claude_mid =
    chat_json
      ~config:or_claude
      ~messages:
        [ msg User [ Text "u1" ]
        ; sys_ctx "mid"
        ; msg User [ Text "u2" ]
        ; sys_ctx "tail"
        ]
  in
  check_bool "Claude mid-history falls back to top-level cache_control" true
    (member "cache_control" claude_mid = `Assoc [ "type", `String "ephemeral" ]);
  List.iter
    (fun m ->
       check_bool "Claude mid-history adds no block cache_control" true
         (msg_part_field "cache_control" m = None))
    (member "messages" claude_mid |> to_list);
  (* Part A.8: Claude empty prefix before ext falls back to top-level cache_control. *)
  let claude_empty_prefix = chat_json ~config:or_claude ~messages:[ sys_ctx "only ext" ] in
  check_bool "Claude empty prefix falls back to top-level cache_control" true
    (member "cache_control" claude_empty_prefix = `Assoc [ "type", `String "ephemeral" ]);
  (* Part B: OpenRouter GPT-5.6 / GPT-6 rows. *)
  let or_gpt =
    Provider_config.make
      ~kind:OpenAI_compat
      ~provider_id:"openrouter"
      ~model_id:"openai/gpt-5.6-sol"
      ~base_url:"https://openrouter.ai/api/v1"
      ~cache_system_prompt:true
      ()
  in
  let explicit_mode = `Assoc [ "mode", `String "explicit" ] in
  (* Part B.1: 1-shot opt-out (cache_system_prompt = false) emits 0-bp explicit mode. *)
  let gpt_opt_out =
    chat_json
      ~config:{ or_gpt with cache_system_prompt = false }
      ~messages:[ msg User [ Text "one-shot" ] ]
  in
  check_bool "OpenRouter GPT 1-shot opt-out emits prompt_cache_options explicit" true
    (member "prompt_cache_options" gpt_opt_out = explicit_mode);
  check_bool "OpenRouter GPT 1-shot opt-out omits cache_control" false
    (List.mem_assoc "cache_control" (Yojson.Safe.Util.to_assoc gpt_opt_out));
  (* Part B.2: Multi-turn pre-ext skips assistant to avoid ResponseOutputText 400. *)
  let gpt_skip_asst =
    chat_json
      ~config:or_gpt
      ~messages:[ msg User [ Text "q1" ]; msg Assistant [ Text "answer" ]; sys_ctx "ext" ]
  in
  let ga_msgs = member "messages" gpt_skip_asst |> to_list in
  check_bool "OpenRouter GPT pre-ext emits prompt_cache_options explicit" true
    (member "prompt_cache_options" gpt_skip_asst = explicit_mode);
  check_bool "OpenRouter GPT pre-ext skips assistant" true
    (msg_part_field "prompt_cache_breakpoint" (List.nth ga_msgs 1) = None);
  check_bool "OpenRouter GPT pre-ext marks preceding user" true
    (msg_part_field "prompt_cache_breakpoint" (List.nth ga_msgs 0) = Some explicit_mode);
  check_bool "OpenRouter GPT trailing ext has no breakpoint" true
    (msg_part_field "prompt_cache_breakpoint" (List.nth ga_msgs 2) = None);
  (* Part B.3: Multi-turn pre-ext on tool role message. *)
  let gpt_tool = chat_json ~config:or_gpt ~messages:tool_msgs in
  let gt_msgs = member "messages" gpt_tool |> to_list in
  check_bool "OpenRouter GPT tool pre-ext emits prompt_cache_options explicit" true
    (member "prompt_cache_options" gpt_tool = explicit_mode);
  check_bool "OpenRouter GPT tool pre-ext marks tool message" true
    (msg_part_field "prompt_cache_breakpoint" (List.nth gt_msgs 2) = Some explicit_mode);
  (* Part B.4: Assistant-only prefix with caching enabled stays implicit (never 0-bp explicit). *)
  let gpt_asst_only =
    chat_json
      ~config:or_gpt
      ~messages:[ msg Assistant [ Text "only assistant" ]; sys_ctx "ext" ]
  in
  check_bool "OpenRouter GPT assistant-only prefix omits prompt_cache_options" false
    (List.mem_assoc "prompt_cache_options" (Yojson.Safe.Util.to_assoc gpt_asst_only));
  (* Part B.5: Mid-history System_context stays implicit. *)
  let gpt_mid =
    chat_json
      ~config:or_gpt
      ~messages:
        [ msg User [ Text "u1" ]
        ; sys_ctx "mid"
        ; msg User [ Text "u2" ]
        ; sys_ctx "tail"
        ]
  in
  check_bool "OpenRouter GPT mid-history stays implicit" false
    (List.mem_assoc "prompt_cache_options" (Yojson.Safe.Util.to_assoc gpt_mid));
  (* Negative isolation: implicit-only OpenRouter rows and non-OpenRouter providers
     never emit cache_control, prompt_cache_options, or prompt_cache_breakpoint. *)
  List.iter
    (fun (label, provider_id, model_id, base_url) ->
       List.iter
         (fun cache_system_prompt ->
            let cfg =
              Provider_config.make
                ~kind:OpenAI_compat
                ?provider_id
                ~model_id
                ~base_url
                ~cache_system_prompt
                ()
            in
            let body =
              chat_json ~config:cfg ~messages:[ msg User [ Text "q" ]; sys_ctx "ext" ]
            in
            let fields = Yojson.Safe.Util.to_assoc body in
            check_bool (label ^ " omits cache_control") false
              (List.mem_assoc "cache_control" fields);
            check_bool (label ^ " omits prompt_cache_options") false
              (List.mem_assoc "prompt_cache_options" fields);
            List.iter
              (fun m ->
                 check_bool (label ^ " omits block cache_control") true
                   (msg_part_field "cache_control" m = None);
                 check_bool (label ^ " omits block prompt_cache_breakpoint") true
                   (msg_part_field "prompt_cache_breakpoint" m = None))
              (member "messages" body |> to_list))
         [ true; false ])
    [ "openrouter deepseek 1214", Some "openrouter", "deepseek/deepseek-v4.1-flash-1214", "https://openrouter.ai/api/v1"
    ; "openrouter deepseek", Some "openrouter", "deepseek/deepseek-v4.1-flash-1017", "https://openrouter.ai/api/v1"
    ; "openrouter gemini", Some "openrouter", "google/gemini-3.8-flash", "https://openrouter.ai/api/v1"
    ; "direct openai gpt-5.5", Some "openai", "gpt-5.5", "https://api.openai.com/v1"
    ; "anonymous compat", None, "openai/gpt-5.6-sol", "https://example.invalid/v1"
    ]
;;

let test_llama_server_timings_cache_n_and_openrouter_byok_cost () =
  (* 1. llama-server sync: timings.cache_n backfills cache_read_input_tokens
     when prompt_cache_hit_tokens and prompt_tokens_details.cached_tokens are absent. *)
  let llama_sync =
    Yojson.Safe.from_string
      {|{
        "id": "chat-llama-1",
        "model": "qwen3.8-27b",
        "choices": [{"index": 0, "finish_reason": "stop", "message": {"role": "assistant", "content": "ok"}}],
        "usage": {"prompt_tokens": 2000, "completion_tokens": 12},
        "timings": {"cache_n": 1741, "prompt_n": 259, "predicted_n": 12}
      }|}
  in
  (match Parse.parse_openai_response_result_json llama_sync with
   | Ok resp ->
     (match resp.usage with
      | Some u ->
        check_int "llama sync input_tokens" 2000 u.input_tokens;
        check_int "llama sync cache_read backfilled from timings.cache_n" 1741
          u.cache_read_input_tokens
      | None -> Alcotest.fail "expected usage");
     Alcotest.(check (option int)) "llama sync reported_cache_read" (Some 1741)
       (Types.reported_cache_read_input_tokens resp)
   | Error _ -> Alcotest.fail "expected Ok llama sync response");
  (* Explicit cached_tokens = 0 takes precedence over timings.cache_n. *)
  let explicit_zero =
    Yojson.Safe.from_string
      {|{
        "usage": {"prompt_tokens": 2000, "completion_tokens": 12, "prompt_tokens_details": {"cached_tokens": 0}},
        "timings": {"cache_n": 1741}
      }|}
  in
  (match Parse.delta_usage_of_openai_json explicit_zero with
   | Some u ->
     Alcotest.(check (option int)) "explicit cached_tokens=0 wins over timings.cache_n"
       (Some 0) u.cache_read_input_tokens
   | None -> Alcotest.fail "expected delta_usage");
  (* Out-of-bounds (> prompt_tokens) and negative timings.cache_n are rejected. *)
  List.iter
    (fun (label, cache_n) ->
       let raw =
         Yojson.Safe.from_string
           (Printf.sprintf
              {|{"usage": {"prompt_tokens": 100, "completion_tokens": 5}, "timings": {"cache_n": %d}}|}
              cache_n)
       in
       match Parse.delta_usage_of_openai_json raw with
       | Some u ->
         Alcotest.(check (option int)) (label ^ " rejected") None u.cache_read_input_tokens
       | None -> Alcotest.fail "expected delta_usage")
    [ "cache_n > prompt_tokens", 101; "negative cache_n", -1 ];
  (* Absent prompt_tokens must not admit unbounded timings.cache_n. *)
  (match
     Parse.delta_usage_of_openai_json
       (Yojson.Safe.from_string
          {|{"usage": {"completion_tokens": 5}, "timings": {"cache_n": 10}}|})
   with
   | Some u ->
     Alcotest.(check (option int)) "cache_n without prompt_tokens rejected"
       None u.cache_read_input_tokens
   | None -> Alcotest.fail "expected delta_usage");
  (* 2. OpenRouter BYOK cost_details.upstream_inference_cost semantics. *)
  let check_cost label expected json_str =
    let raw = Yojson.Safe.from_string json_str in
    match Parse.delta_usage_of_openai_json raw with
    | Some u ->
      Alcotest.(check (option (float 0.000001))) label expected u.cost_usd
    | None -> Alcotest.fail ("expected delta_usage for " ^ label)
  in
  check_cost "BYOK adds OpenRouter fee + upstream_inference_cost" (Some 0.042)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "is_byok": true, "cost": 0.002, "cost_details": {"upstream_inference_cost": 0.04}}}|};
  check_cost "BYOK with 0.0 fee reports upstream_inference_cost" (Some 0.04)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "is_byok": true, "cost": 0.0, "cost_details": {"upstream_inference_cost": 0.04}}}|};
  check_cost "BYOK with null cost falls back to upstream_inference_cost" (Some 0.04)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "is_byok": true, "cost": null, "cost_details": {"upstream_inference_cost": 0.04}}}|};
  check_cost "BYOK with null/negative upstream keeps direct cost" (Some 0.002)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "is_byok": true, "cost": 0.002, "cost_details": {"upstream_inference_cost": -1.0}}}|};
  check_cost "non-BYOK (is_byok=false) keeps usage.cost untouched" (Some 0.05)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "is_byok": false, "cost": 0.05, "cost_details": {"upstream_inference_cost": 0.04}}}|};
  check_cost "absent is_byok keeps usage.cost untouched" (Some 0.05)
    {|{"usage": {"prompt_tokens": 100, "completion_tokens": 10, "cost": 0.05, "cost_details": {"upstream_inference_cost": 0.04}}}|}
;;

let suites =
  [ ( "caching and routing"
    , [ Alcotest.test_case
            "cache_session_wire emission and key validation"
            `Quick
            test_cache_session_wire_emission_and_validation
      ; Alcotest.test_case
            "responses developer carrier, previous_response_id guard, and explicit cache opt-out"
            `Quick
            test_responses_developer_carrier_and_explicit_cache_opt_out
      ; Alcotest.test_case
            "responses pre-System_context explicit prompt_cache_breakpoint"
            `Quick
            test_responses_pre_system_context_explicit_breakpoint
      ; Alcotest.test_case
            "openrouter top-level cache_control and 1h write pricing"
            `Quick
            test_openrouter_top_level_cache_control_and_1h_pricing
      ; Alcotest.test_case
            "openrouter provider routing filter serialization"
            `Quick
            test_openrouter_provider_routing_filter_serialization
      ; Alcotest.test_case
            "openrouter pre-System_context breakpoints and gpt explicit opt-out"
            `Quick
            test_openrouter_pre_ext_breakpoints_and_gpt_explicit_opt_out
      ; Alcotest.test_case
            "llama-server timings.cache_n fallback and OpenRouter BYOK cost"
            `Quick
            test_llama_server_timings_cache_n_and_openrouter_byok_cost
      ] )
  ]
