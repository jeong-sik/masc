open Alcotest
module Catalog = Llm_provider.Vendor_error_catalog
module Wire = Llm_provider.Provider_wire_boundary
module Retry = Llm_provider.Retry
module Glm = Llm_provider.Backend_glm
module Gemini_cache = Llm_provider.Gemini_context_cache
module Http_client = Llm_provider.Http_client

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in ic)
    (fun () -> really_input_string ic (in_channel_length ic))
;;

let minimal_valid_toml =
  {|
[context_overflow]
http_codes = ["context_length_exceeded"]
http_types = ["exceed_context_size_error"]
http_reasons = ["PROMPT_TOO_LONG"]
structured_codes = ["context_length_exceeded"]
structured_types = ["contextoverflow"]
structured_reasons = ["PROMPT_TOO_LONG"]
machine_wire_tokens = ["contextOverflow", "context_length_exceeded"]

[account_quota]
http_codes = ["insufficient_quota"]
http_types = ["GoUsageLimitError"]
http_reasons = ["QUOTA_EXCEEDED"]
structured_codes = ["insufficient_quota"]
structured_types = ["gousagelimiterror"]
structured_reasons = ["QUOTA_EXCEEDED", "QUOTA_EXHAUSTED"]
machine_wire_tokens = ["insufficient_quota", "GoUsageLimitError"]
key_value_reasons = ["reason=QUOTA_EXHAUSTED"]

[rate_limit]
structured_tokens = ["resource_exhausted"]
machine_wire_tokens = ["RESOURCE_EXHAUSTED"]

[auth_error]
structured_tokens = ["unauthenticated"]
machine_wire_tokens = ["UNAUTHENTICATED"]

[authorization_error]
structured_tokens = ["permission_denied"]
machine_wire_tokens = ["PERMISSION_DENIED"]

[provider_unavailable]
structured_tokens = ["overloaded_error"]
machine_wire_tokens = ["overloaded_error"]

[glm]
auth_error = ["1001"]
rate_limited = ["1305"]
quota_exceeded = ["1113"]
server_error = ["500"]
invalid_request = ["1301"]
context_overflow = ["1261"]

[gemini_cached_content]
markers = ["cachedcontent"]
|}
;;

let replace_first ~needle ~replacement haystack =
  let hlen = String.length haystack in
  let nlen = String.length needle in
  let rec find idx =
    if idx + nlen > hlen
    then failf "test fixture bug: needle %S not found" needle
    else if String.sub haystack idx nlen = needle
    then
      String.sub haystack 0 idx
      ^ replacement
      ^ String.sub haystack (idx + nlen) (hlen - idx - nlen)
    else find (idx + 1)
  in
  find 0
;;

let test_embedded_toml_parses_and_matches_repo_file () =
  (match Catalog.parse_toml Catalog.embedded_toml with
   | Ok _ -> ()
   | Error msg -> failf "embedded vendor_errors.toml must parse cleanly: %s" msg);
  let repo_path =
    match List.find_opt Sys.file_exists [ "../vendor_errors.toml"; "vendor_errors.toml" ] with
    | Some p -> p
    | None -> fail "vendor_errors.toml must be available via dune deps"
  in
  let repo_contents = read_file repo_path in
  check
    string
    "embedded vendor_errors.toml matches repository file"
    repo_contents
    Catalog.embedded_toml;
  check
    bool
    "minimal fixture itself is valid"
    true
    (Result.is_ok (Catalog.parse_toml minimal_valid_toml))
;;

let test_fail_closed_validation () =
  let expect_error label raw =
    match Catalog.parse_toml raw with
    | Error _ -> ()
    | Ok _ -> failf "%s: expected parse_toml to fail closed" label
  in
  expect_error "invalid TOML syntax" "[context_overflow\nhttp_codes = [";
  expect_error
    "missing required section"
    (replace_first
       ~needle:"[gemini_cached_content]\nmarkers = [\"cachedcontent\"]"
       ~replacement:""
       minimal_valid_toml);
  expect_error
    "unknown top-level section"
    (minimal_valid_toml ^ "\n[unknown_vendor]\ncodes = [\"x\"]\n");
  expect_error
    "unknown key in section"
    (replace_first
       ~needle:"markers = [\"cachedcontent\"]"
       ~replacement:"markers = [\"cachedcontent\"]\nextra = [\"oops\"]"
       minimal_valid_toml);
  expect_error
    "empty array rejected"
    (replace_first
       ~needle:"http_codes = [\"context_length_exceeded\"]"
       ~replacement:"http_codes = []"
       minimal_valid_toml);
  expect_error
    "non-array scalar string rejected"
    (replace_first
       ~needle:"markers = [\"cachedcontent\"]"
       ~replacement:"markers = \"cachedcontent\""
       minimal_valid_toml);
  expect_error
    "blank entry rejected"
    (replace_first
       ~needle:"markers = [\"cachedcontent\"]"
       ~replacement:"markers = [\"   \"]"
       minimal_valid_toml);
  expect_error
    "untrimmed entry rejected"
    (replace_first
       ~needle:"markers = [\"cachedcontent\"]"
       ~replacement:"markers = [\" cachedcontent \"]"
       minimal_valid_toml);
  expect_error
    "uppercase gemini marker rejected"
    (replace_first
       ~needle:"markers = [\"cachedcontent\"]"
       ~replacement:"markers = [\"CachedContent\"]"
       minimal_valid_toml);
  expect_error
    "duplicate entry within same table rejected"
    (replace_first
       ~needle:"auth_error = [\"1001\"]"
       ~replacement:"auth_error = [\"1001\", \"1001\"]"
       minimal_valid_toml);
  expect_error
    "overlapping GLM code classes rejected"
    (replace_first
       ~needle:"rate_limited = [\"1305\"]"
       ~replacement:"rate_limited = [\"1305\", \"1113\"]"
       minimal_valid_toml);
  expect_error
    "overlapping HTTP codes between overflow and quota rejected"
    (replace_first
       ~needle:"http_codes = [\"insufficient_quota\"]"
       ~replacement:"http_codes = [\"insufficient_quota\", \"context_length_exceeded\"]"
       minimal_valid_toml);
  expect_error
    "overlapping structured tokens between quota and rate_limit rejected"
    (replace_first
       ~needle:"structured_tokens = [\"resource_exhausted\"]"
       ~replacement:"structured_tokens = [\"resource_exhausted\", \"insufficient_quota\"]"
       minimal_valid_toml);
  expect_error
    "overlapping structured tokens between auth and authorization rejected"
    (replace_first
       ~needle:"structured_tokens = [\"permission_denied\"]"
       ~replacement:"structured_tokens = [\"permission_denied\", \"unauthenticated\"]"
       minimal_valid_toml);
  expect_error
    "overlapping structured tokens between overflow and unavailable rejected"
    (replace_first
       ~needle:"structured_tokens = [\"overloaded_error\"]"
       ~replacement:"structured_tokens = [\"overloaded_error\", \"context_length_exceeded\"]"
       minimal_valid_toml);
  expect_error
    "unbacked machine_wire_token rejected"
    (replace_first
       ~needle:"machine_wire_tokens = [\"RESOURCE_EXHAUSTED\"]"
       ~replacement:"machine_wire_tokens = [\"RESOURCE_EXHAUSTED\", \"unlisted_wire_tok\"]"
       minimal_valid_toml);
  expect_error
    "malformed key_value_reasons without '=' rejected"
    (replace_first
       ~needle:"key_value_reasons = [\"reason=QUOTA_EXHAUSTED\"]"
       ~replacement:"key_value_reasons = [\"QUOTA_EXHAUSTED\"]"
       minimal_valid_toml);
  expect_error
    "unbacked key_value_reasons value rejected"
    (replace_first
       ~needle:"key_value_reasons = [\"reason=QUOTA_EXHAUSTED\"]"
       ~replacement:"key_value_reasons = [\"reason=NOT_IN_STRUCTURED_REASONS\"]"
       minimal_valid_toml)
;;

let test_glm_catalog_disjoint_and_parity () =
  let cases =
    [ ( Catalog.Glm_auth_error
      , Glm.Glm_auth_error
      , [ "1000"; "1001"; "1002"; "1003"; "1004"; "1100"; "1110"; "1111"; "1112"; "1120"; "1220" ] )
    ; Catalog.Glm_rate_limited, Glm.Glm_rate_limited, [ "1302"; "1303"; "1305"; "1312" ]
    ; ( Catalog.Glm_quota_exceeded
      , Glm.Glm_quota_exceeded
      , [ "1113"; "1308"; "1309"; "1310"; "1311"; "1313"; "1314"
        ; "1316"; "1317"; "1318"; "1319"; "1320"; "1321"
        ] )
    ; Catalog.Glm_server_error, Glm.Glm_server_error, [ "1230"; "1234"; "500" ]
    ; ( Catalog.Glm_invalid_request
      , Glm.Glm_invalid_request
      , [ "1300"; "1301"; "1200"; "1210"; "1211"; "1212"; "1213"; "1214"; "1215"; "1231" ] )
    ; Catalog.Glm_context_overflow, Glm.Glm_context_overflow, [ "1261" ]
    ]
  in
  List.iter
    (fun (expected_cat, expected_glm, codes) ->
       check bool "GLM class list is non-empty" true (codes <> []);
       List.iter
         (fun code ->
            check
              bool
              (Printf.sprintf "Vendor_error_catalog.classify_glm_code %s" code)
              true
              (Catalog.classify_glm_code code = Some expected_cat);
            check
              bool
              (Printf.sprintf "Backend_glm.classify_glm_error %s" code)
              true
              (Glm.classify_glm_error ~code = Some expected_glm);
            (* GLM codes remain isolated to Backend_glm and never leak into
               provider-neutral HTTP or structured tables. *)
            check
              bool
              (Printf.sprintf "GLM code %s absent from provider-neutral quota codes" code)
              false
              (Catalog.is_http_quota_code code || Catalog.is_structured_quota_code code);
            check
              bool
              (Printf.sprintf "GLM code %s absent from provider-neutral overflow codes" code)
              false
              (Catalog.is_http_context_overflow_code code
               || Catalog.is_structured_context_overflow_code code))
         codes)
    cases;
  check bool "undocumented GLM code 1304 is None" true (Catalog.classify_glm_code "1304" = None);
  check bool "undocumented GLM code 9999 is None" true (Catalog.classify_glm_code "9999" = None)
;;

let test_vendor_tokens_classify_identically () =
  let parse s = Yojson.Safe.from_string s in
  (* OpenAI *)
  check bool "OpenAI http overflow code" true
    (Catalog.is_http_context_overflow_code "context_length_exceeded");
  check bool "OpenAI http string_above_max_length" true
    (Catalog.is_http_context_overflow_code "string_above_max_length");
  check bool "OpenAI http insufficient_quota" true
    (Catalog.is_http_quota_code "insufficient_quota");
  (match
     Retry.classify_error
       ~retry_after_header:None
       ~status:400
       ~body:{|{"error":{"code":"context_length_exceeded","message":"too long"}}|}
   with
   | Retry.ContextOverflow _ -> ()
   | other -> failf "OpenAI context_length_exceeded: got %s" (Retry.error_message other));
  (match
     Retry.classify_structured_json
       (parse {|{"error":{"code":"invalid_api_key","message":"bad key"}}|})
   with
   | Some (Retry.Signal_auth_error _) -> ()
   | _ -> fail "OpenAI invalid_api_key must classify as Signal_auth_error");
  (* Anthropic *)
  check bool "Anthropic http request_too_large" true
    (Catalog.is_http_context_overflow_type "request_too_large");
  check bool "Anthropic http enforced_spend_limit_reached" true
    (Catalog.is_http_quota_code "enforced_spend_limit_reached");
  check bool "Anthropic overloaded_error unavailable" true
    (Catalog.is_structured_unavailable_token "overloaded_error");
  (match
     Retry.classify_error
       ~retry_after_header:None
       ~status:400
       ~body:{|{"type":"error","error":{"type":"request_too_large","message":"too big"}}|}
   with
   | Retry.ContextOverflow _ -> ()
   | other -> failf "Anthropic request_too_large: got %s" (Retry.error_message other));
  (match
     Retry.classify_structured_json
       (parse {|{"error":{"type":"permission_error","message":"denied"}}|})
   with
   | Some (Retry.Signal_authorization_error _) -> ()
   | _ -> fail "Anthropic permission_error must classify as Signal_authorization_error");
  (* Google / Gemini / Vertex *)
  check bool "Google RESOURCE_EXHAUSTED rate limit" true
    (Catalog.is_structured_rate_limit_token "RESOURCE_EXHAUSTED");
  check bool "Google UNAUTHENTICATED auth" true
    (Catalog.is_structured_auth_token "UNAUTHENTICATED");
  check bool "Google PERMISSION_DENIED authorization" true
    (Catalog.is_structured_authorization_token "PERMISSION_DENIED");
  check bool "Google reason=QUOTA_EXHAUSTED key-value reason" true
    (Catalog.is_account_quota_key_value_reason "reason" "QUOTA_EXHAUSTED");
  check
    (list string)
    "Gemini cachedContent markers"
    [ "cachedcontent"; "cached_content"; "cached content" ]
    (Catalog.gemini_cached_content_markers ());
  List.iter
    (fun msg ->
       let err =
         Http_client.HttpError
           { code = 400
           ; body = Http_client.Received (Printf.sprintf {|{"error":{"message":%S}}|} msg)
           ; retry_after_header = None
           }
       in
       check bool ("Gemini cachedContent marker recognized: " ^ msg) true
         (Gemini_cache.is_cached_content_error err))
    [ "CachedContent resource expired"
    ; "invalid cached_content handle"
    ; "cached content not found"
    ];
  (* Mistral 2303 / billing_api_budget_exhausted *)
  check bool "Mistral 2303 http quota code" true (Catalog.is_http_quota_code "2303");
  check bool "Mistral 2303 structured quota code" true (Catalog.is_structured_quota_code "2303");
  check bool "Mistral billing_api_budget_exhausted http quota code" true
    (Catalog.is_http_quota_code "billing_api_budget_exhausted");
  check bool "Mistral billing_api_budget_exhausted http quota type" true
    (Catalog.is_http_quota_type "billing_api_budget_exhausted");
  (match
     Retry.classify_error
       ~retry_after_header:None
       ~status:400
       ~body:{|{"error":{"code":"2303","message":"billing_api_budget_exhausted"}}|}
   with
   | Retry.PaymentRequired _ -> ()
   | other -> failf "Mistral 2303 HTTP 400: got %s" (Retry.error_message other));
  (match
     Retry.classify_error
       ~retry_after_header:None
       ~status:400
       ~body:{|{"object":"error","type":"billing_api_budget_exhausted","message":"API budget exhausted"}|}
   with
   | Retry.PaymentRequired _ -> ()
   | other -> failf "Mistral billing_api_budget_exhausted HTTP 400: got %s" (Retry.error_message other));
  (match
     Retry.classify_structured_refusal
       ~retry_after_header:None
       ~status:429
       ~body:{|{"object":"error","type":"billing_api_budget_exhausted","message":"API budget exhausted"}|}
   with
   | Some (Retry.Structured_account_quota _) -> ()
   | Some (Retry.Structured_context_overflow _) | None ->
     fail "Mistral billing_api_budget_exhausted HTTP 429 must classify as Structured_account_quota");
  (match
     Retry.classify_structured_json
       (parse {|{"error":{"code":2303,"message":"budget exhausted"}}|})
   with
   | Some (Retry.Signal_hard_quota _) -> ()
   | _ -> fail "Mistral 2303 structured JSON must classify as Signal_hard_quota");
  (* Code 3200 context overflow *)
  check bool "3200 http overflow code" true (Catalog.is_http_context_overflow_code "3200");
  check bool "3200 structured overflow code" true
    (Catalog.is_structured_context_overflow_code "3200");
  (match
     Retry.classify_error
       ~retry_after_header:None
       ~status:400
       ~body:{|{"error":{"code":"3200","message":"context overflow"}}|}
   with
   | Retry.ContextOverflow _ -> ()
   | other -> failf "Code 3200 HTTP 400: got %s" (Retry.error_message other));
  (* OpenRouter & OpenCode Go *)
  check bool "GoUsageLimitError exact HTTP type" true
    (Catalog.is_http_quota_type "GoUsageLimitError");
  check bool "GoUsageLimitError lowercase rejected by exact HTTP type" false
    (Catalog.is_http_quota_type "gousagelimiterror");
  check bool "GoUsageLimitError case-insensitive structured type" true
    (Catalog.is_structured_quota_type "GoUsageLimitError");
  (* Muse ACP contextOverflow *)
  check bool "Muse contextOverflow exact machine wire token" true
    (Catalog.is_exact_machine_wire_token "contextOverflow");
  check bool "Muse contextOverflow structured type" true
    (Catalog.is_structured_context_overflow_type "contextOverflow");
  (match
     Retry.classify_structured_json
       (parse {|{"error":{"kind":"contextOverflow","message":"window full"}}|})
   with
   | Some (Retry.Signal_context_overflow { message = "window full"; limit = None }) -> ()
   | _ -> fail "Muse contextOverflow JSON must classify as Signal_context_overflow");
  (match Retry.classify_machine_tokens "turn failed: contextOverflow" with
   | Some (Retry.Signal_context_overflow _) -> ()
   | _ -> fail "Muse contextOverflow machine token must classify as Signal_context_overflow");
  (* Muse ACP inputTooLarge *)
  check bool "Muse inputTooLarge exact machine wire token" true
    (Catalog.is_exact_machine_wire_token "inputTooLarge");
  check bool "Muse inputTooLarge structured type" true
    (Catalog.is_structured_context_overflow_type "inputTooLarge");
  (match
     Retry.classify_structured_json
       (parse {|{"kind":"inputTooLarge","limitBytes":10485760}|})
   with
   | Some (Retry.Signal_context_overflow { message = ""; limit = None }) -> ()
   | _ -> fail "Muse inputTooLarge JSON must classify as Signal_context_overflow");
  (match
     Retry.classify_structured_json
       ~fallback_message:"Invalid params"
       (parse {|{"kind":"inputTooLarge","limitBytes":10485760}|})
   with
   | Some (Retry.Signal_context_overflow { message = "Invalid params"; limit = None }) -> ()
   | _ ->
     fail "Muse inputTooLarge JSON with fallback must preserve fallback message");
  (match Retry.classify_machine_tokens "rpc -32602: inputTooLarge" with
   | Some (Retry.Signal_context_overflow _) -> ()
   | _ -> fail "Muse inputTooLarge machine token must classify as Signal_context_overflow");
  (* Ordinary English prose words must NOT be exact machine wire tokens *)
  List.iter
    (fun word ->
       check bool ("prose word excluded from machine_wire_tokens: " ^ word) false
         (Catalog.is_exact_machine_wire_token word))
    [ "forbidden"; "unauthorized"; "unavailable"; "overloaded"; "throttled" ]
;;

let test_provider_wire_boundary_helpers () =
  check (option (float 0.001)) "protobuf 39s" (Some 39.0)
    (Wire.parse_protobuf_duration_seconds "39s");
  check (option (float 0.001)) "protobuf 12.5s" (Some 12.5)
    (Wire.parse_protobuf_duration_seconds "12.5s");
  check (option (float 0.001)) "protobuf rejects negative" None
    (Wire.parse_protobuf_duration_seconds "-5s");
  check (option (float 0.001)) "protobuf rejects unitless" None
    (Wire.parse_protobuf_duration_seconds "39");
  check (option int) "HTTP/1.1 503 extracted" (Some 503)
    (Wire.http_status_of_machine_tokens "HTTP/1.1 503 Service Unavailable");
  check (option int) "HTTP 4290 rejected" None
    (Wire.http_status_of_machine_tokens "HTTP 4290 invalid");
  (* Quoted JSON inside a valid JSON object is NOT re-scanned *)
  let quoted_only =
    Wire.scan_embedded_json_slices
      {|{"message":"user quoted {\"error\":{\"code\":429}} in prose"}|}
  in
  check int "single valid JSON returns 1 top-level slice" 1 (List.length quoted_only);
  (* Unbalanced prefix + embedded object extracts the valid inner object *)
  let embedded =
    Wire.scan_embedded_json_slices
      {|{unbalanced {"error":{"code":"context_length_exceeded"}}|}
  in
  check int "unbalanced prefix yields embedded object" 1 (List.length embedded);
  (* Key=value reason extraction via Provider_wire_boundary *)
  let text = "quota spent reason=QUOTA_EXHAUSTED" in
  let signals = Wire.signals_of_machine_tokens text (Wire.extract_ascii_tokens text) in
  check bool "signals_of_machine_tokens captures reason=QUOTA_EXHAUSTED" true
    (Retry.signals_indicate_account_quota signals)
;;

let () =
  run
    "Vendor_error_catalog"
    [ ( "catalog"
      , [ test_case
            "embedded TOML parses and matches repo file"
            `Quick
            test_embedded_toml_parses_and_matches_repo_file
        ; test_case "fail-closed schema and overlap validation" `Quick test_fail_closed_validation
        ; test_case
            "GLM code classes are disjoint and match Backend_glm"
            `Quick
            test_glm_catalog_disjoint_and_parity
        ; test_case
            "vendor tokens classify identically across OpenAI/Anthropic/Google/Mistral/GLM/Muse"
            `Quick
            test_vendor_tokens_classify_identically
        ] )
    ; ( "wire_boundary"
      , [ test_case
            "Provider_wire_boundary extraction and scanning invariants"
            `Quick
            test_provider_wire_boundary_helpers
        ] )
    ]
;;
