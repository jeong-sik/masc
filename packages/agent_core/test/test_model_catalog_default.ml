open Alcotest
module Capabilities = Llm_provider.Capabilities
module Capability_vocab = Llm_provider.Capability_vocab
module Model_catalog = Llm_provider.Model_catalog
module Serving_constraint = Llm_provider.Serving_constraint

(* The row a declared provider's label and a model id name. *)
let lookup_for_provider catalog ~provider_name ~model_id =
  Model_catalog.lookup_for_provider_reference
    catalog
    ~provider:(Model_catalog.Declared_provider provider_name)
    ~model_id
;;

let final_request ~stream ~config ~messages =
  Llm_provider.Completion_attempt.final_request
    ~stream ~admitted_body:None ~config ~messages ~tools:[]
;;

let first_model_id ~suite catalog =
  match Model_catalog.model_entries catalog with
  | [] -> failf "%s: repo model catalog should not be empty" suite
  | (entry : Model_catalog.model_entry) :: _ ->
    Llm_provider.Model_identifiers.Model_id.to_string entry.model_id
;;

let effort_words (entry : Model_catalog.model_entry) =
  Option.map
    (List.map Llm_provider.Reasoning_effort.to_string)
    entry.accepted_reasoning_efforts
;;

let with_clean_model_catalog_override f =
  (Llm_provider.Catalog_snapshot.reset ());
  Fun.protect ~finally:Llm_provider.Catalog_snapshot.reset f
;;

(* Exact model declarations used by subscriptions. The second value records
   the former family row: differing runtime slot aliases must now miss. *)
let subscription_model_rows =
  [ "claude-opus-5-6", "claude-opus-5-6"
  ; "claude-sonnet-5-6", "claude-sonnet-5-6"
  ; "claude-opus-5-6-high", "claude-opus-5-6"
  ; "claude-sonnet-5-6-medium", "claude-sonnet-5-6"
  ; "claude-opus-5-5", "claude-opus-5-5"
  ; "claude-fable-5", "claude-fable-5"
    (* Fable 5.1 needs a row of its own even though "claude-fable-5" prefixes
       it: 5.1 reads cached tokens at 0.025x the base input price and 5 reads
       them at 0.1x. Landing 5.1 on the shorter row would bill its cache reads
       at four times the real rate, which no lookup failure would announce. *)
  ; "claude-fable-5-1", "claude-fable-5-1"
    (* 5.2 reads cached tokens at the same 0.025x but bills input at $8 and
       output at $40 against 5.1's $10 and $50, so it has its own row too. *)
  ; "claude-fable-5-2", "claude-fable-5-2"
  ; "claude-sonnet-5", "claude-sonnet-5"
    (* Sonnet 5.5 refuses forced tool use where sonnet-5 takes it, and
       "claude-sonnet-5" prefixes it, so it needs its own row. *)
  ; "claude-sonnet-5-5", "claude-sonnet-5-5"
  ; "claude-haiku-5-5", "claude-haiku-5-5"
  ; "gpt-6.2-sol", "gpt-6.2-sol"
  ; "gpt-6.3-astra", "gpt-6.3-astra"
  ; "gpt-6.3-astra-high", "gpt-6.3-astra"
  ; "gpt-6.3-astra-low", "gpt-6.3-astra"
  ; "claude-opus-5-5-high", "claude-opus-5-5"
  ; "claude-opus-5-5-medium", "claude-opus-5-5"
  ; "claude-opus-5-5-low", "claude-opus-5-5"
  ; "claude-sonnet-5-5-high", "claude-sonnet-5-5"
  ; "claude-sonnet-5-5-medium", "claude-sonnet-5-5"
  ; "claude-sonnet-5-5-low", "claude-sonnet-5-5"
  ; "gemini-4-neon", "gemini-4-neon"
  ; "gemini-4-neon-xhigh", "gemini-4-neon"
  ; "gemini-4-neon-high", "gemini-4-neon"
  ; "gemini-4-neon-medium", "gemini-4-neon"
  ; "gemini-4-neon-low", "gemini-4-neon"
  ; "gemini-4-hydrogen", "gemini-4-hydrogen"
  ; "gemini-4-hydrogen-xhigh", "gemini-4-hydrogen"
  ; "gemini-4-hydrogen-high", "gemini-4-hydrogen"
  ; "gemini-4-hydrogen-medium", "gemini-4-hydrogen"
  ; "gemini-4-hydrogen-low", "gemini-4-hydrogen"
  ; "gemini-4-carbon", "gemini-4-carbon"
  ; "gemini-4-carbon-high", "gemini-4-carbon"
  ; "gemini-4-carbon-medium", "gemini-4-carbon"
  ; "gemini-4-carbon-low", "gemini-4-carbon"
  ; "gemini-4-argon-high", "gemini-4-argon"
  ; "gemini-4-argon-medium", "gemini-4-argon"
  ; "gemini-4-argon-low", "gemini-4-argon"
  ; "gemini-3.8-flash-high", "gemini-3.8-flash"
  ; "gemini-3.8-flash-medium", "gemini-3.8-flash"
  ; "gemini-3.8-flash-low", "gemini-3.8-flash"
  ; "gemini-3.7-flash-high", "gemini-3.7-flash"
  ; "gemini-3.7-flash-medium", "gemini-3.7-flash"
  ; "gemini-3.7-flash-low", "gemini-3.7-flash"
  ; "gemini-3.6-flash-high", "gemini-3.6-flash"
  ; "gemini-3.6-flash-medium", "gemini-3.6-flash"
  ; "gemini-3.6-flash-low", "gemini-3.6-flash"
  ; "gemini-3.5-flash-high", "gemini-3.5-flash"
  ; "gemini-3.1-pro-high", "gemini-3.1-pro"
  ; "gpt-oss-120b-medium", "gpt-oss-120b"
  ]
;;

(* An adaptive completion request on a 5.5 row carries the server-side
   thinking-block binding (#42713): [type] stays "adaptive" and
   [block_binding.prefix_mismatch_behavior] is "drop_block". The field is only
   valid with the [thinking-binding-controls-2026-08-01] beta header, which the
   request headers must add for exactly these bodies.
   https://platform.claude.com/docs/en/build-with-claude/preserved-thinking *)
let is_adaptive_with_drop_block thinking =
  Yojson.Safe.Util.member "type" thinking = `String "adaptive"
  && Yojson.Safe.Util.member "block_binding" thinking
     = `Assoc [ "prefix_mismatch_behavior", `String "drop_block" ]
;;

let beta_header_values headers =
  List.concat_map
    (fun (name, value) ->
      if String.equal (String.lowercase_ascii name) "anthropic-beta"
      then String.split_on_char ',' value |> List.map String.trim
      else [])
    headers
;;

(* Haiku 5.5 departs from the "anthropic" base in three places, and each one is
   a request the API answers with 400 when the row is wrong: sampling fields,
   the shape that turns thinking off, and the effort that shape may carry. Its
   price is the fourth: the model is priced by inclusive prompt length
   ($0.10/$0.50 through 100K, $0.50/$2.50 above 100K via [long_context]).
   https://platform.claude.com/docs/en/models/haiku-5-5/migration-guide *)
let test_haiku_5_5_row_reaches_the_wire () =
  let module Backend = Llm_provider.Backend_anthropic in
  let module Effort = Llm_provider.Reasoning_effort in
  let model_id = "claude-haiku-5-5" in
  let catalog = Model_catalog_test_support.load_repo_model_catalog ~suite:"Haiku 5.5 wire" in
  with_clean_model_catalog_override (fun () ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog))));
    let messages = [ Llm_provider.Types.make_message ~role:User [ Text "hello" ] ] in
    let config ?temperature ?top_p ?top_k ?enable_thinking ?reasoning_effort () =
      Llm_provider.Provider_config.make
        ~kind:Anthropic ~model_id
        ~base_url:"https://api.anthropic.com" ~max_tokens:1024
        ?temperature ?top_p ?top_k ?enable_thinking ?reasoning_effort ()
    in
    let body config = Backend.build_request ~config ~messages () |> Yojson.Safe.from_string in
    let member name body = Yojson.Safe.Util.member name body in
    let thinking body = member "thinking" body in
    let sampled = body (config ~temperature:0.2 ~top_p:0.5 ~top_k:40 ()) in
    check bool "temperature is not sent" true (member "temperature" sampled = `Null);
    check bool "top_p is not sent" true (member "top_p" sampled = `Null);
    check bool "top_k is not sent" true (member "top_k" sampled = `Null);
    check (option bool) "top_k is not offered" (Some false)
      (Option.map
         (fun (caps : Capabilities.capabilities) -> caps.supports_top_k)
         (Capabilities.for_model_id model_id));
    check bool "default leaves adaptive choice to the provider" true
      (thinking (body (config ())) = `Null);
    check bool "thinking on asks for adaptive and binds its blocks" true
      (is_adaptive_with_drop_block (thinking (body (config ~enable_thinking:true ()))));
    (let adaptive_body =
       Backend.build_request ~config:(config ~enable_thinking:true ()) ~messages ()
     in
     check bool "the binding field brings its beta header" true
       (List.mem "thinking-binding-controls-2026-08-01"
          (beta_header_values (Backend.request_headers ~body:adaptive_body []))));
    check bool "a request without the binding sends no beta header" true
      (beta_header_values
         (Backend.request_headers
            ~body:(Backend.build_request ~config:(config ~enable_thinking:false ()) ~messages ())
            [])
       = []);
    let off = body (config ~enable_thinking:false ()) in
    check bool "thinking off sends disabled" true
      (thinking off = `Assoc [ "type", `String "disabled" ]);
    check bool "the disabled request names no effort" true
      (member "output_config" off = `Null);
    List.iter (fun effort ->
      let disabled = config ~enable_thinking:false ~reasoning_effort:effort () in
      let check_wire wire =
        check bool "explicit low-high effort keeps disabled thinking" true
          (thinking wire = `Assoc ["type", `String "disabled"]);
        check string "explicit effort reaches output config" (Effort.to_string effort)
          (Yojson.Safe.Util.(member "output_config" wire |> member "effort" |> to_string)) in
      check_wire (body disabled);
      check_wire (Backend.build_count_tokens_request ~config:disabled ~messages ()
                  |> Yojson.Safe.from_string);
      let artifact = match Backend.build_request_artifact_with_thinking_control
        ~anthropic_thinking_control:(Some Capabilities.Anthropic_adaptive_disabled_through_high)
        ~config:disabled ~messages () with
        | Ok value -> value
        | Error _ -> fail "disabled effort artifact was refused" in
      check_wire (Backend.request_payload artifact |> Yojson.Safe.from_string))
      [Effort.Low; Effort.Medium; Effort.High];
    (* The API takes [disabled] at high effort or below and answers 400 above
       it, so these two must not reach the wire. *)
    List.iter
      (fun effort ->
        check bool
          (Printf.sprintf "thinking off at %s is refused" (Effort.to_string effort))
          true
          (match body (config ~enable_thinking:false ~reasoning_effort:effort ()) with
           | _ -> false
           | exception Invalid_argument _ -> true))
      [ Effort.XHigh; Effort.Max ];
    (match Agent_core_test_deps.declared_pricing model_id with
     | None -> fail "Haiku 5.5 tiered pricing is missing"
     | Some (pricing : Llm_provider.Pricing.pricing) ->
       check (float 0.0001) "short-context input rate" 0.1 pricing.input_per_million;
       check (float 0.0001) "short-context output rate" 0.5 pricing.output_per_million;
       (match pricing.long_context with
        | None -> fail "Haiku 5.5 long-context tier is missing"
        | Some (tier : Llm_provider.Pricing.long_context_pricing) ->
          check int "long-context threshold" 100_000 tier.threshold_tokens;
          check (float 0.0001) "long-context input rate" 0.5 tier.input_per_million;
          check (float 0.0001) "long-context output rate" 2.5 tier.output_per_million)))
;;

(* Every entry point reaches the shared Anthropic serializer: ordinary and
   streaming inspection, plus the explicit-policy artifact used by exact
   generation/counting. Rejection preserves the caller's history. *)
let test_haiku_prefill_admission () =
  let module P = Llm_provider in
  let catalog = Model_catalog_test_support.load_repo_model_catalog ~suite:"Haiku prefill" in
  with_clean_model_catalog_override (fun () ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog))));
    let user = P.Types.make_message ~role:User [ Text "hello" ] in
    let assistant = P.Types.make_message ~role:Assistant [ Text "Continue:" ] in
    let expected_refusal =
      "Backend_anthropic.build_request: model \"claude-haiku-5-5\" does not accept a final assistant prefill; end messages with a user turn" in
    let prefill = [user; assistant] in
    let continued = prefill @ [user] in
    let config ?enable_thinking ?(response_format = P.Types.Off)
        ?(kind = P.Provider_config.Anthropic)
        ?(model_id = "claude-haiku-5-5") () =
      P.Provider_config.make ~kind ~model_id
        ~base_url:"https://api.anthropic.com" ~max_tokens:1024
        ?enable_thinking ~response_format () in
    List.iter (fun enable_thinking ->
      List.iter (fun response_format ->
      let config = config ?enable_thinking ~response_format () in
      List.iter (fun stream ->
        check bool "prefill rejected before ordinary/streaming request is emitted" true
          (match final_request ~stream ~config ~messages:prefill with
           | Error (P.Http_error.AcceptRejected {reason}) -> String.equal reason expected_refusal
           | Ok _ | Error _ -> false);
        check bool "user-ending history with previous assistant remains accepted" true
          (Result.is_ok
            (final_request ~stream ~config ~messages:continued)))
        [false; true];
      check bool "exact shared serializer artifact rejects the same prefill" true
        (match P.Backend_anthropic.build_request_artifact_with_thinking_control
          ~stream:false ~anthropic_thinking_control:(Some Capabilities.Anthropic_adaptive_default)
          ~config ~messages:prefill () with
         | _ -> false
         | exception Invalid_argument reason -> String.equal reason expected_refusal);
      check bool "counting cannot admit a refused completion" true
        (match P.Backend_anthropic.build_count_tokens_request ~config ~messages:prefill () with
         | _ -> false
         | exception Invalid_argument reason -> String.equal reason expected_refusal)) [P.Types.Off; JsonMode]) [None; Some false];
    List.iter (fun config ->
      List.iter (fun stream ->
        check bool "other model and Kimi continuation behavior is preserved" true
          (Result.is_ok
            (final_request ~stream ~config ~messages:prefill)))
        [false; true])
      [config ~model_id:"claude-haiku-4-5" ();
       config ~kind:P.Provider_config.Kimi ~model_id:"kimi-for-coding" ()];
    check (list string) "refusal never rewrites assistant content" ["Continue:"]
      (List.filter_map (function P.Types.Text text -> Some text | _ -> None) assistant.content))
;;

let test_documented_claude_prefill_exclusions () =
  let module P = Llm_provider in
  let catalog = Model_catalog_test_support.load_repo_model_catalog ~suite:"Claude prefill exclusions" in
  with_clean_model_catalog_override (fun () ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog))));
    let user = P.Types.make_message ~role:User [Text "hello"] in
    let assistant = P.Types.make_message ~role:Assistant [Text "Continue:"] in
    let prefill = [user; assistant] in
    let config model_id = P.Provider_config.make ~kind:Anthropic ~model_id
      ~base_url:"https://api.anthropic.com" ~max_tokens:1024 () in
    List.iter (fun model_id ->
      let config = config model_id in
      let expected = Printf.sprintf
        "Backend_anthropic.build_request: model %S does not accept a final assistant prefill; end messages with a user turn"
        model_id in
      check (option bool) (model_id ^ " catalog excludes prefill") (Some false)
        (Option.map (fun (caps : Capabilities.capabilities) -> caps.supports_assistant_prefill)
           (Capabilities.for_model_id model_id));
      List.iter (fun stream ->
        check bool (model_id ^ " refuses final assistant before dispatch") true
          (match final_request ~stream ~config ~messages:prefill with
           | Error (P.Http_error.AcceptRejected {reason}) -> String.equal reason expected
           | Ok _ | Error _ -> false);
        check bool (model_id ^ " retains accepted user-ending history") true
          (Result.is_ok (final_request ~stream ~config
            ~messages:(prefill @ [user])))) [false; true])
      ["claude-fable-5"; "claude-fable-5-1"; "claude-fable-5-2"; "claude-mythos-5";
       "claude-mythos-preview"; "claude-opus-5-5"; "claude-sonnet-5"; "claude-sonnet-5-5";
       "claude-opus-5-6"; "claude-sonnet-5-6"];
    List.iter (fun model_id ->
      check bool (model_id ^ " keeps existing default admission") true
        (Result.is_ok (final_request ~stream:false
          ~config:(config model_id) ~messages:prefill)))
      ["claude-haiku-4-5"; "unlisted-model"])
;;

let test_subscription_models_resolve_their_own_rows () =
  let catalog = Model_catalog_test_support.load_repo_model_catalog ~suite:"subscription model rows" in
  List.iter (fun (model_id, former_row) ->
    let found = Model_catalog.lookup catalog
      (Llm_provider.Model_identifiers.Model_id.of_string_exn model_id) in
    if String.equal model_id former_row then
      match found with
      | None -> failf "declared exact model %s is missing" model_id
      | Some (entry : Model_catalog.model_entry) ->
        check string "exact declaration" model_id
          (Llm_provider.Model_identifiers.Model_id.to_string entry.model_id)
    else check bool "a runtime alias is not an API model declaration" true
      (Option.is_none found)) subscription_model_rows
;;

let test_claude_5_6_always_adaptive () =
  let module P = Llm_provider in
  let catalog = Model_catalog_test_support.load_repo_model_catalog ~suite:"Claude 5.6 wire" in
  with_clean_model_catalog_override (fun () ->
    P.Catalog_snapshot.publish
      (Agent_core_test_deps.admit_catalogs ~models:(Some catalog));
    let messages = [ P.Types.make_message ~role:User [ Text "hello" ] ] in
    List.iter (fun model_id ->
      let config ?reasoning_effort enable_thinking =
        P.Provider_config.make ~kind:Anthropic ~model_id
          ~base_url:"https://api.anthropic.com" ~max_tokens:1024
          ~enable_thinking ?reasoning_effort ()
      in
      let body =
        P.Backend_anthropic.build_request ~config:(config ~reasoning_effort:High true) ~messages ()
        |> Yojson.Safe.from_string
      in
      let open Yojson.Safe.Util in
      check bool (model_id ^ " leaves adaptive thinking on") true
        (member "thinking" body = `Null);
      check string (model_id ^ " preserves explicit effort") "high"
        (body |> member "output_config" |> member "effort" |> to_string);
      List.iter (fun stream ->
        check bool (model_id ^ " rejects disabling thinking") true
          (match final_request ~stream ~config:(config false) ~messages with
           | Error (P.Http_error.AcceptRejected {reason}) ->
             String.ends_with ~suffix:"cannot disable always-on adaptive thinking" reason
           | Ok _ | Error _ -> false)) [false; true])
      ["claude-opus-5-6"; "claude-sonnet-5-6"])
;;

let test_sonnet_5_5_thinking_modes_reach_the_wire () =
  let module Backend = Llm_provider.Backend_anthropic in
  let module Effort = Llm_provider.Reasoning_effort in
  let catalog = Model_catalog_test_support.load_repo_model_catalog ~suite:"Sonnet 5.5 wire" in
  with_clean_model_catalog_override (fun () ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog))));
    let messages = [ Llm_provider.Types.make_message ~role:User [ Text "hello" ] ] in
    let config ?enable_thinking ?reasoning_effort () =
      Llm_provider.Provider_config.make
        ~kind:Anthropic ~model_id:"claude-sonnet-5-5"
        ~base_url:"https://api.anthropic.com" ~max_tokens:1024
        ?enable_thinking ?reasoning_effort ()
    in
    let body config = Backend.build_request ~config ~messages () |> Yojson.Safe.from_string in
    let thinking body = Yojson.Safe.Util.member "thinking" body in
    check bool "default leaves adaptive choice to the provider" true
      (thinking (body (config ())) = `Null);
    List.iter
      (fun effort ->
        let cfg = config ~enable_thinking:false ?reasoning_effort:effort () in
        check bool "lowest mode is between_tools on completion" true
          (thinking (body cfg) = `Assoc [ "type", `String "between_tools" ]);
        let count = Backend.build_count_tokens_request ~config:cfg ~messages ()
          |> Yojson.Safe.from_string in
        check bool "token count shares the lowest thinking mode" true
          (thinking count = `Assoc [ "type", `String "between_tools" ]);
        check (option string) "explicit effort survives with between_tools"
          (Option.map Effort.to_string effort)
          (match Yojson.Safe.Util.member "output_config" (body cfg) with
           | `Null -> None
           | output -> Yojson.Safe.Util.(output |> member "effort" |> to_string_option)))
      [ None; Some Effort.Low; Some Medium; Some High ];
    List.iter
      (fun effort ->
        let cfg = config ~enable_thinking:false ~reasoning_effort:effort () in
        List.iter
          (fun build ->
            match build ~config:cfg ~messages () with
            | (_ : string) -> fail "between_tools admitted unsupported effort"
            | exception Invalid_argument _ -> ())
          [ (fun ~config ~messages () -> Backend.build_request ~config ~messages ())
          ; (fun ~config ~messages () -> Backend.build_count_tokens_request ~config ~messages ())
          ];
        check bool "higher efforts remain available with adaptive thinking" true
          (is_adaptive_with_drop_block
             (thinking (body (config ~enable_thinking:true ~reasoning_effort:effort ())))))
      [ Effort.XHigh; Max ])
;;

(* The effort ladders are written out as literals rather than read back from the
   row under test: a comparison that sources both sides from the catalog passes
   whatever the catalog happens to say, including a row that admits nothing. *)
let subscription_model_efforts =
  [ None, "claude-opus-5-6", [ "low"; "medium"; "high"; "xhigh"; "max" ]
  ; None, "claude-sonnet-5-6", [ "low"; "medium"; "high"; "xhigh"; "max" ]
    (* Probed on /v1/responses 2026-09-07: sol, terra and luna each answer 400
       for "minimal" -- the message names the model -- and 200 for none, low,
       medium, high, xhigh and max. The list this replaces came from the
       2026-06-29 gpt-5.1 reference and was wrong at both ends. These observations
       belong to the Responses provider, not the separate bare model rows. *)
  ; Some "openai-responses", "gpt-5.6-sol", [ "none"; "low"; "medium"; "high"; "xhigh"; "max" ]
  ; Some "openai-responses", "gpt-5.6-terra", [ "none"; "low"; "medium"; "high"; "xhigh"; "max" ]
  ; Some "openai-responses", "gpt-5.6-luna", [ "none"; "low"; "medium"; "high"; "xhigh"; "max" ]
  ; Some "openai-responses", "gpt-6-sol", [ "none"; "low"; "medium"; "high"; "xhigh"; "max" ]
  ; Some "openai-responses", "gpt-6-astra", [ "low"; "medium"; "high"; "xhigh"; "max" ]
  ; Some "openai-responses", "gpt-6.3-astra", [ "low"; "medium"; "high"; "xhigh"; "max" ]
    (* These bare rows belong to HTTP request capability validation.
       Native Codex model/effort admission reads the client's advertisement;
       native Claude uses its own CLI vocabulary. Neither consults these
       unrelated HTTP ladders to choose its requested effort. *)
  ; None, "gpt-6.2-sol", [ "low"; "medium"; "high"; "xhigh"; "max"; "ultra" ]
  ; None, "gpt-6.3-astra", [ "low"; "medium"; "high" ]
    (* Probed on /v1/responses 2026-09-23: sol and luna answer 400 for
       "minimal" with "Supported values are: 'none', 'low', 'medium', 'high',
       'xhigh', and 'max'". Opus 5.5's ladder is the platform model page's
       effort parameter set (checked 2026-09-23), as the other Claude rows. *)
  ; None, "claude-opus-5-5", [ "low"; "medium"; "high"; "xhigh"; "max" ]
  ; None, "claude-sonnet-5-5", [ "low"; "medium"; "high"; "xhigh"; "max" ]
  ; None, "claude-haiku-5-5", [ "low"; "medium"; "high"; "xhigh"; "max" ]
  ; None, "gemini-4-neon", [ "low"; "medium"; "high"; "xhigh" ]
  ; None, "gemini-4-hydrogen", [ "low"; "medium"; "high"; "xhigh" ]
  ; None, "gemini-4-carbon", [ "low"; "medium"; "high" ]
  ; None, "gemini-4-argon", [ "low"; "medium"; "high" ]
  ; None, "gemini-3.8-flash", [ "low"; "medium"; "high" ]
  ; None, "gemini-3.7-flash", [ "low"; "medium"; "high" ]
  ; None, "gemini-3.6-flash", [ "minimal"; "low"; "medium"; "high" ]
  ]
;;

let test_subscription_models_admit_their_reasoning_efforts () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog
      ~suite:"subscription model efforts"
  in
  List.iter
    (fun (provider_name, model_id, expected) ->
       let entry =
         match provider_name with
         | None -> Model_catalog.lookup catalog (Llm_provider.Model_identifiers.Model_id.of_string_exn model_id)
         | Some provider_name -> lookup_for_provider catalog ~provider_name
             ~model_id:(Llm_provider.Model_identifiers.Model_id.of_string_exn model_id)
       in
       match entry with
       | None -> failf "%s resolves to no catalog row" model_id
       | Some (entry : Model_catalog.model_entry) ->
         check
           (option (list string))
           (Printf.sprintf "%s admits its declared reasoning efforts" model_id)
           (Some expected)
           (effort_words entry))
    subscription_model_efforts
;;

let test_responses_sol_rejects_codex_only_ultra () =
  let module Config = Llm_provider.Provider_config in
  let module Effort = Llm_provider.Reasoning_effort in
  let catalog = Model_catalog_test_support.load_repo_model_catalog ~suite:"Responses Sol effort" in
  with_clean_model_catalog_override (fun () ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog))));
    let config effort = Config.make ~kind:OpenAI_compat
      ~provider_id:"openai-responses" ~model_id:"gpt-6-sol"
      ~base_url:"https://api.openai.com/v1" ~reasoning_effort:effort () in
    check bool "Responses Sol accepts its maximum supported effort" true
      (Result.is_ok (Config.validate_reasoning_effort_request_typed (config Effort.Max)));
    (match Config.validate_reasoning_effort_request_typed (config Effort.Ultra) with
     | Error (Config.Unsupported_reasoning_effort { effort = Effort.Ultra; accepted; _ }) ->
         check bool "Responses Sol refusal retains Max in the admitted ladder" true
           (List.mem Effort.Max accepted);
         check bool "Responses Sol does not admit Codex Ultra" false
           (List.mem Effort.Ultra accepted)
     | Error rejection -> fail (Config.reasoning_effort_request_rejection_to_message rejection)
     | Ok () -> fail "Responses Sol must refuse Ultra before provider dispatch");
    check (option int) "scoped Sol keeps the full context window"
      (Some 1050000) (Config.context_window (config Effort.Max)))
;;

(* Cache pricing the fleet's Anthropic rows have to carry: [Pricing.estimate_cost]
   returns [Incomplete] when a usage record reports cache tokens the row prices
   with no multiplier, and [annotate_usage_cost] then leaves [cost_usd] at None.
   A row that prices only input and output therefore records no cost at all for
   a cached turn, which is every turn once a system prompt is cached.

   The list covers the Anthropic models masc runs. The Mythos rows are left out
   because they are not part of that set; they carry the same gap, and Mythos
   5.1 shares Fable 5.1's 0.025x cache read, so a row of its own comes with
   whichever change starts running them. Haiku 5.5 is tested separately below
   together with its 100K long-context pricing tier and tier-invariant cache
   multipliers.

   The middle number is the one-hour write the claude provider accepts
   ([supports_extended_cache_ttl]): every model on the pricing table charges
   2x base input for it (checked 2026-11-20). *)
let anthropic_cache_pricing_rows =
  [ "claude-opus-5-6", 1.25, 2.0, 0.05
  ; "claude-sonnet-5-6", 1.25, 2.0, 0.05
  ; "claude-opus-5-5", 1.25, 2.0, 0.05
  ; "claude-sonnet-5", 1.25, 2.0, 0.1
  ; "claude-sonnet-5-5", 1.25, 2.0, 0.05
  ; "claude-fable-5", 1.25, 2.0, 0.1
  ; "claude-fable-5-1", 1.25, 2.0, 0.025
  ; "claude-fable-5-2", 1.25, 2.0, 0.025
  ]
;;

let test_anthropic_rows_price_cache_tokens () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"anthropic cache pricing"
  in
  List.iter
    (fun (model_id, expected_write, expected_hour_write, expected_read) ->
       match Model_catalog.lookup catalog (Llm_provider.Model_identifiers.Model_id.of_string_exn model_id) with
       | None -> failf "%s resolves to no catalog row" model_id
       | Some (entry : Model_catalog.model_entry) ->
         check
           (option (float 0.0001))
           (Printf.sprintf "%s prices cache writes" model_id)
           (Some expected_write)
           entry.cache_write_multiplier;
         check
           (option (float 0.0001))
           (Printf.sprintf "%s prices one-hour cache writes" model_id)
           (Some expected_hour_write)
           entry.cache_write_1h_multiplier;
         check
           (option (float 0.0001))
           (Printf.sprintf "%s prices cache reads" model_id)
           (Some expected_read)
           entry.cache_read_multiplier)
    anthropic_cache_pricing_rows
;;

let test_openai_rows_price_12h_cache_writes () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"OpenAI 12h cache pricing"
  in
  let check provider model_id =
    let entry =
      match provider with
      | Some provider ->
        Model_catalog.lookup_for_provider_reference catalog
          ~provider:(Model_catalog.Declared_provider provider)
          ~model_id:(Llm_provider.Model_identifiers.Model_id.of_string_exn model_id)
      | None ->
        Model_catalog.lookup catalog
          (Llm_provider.Model_identifiers.Model_id.of_string_exn model_id)
    in
    match entry with
    | None -> failf "%s resolves to no catalog row" model_id
    | Some (entry : Model_catalog.model_entry) ->
      check (option (float 0.0001)) (model_id ^ " prices 12h writes")
        (Some 2.5) entry.cache_write_12h_multiplier
  in
  List.iter (fun (provider, model_id) -> check provider model_id)
    [ None, "gpt-6.2-sol"
    ; None, "gpt-6.3-astra"
    ; Some "openai-responses", "gpt-5.6-luna"
    ; Some "openai-responses", "gpt-6-astra"
    ; Some "openai-responses", "gpt-6.2-sol"
    ; Some "openai-responses", "gpt-6.2-astra"
    ; Some "openai-responses", "gpt-6.3-astra"
    ];
  List.iter
    (fun (model_id, expected_input, expected_output) ->
      match
        Model_catalog.lookup_for_provider_reference catalog
          ~provider:(Model_catalog.Declared_provider "openai-responses")
          ~model_id:(Llm_provider.Model_identifiers.Model_id.of_string_exn model_id)
      with
      | None -> failf "%s has no long-context declaration" model_id
      | Some (entry : Model_catalog.model_entry) ->
        (match entry.long_context with
         | Some tier ->
           Alcotest.check int (model_id ^ " long threshold") 272_000 tier.threshold_tokens;
           Alcotest.check (float 0.0001) (model_id ^ " long input") expected_input tier.input_per_million;
           Alcotest.check (float 0.0001) (model_id ^ " long output") expected_output tier.output_per_million
         | None -> failf "%s has no long-context tier" model_id))
    [ "gpt-6.2-sol", 4.0, 15.0
    ; "gpt-6.2-astra", 16.0, 60.0
    ; "gpt-6.3-astra", 16.0, 60.0
    ];
  match
    Model_catalog.lookup_for_provider_reference catalog
      ~provider:(Model_catalog.Declared_provider "openrouter")
      ~model_id:(Llm_provider.Model_identifiers.Model_id.of_string_exn "openai/gpt-5.6-sol")
  with
  | None -> fail "openrouter gpt-5.6-sol resolves to no catalog row"
  | Some (entry : Model_catalog.model_entry) ->
    Alcotest.check (option (float 0.0001)) "OpenRouter 12h support is not invented"
      None entry.cache_write_12h_multiplier
;;

(* The cache outcome projection judges an expiry only against a declared
   lifetime. The claude provider declares the documented five minutes
   (checked 2026-11-20). The field takes only a positive number of seconds. *)
(* Gemini counts cached tokens inside [promptTokenCount], so a turn of 1M
   prompt tokens with 800K served from the implicit cache pays the input rate
   on 200K, the cached rate (0.1x) on 800K, and the output rate on thoughts and
   answer together: 0.15 + 0.06 + 0.375 = 0.585 USD at the 3.8 Flash
   introductory price (aistudio.google.com/docs/pricing, read 2026-11-25). *)
let test_gemini_3_8_flash_prices_cached_turn () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"gemini 3.8 flash pricing"
  in
  let model_id = "gemini-3.8-flash" in
  match
    Model_catalog.lookup catalog
      (Llm_provider.Model_identifiers.Model_id.of_string_exn model_id)
  with
  | None -> failf "%s resolves to no catalog row" model_id
  | Some (entry : Model_catalog.model_entry) ->
    (match entry.input_per_million, entry.output_per_million with
     | None, _ | _, None -> failf "%s states no input and output price" model_id
     | Some input_per_million, Some output_per_million ->
       let pricing : Llm_provider.Pricing.pricing =
         { input_per_million
         ; output_per_million
         ; cache_write_multiplier = entry.cache_write_multiplier
         ; long_context = None
         ; cache_write_1h_multiplier = entry.cache_write_1h_multiplier
         ; cache_write_12h_multiplier = entry.cache_write_12h_multiplier
         ; cache_read_multiplier = entry.cache_read_multiplier
         }
       in
       (match
          Llm_provider.Pricing.estimate_cost
            ~pricing
            ~cache_writes:Llm_provider.Pricing.Provider_default
            ~input_tokens:1_000_000
            ~output_tokens:100_000
            ~cache_read_input_tokens:800_000
            ()
        with
        | Llm_provider.Pricing.Estimated usd ->
          check (float 0.000001) "cached Gemini turn cost" 0.585 usd
        | Llm_provider.Pricing.Incomplete _ ->
          fail "gemini-3.8-flash leaves a cache component unpriced"))
;;

let test_provider_default_cache_lifetime () =
  let repo =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"default cache lifetime"
  in
  let lifetime_of id catalog =
    Model_catalog.provider_entries catalog
    |> List.filter_map (fun (entry : Model_catalog.provider_entry) ->
      if String.equal entry.id id then Some entry.default_cache_ttl_s else None)
  in
  check bool "claude keeps a write that names no lifetime for five minutes" true
    (lifetime_of "claude" repo = [ Some 300.0 ]);
  let declared value =
    Model_catalog.of_toml_string ~source:"default cache lifetime fixture"
      (Printf.sprintf {|[[providers]]
id = "fixture-provider"
kind = "anthropic"
capabilities_base = "anthropic"
base_url = "https://fixture.invalid"
request_path = "/v1/messages"
auth = "none"
%s
|} value)
    |> Result.map (lifetime_of "fixture-provider")
  in
  check bool "an undeclared lifetime stays undeclared" true (declared "" = Ok [ None ]);
  check bool "a declared lifetime reads as seconds" true
    (declared "default_cache_ttl_s = 300.0" = Ok [ Some 300.0 ]);
  check bool "a zero lifetime is refused" true
    (declared "default_cache_ttl_s = 0.0"
     = Error
         "provider entry \"fixture-provider\" field \"default_cache_ttl_s\" must be finite and greater than zero");
  check bool "a string lifetime is refused" true
    (declared "default_cache_ttl_s = \"300\""
     = Error "provider entry \"fixture-provider\" field \"default_cache_ttl_s\" expected float")
;;

let test_provider_default_cache_retention () =
  let given catalog =
    Model_catalog.provider_entries catalog
    |> List.filter_map (fun (entry : Model_catalog.provider_entry) ->
      Option.map
        (fun retention -> entry.id, Capability_vocab.cache_retention_to_string retention)
        entry.default_cache_retention)
    |> List.sort compare
  in
  check (list (pair string string)) "Kimi Code is asked to keep its cache for an hour"
    [ "kimi_coding", "1h"; "kimi_coding_anthropic", "1h" ]
    (given
       (Model_catalog_test_support.load_repo_model_catalog ~suite:"default cache retention"));
  let row label expected fields =
    check (result (list (pair string string)) string) label expected
      (Model_catalog.of_toml_string ~source:"default cache retention fixture"
         (Printf.sprintf {|[[providers]]
id = "fixture"
kind = "openai_compat"
capabilities_base = "openai_chat"
base_url = "https://fixture.invalid"
request_path = "/v1/chat/completions"
auth = "none"
%s
|} (String.concat "\n" fields))
       |> Result.map given)
  in
  let extended = "supports_extended_cache_ttl = true" in
  let responses = "supports_prompt_cache_retention = true" in
  let default value = Printf.sprintf "default_cache_retention = %S" value in
  row "a row that gives none" (Ok []) [ extended ];
  row "an hour" (Ok [ "fixture", "1h" ]) [ extended; default "1h" ];
  row "a day" (Ok [ "fixture", "24h" ]) [ responses; default "24h" ];
  row "an hour from a provider that documents only the other kind"
    (Error
       "provider entry \"fixture\" field \"default_cache_retention\" is \"1h\", which needs supports_extended_cache_ttl = true")
    [ responses; default "1h" ];
  row "a day from a provider that documents only the other kind"
    (Error
       "provider entry \"fixture\" field \"default_cache_retention\" is \"24h\", which needs supports_prompt_cache_retention = true")
    [ extended; default "24h" ];
  row "a lifetime no provider has"
    (Error
       "provider entry \"fixture\" field \"default_cache_retention\" has unknown value \"2h\" (canonical: 5m, 1h, in_memory, 24h)")
    [ extended; default "2h" ]
;;

(* What the Messages API answered for each model on 2026-10-08, except
   claude-fable-5-2: no call was made for it, so its row follows its model page
   and thinking guide (checked 2026-11-13). A sampling parameter with a
   non-default value came back 400 on every one of them, so a row has to keep
   all three off the wire. Forced tool use -- tool_choice "any" or a named
   tool -- came back 400 on the rows marked false and 200 on the rest. The
   flags are read through the resolved capabilities, the way a request is
   checked, so a 5.5 or 5.1 id that fell back to the shorter row would show
   here. *)
let claude_rows_forced_tool_choice =
  [ "claude-opus-5-6", false
  ; "claude-sonnet-5-6", false
  ; "claude-opus-5-5", false
  ; "claude-sonnet-5", true
  ; "claude-sonnet-5-5", false
  ; "claude-fable-5", true
  ; "claude-fable-5-1", false
  ; "claude-fable-5-2", false
  ; "claude-haiku-5-5", true
  ]
;;

let test_claude_rows_keep_sampling_parameters_off_the_wire () =
  let module Backend = Llm_provider.Backend_anthropic in
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"Claude sampling"
  in
  with_clean_model_catalog_override (fun () ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog))));
    let messages = [ Llm_provider.Types.make_message ~role:User [ Text "hello" ] ] in
    List.iter
      (fun (model_id, _) ->
         let config =
           Llm_provider.Provider_config.make
             ~kind:Anthropic ~model_id
             ~base_url:"https://api.anthropic.com" ~max_tokens:1024
             ~temperature:0.2 ~top_p:0.5 ~top_k:40 ()
         in
         let body = Backend.build_request ~config ~messages () |> Yojson.Safe.from_string in
         List.iter
           (fun field ->
              check bool
                (Printf.sprintf "%s does not send %s" model_id field)
                true
                (Yojson.Safe.Util.member field body = `Null))
           [ "temperature"; "top_p"; "top_k" ];
         check (option bool)
           (model_id ^ " does not offer top_k")
           (Some false)
           (Option.map
              (fun (caps : Capabilities.capabilities) -> caps.supports_top_k)
              (Capabilities.for_model_id model_id)))
      claude_rows_forced_tool_choice)
;;

let test_claude_rows_state_forced_tool_choice_as_the_api_takes_it () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"Claude tool_choice"
  in
  with_clean_model_catalog_override (fun () ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog))));
    List.iter
      (fun (model_id, accepted) ->
         match Capabilities.for_model_id model_id with
         | None -> failf "%s resolves to no capabilities" model_id
         | Some (caps : Capabilities.capabilities) ->
           check bool
             (model_id ^ " required tool_choice")
             accepted
             caps.supports_required_tool_choice;
           check bool
             (model_id ^ " named tool_choice")
             accepted
             caps.supports_named_tool_choice)
      claude_rows_forced_tool_choice)
;;

let test_load_default_catalog () =
  let expected =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"model catalog default"
  in
  match Model_catalog.load_default () with
  | Error msg -> failf "default model catalog should load: %s" msg
  | Ok catalog ->
    check
      bool
      "embedded default is exactly the AGENT_CORE models.toml catalog"
      true
      (Model_catalog.model_entries expected = Model_catalog.model_entries catalog
       && Model_catalog.provider_entries expected = Model_catalog.provider_entries catalog
      )
;;

let test_ollama_cloud_v1_vendor_rows_preserve_probe_truth () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog
      ~suite:"Ollama Cloud v1 vendor rows"
  in
  let entries = Model_catalog.model_entries catalog in
  List.iter
    (fun model_id ->
       let matches =
         List.filter
           (fun (entry : Model_catalog.model_entry) ->
              String.equal
                (Llm_provider.Model_identifiers.Model_id.to_string entry.model_id)
                model_id
              && entry.provider_name = Some "ollama_cloud")
           entries
       in
       match matches with
       | [ entry ] ->
         check
           (option string)
           (model_id ^ " capability base")
           (Some "ollama_cloud")
           (Option.map Llm_provider.Capability_preset.to_string entry.base_label);
         check
           (option int)
           (model_id ^ " context")
           (Some 262_144)
           entry.max_context_tokens;
         check (option bool) (model_id ^ " tools") (Some true) entry.supports_tools;
         check
           (option bool)
           (model_id ^ " reasoning")
           (Some true)
           entry.supports_reasoning;
         (* The row states no thinking control of its own. It used to, and the
            value it stated was a wire: ollama_cloud is reachable over both
            the native /api/chat and the OpenAI-compatible /v1, and a row
            cannot know which one a deployment points it at. The wire now
            selects the base at resolution time, so an undeclared field here
            is the row saying the right thing rather than staying silent. *)
         check
           bool
           (model_id ^ " leaves the thinking control to the wire")
           true
           (entry.thinking_control_format = None);
         check
           (option bool)
           (model_id ^ " json mode")
           (Some true)
           entry.supports_response_format_json;
         check
           (option bool)
           (model_id ^ " no native schema guarantee")
           (Some false)
           entry.supports_structured_output;
         check
           (option bool)
           (model_id ^ " image input")
           (Some true)
           entry.supports_image_input;
         check
           (option bool)
           (model_id ^ " native streaming")
           (Some true)
           entry.supports_native_streaming
       | [] -> failf "missing ollama_cloud/%s catalog row" model_id
       | _ -> failf "duplicate ollama_cloud/%s catalog rows" model_id)
    [ "gemma4:31b-cloud" ]
;;

(* No ollama_cloud row states a thinking control of its own.

   The value such a row would state is a wire, and this provider is reachable
   over two ([[providers]] identity_kinds = ["ollama", "openai_compat"]). A row
   cannot know which one a deployment points it at, so a row that states one is
   guessing, and the guess is wrong for every deployment on the other wire.
   [capabilities_base_by_identity_kind] answers instead, at resolution time.

   Before that existed the same declaration was edited five times in five
   weeks, each edit correct for the row it touched and each leaving the class
   open — 17 rows saying ollama_think (unencodable on /v1) and 8 hand-corrected
   to "none" (which claims a control does not exist when one does). This is the
   ratchet against that returning: adding a row is fine, adding a wire to a row
   is not.

   Rows that declare supports_reasoning = false keep their own declaration. A
   model that does not reason has no control on either wire, so nothing about
   the wire is being guessed. *)
let test_no_ollama_cloud_row_states_a_wire () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog
      ~suite:"Ollama Cloud rows leave the wire to the provider"
  in
  let offenders =
    Model_catalog.model_entries catalog
    |> List.filter (fun (entry : Model_catalog.model_entry) ->
      match entry.provider_name with
      | Some "ollama_cloud" ->
        entry.supports_reasoning = Some true
        && Option.is_some entry.thinking_control_format
      | Some _ | None -> false)
    |> List.map (fun (entry : Model_catalog.model_entry) ->
           Llm_provider.Model_identifiers.Model_id.to_string entry.model_id)
    |> List.sort String.compare
  in
  check
    (list string)
    "no reasoning-capable ollama_cloud row states a thinking control"
    []
    offenders
;;

let test_in_memory_catalog_rejects_invalid_generated_input () =
  match
    Model_catalog.of_toml_string
      ~source:"invalid embedded candidate"
      "[[models]]\nmodel_id = \"broken\"\nsupports_tools = \"yes\""
  with
  | Error msg ->
    check
      string
      "invalid field is diagnosed"
      "model entry \"broken\" field \"supports_tools\" expected bool"
      msg
  | Ok _ -> fail "invalid in-memory catalog must fail validation"
;;

let test_global_loads_default_catalog_for_capabilities () =
  let expected =
    Model_catalog_test_support.load_repo_model_catalog
      ~suite:"model catalog default production path"
  in
  let model_id =
    first_model_id ~suite:"model catalog default production path" expected
  in
  with_clean_model_catalog_override (fun () ->
    match Capabilities.for_model_id model_id with
    | Some _ -> ()
    | None ->
      failf
        "Capabilities.for_model_id should resolve %S through embedded/default \
         Catalog_snapshot.current"
        model_id)
;;

let constraint_catalog ?expires_at ?rejected_from () =
  Printf.sprintf
    "[[models]]\n\
     model_id = \"evidence-model\"\n\
     provider_name = \"evidence-runtime\"\n\
     max_context_tokens = 1048576\n\
     serving_constraint_source_kind = \"probe\"\n\
     serving_constraint_source = \"probe://incident/2793\"\n\
     serving_constraint_checked_at_unix_s = 100\n\
     serving_constraint_confidence = \"high\"\n\
     %sserving_constraint_accepted_through_tokens = 524298\n\
     %s"
    (Option.fold
       ~none:""
       ~some:(Printf.sprintf "serving_constraint_expires_at_unix_s = %d\n")
       expires_at)
    (Option.fold
       ~none:""
       ~some:(Printf.sprintf "serving_constraint_rejected_from_tokens = %d\n")
       rejected_from)
;;

let parsed_constraint toml =
  match Model_catalog.of_toml_string ~source:"serving constraint fixture" toml with
  | Error message -> fail message
  | Ok catalog ->
    (match Model_catalog.model_entries catalog with
     | [ { Model_catalog.serving_constraint = Some constraint_; _ } ] -> constraint_
     | _ -> fail "expected exactly one model with one serving constraint")
;;

let test_serving_constraint_projects_exact_interval () =
  let constraint_ =
    parsed_constraint (constraint_catalog ~expires_at:200 ~rejected_from:524299 ())
  in
  check
    bool
    "accepted observation is admitted"
    true
    (Serving_constraint.admit ~now_unix_s:150 ~input_tokens:524298 constraint_ = Ok ());
  match Serving_constraint.admit ~now_unix_s:150 ~input_tokens:524299 constraint_ with
  | Error
      (Serving_constraint.Input_rejected
         { input_tokens = 524299; accepted_through = 524298; rejected_from = 524299 }) ->
    ()
  | Ok () | Error _ -> fail "rejected observation did not remain exact"
;;

let test_serving_constraint_stale_evidence_fails_closed () =
  let constraint_ =
    parsed_constraint (constraint_catalog ~expires_at:200 ~rejected_from:524299 ())
  in
  match Serving_constraint.check_evidence ~now_unix_s:200 constraint_ with
  | Error
      (Serving_constraint.Evidence_expired { now_unix_s = 200; expires_at_unix_s = 200 })
    -> ()
  | Ok () | Error _ -> fail "expired serving evidence was accepted"
;;

let test_probe_serving_constraint_requires_expiry () =
  match
    Serving_constraint.make
      ~source_kind:Serving_constraint.Probe
      ~source_ref:"probe://incident/2793"
      ~checked_at_unix_s:100
      ~confidence:Serving_constraint.Medium
      ~accepted_through:524298
      ~rejected_from:524299
      ()
  with
  | Error Serving_constraint.Missing_probe_expiry -> ()
  | Error _ | Ok _ -> fail "probe evidence without explicit expiry was accepted"
;;

let test_catalog_only_runtime_projects_serving_constraint () =
  let catalog =
    Model_catalog.of_toml_string
      ~source:"catalog-only serving constraint fixture"
      (constraint_catalog ~expires_at:200 ~rejected_from:524299 ())
    |> Result.get_ok
  in
  with_clean_model_catalog_override (fun () ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog))));
    match
      Agent_core_test_deps.capabilities_at
        ~provider:(Llm_provider.Model_catalog.Declared_provider "evidence-runtime")
        "evidence-model"
    with
    | Some { Capabilities.serving_constraint = Some constraint_; _ } ->
      check
        int
        "resolved runtime preserves observed acceptance"
        524298
        constraint_.Serving_constraint.observation.accepted_through
    | Some _ | None -> fail "catalog-only normal runtime lost its serving constraint")
;;

let test_serving_constraint_partial_group_fails_closed () =
  match
    Model_catalog.of_toml_string
      ~source:"partial serving constraint fixture"
      "[[models]]\n\
       model_id = \"partial-evidence\"\n\
       serving_constraint_source_kind = \"probe\"\n\
       serving_constraint_accepted_through_tokens = 524298\n"
  with
  | Error message ->
    check
      bool
      "diagnostic identifies the grouped declaration"
      true
      (String.starts_with ~prefix:"model entry \"partial-evidence\"" message)
  | Ok _ -> fail "partial serving-constraint declaration must fail closed"
;;

(* A Terminal-Bench trial on kimi_coding.kimi-for-coding (2026-09-23T19:15Z)
   ended its first turn on HTTP 400 "invalid temperature: only 1 is allowed
   for this model": the keeper default 0.4 reached the wire because the
   provider-scoped row, which a runtime lookup reads instead of the bare row,
   declared no fixed sampling. The endpoint fixes temperature for every model
   on this plan, so the request must leave it out, thinking on or off. *)
let test_kimi_coding_rows_leave_temperature_out () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"kimi coding sampling"
  in
  with_clean_model_catalog_override (fun () ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog))));
    List.iter
      (fun model_id ->
        match
          Agent_core_test_deps.capabilities_at
            ~provider:(Llm_provider.Model_catalog.Declared_provider "kimi_coding")
            model_id
        with
        | None -> fail ("kimi_coding resolves no capabilities for " ^ model_id)
        | Some caps ->
          let dialect = Llm_provider.Reasoning_dialect.of_capabilities caps in
          List.iter
            (fun enable_thinking ->
              check
                bool
                (Printf.sprintf
                   "kimi_coding.%s omits temperature (enable_thinking=%s)"
                   model_id
                   (match enable_thinking with
                    | None -> "unset"
                    | Some b -> string_of_bool b))
                true
                (Llm_provider.Reasoning_dialect.ignores_sampling_param
                   dialect
                   ~enable_thinking
                   Capabilities.Temperature))
            [ None; Some true; Some false ])
      [ "kimi-for-coding"; "k3"; "k3-256k"; "k3.2-flash" ])
;;

(* Expected declarations from the admitted OpenRouter rows. Historical wire
   observations are retained in evidence/task-openrouter-support/ and
   evidence/task-openrouter-new-models/. The October 28 bindings bundle
   records the exact replacement ids and disabled-reasoning probes, but no
   listing evidence for the 393216 output ceiling. The November 1 selected
   listing in evidence/2026-11-01-official-client-audit/ records both ids,
   windows and output ceilings; it is metadata, not a generation limit test.
   Provider-scoped lookup is exact, so each row is checked on its own. *)
let openrouter_rows =
  (* id, context, max output, input $/1M, output $/1M, image input *)
  [ "anthropic/claude-opus-5", 1_000_000, 128_000, 5.0, 25.0, None
  ; "anthropic/claude-sonnet-5", 1_000_000, 128_000, 2.0, 10.0, None
  ; "openai/gpt-5.5", 1_050_000, 128_000, 5.0, 30.0, None
  ; "openai/gpt-5.6-sol", 1_050_000, 128_000, 4.0, 20.0, None
  ; "google/gemini-3.8-flash", 1_048_576, 65_536, 0.75, 3.75, None
  ; "x-ai/grok-4.6", 500_000, 450_000, 2.0, 6.0, None
  ; "moonshotai/kimi-k3", 1_048_576, 943_718, 3.0, 15.0, None
  ; "z-ai/glm-5.3-flash", 1_310_720, 131_072, 0.075, 0.25, None
  ; "z-ai/glm-5.3", 1_310_720, 943_718, 1.4, 4.4, Some false
  ; "deepseek/deepseek-v4.1-flash-1214", 1_048_576, 393_216, 0.1, 0.4, None
  ; "deepseek/deepseek-v4.1-flash-1017", 1_048_576, 393_216, 0.3, 1.2, None
  ; "deepseek/deepseek-v4-flash", 1_048_576, 384_000, 0.088606, 0.177212, Some false
  ; "deepseek/deepseek-v4-pro", 1_048_576, 384_000, 0.95526, 1.91052, Some false
  ; "qwen/qwen3.8-max-0902", 1_000_000, 131_072, 2.0, 6.0, None
  ; "anthropic/claude-fable-5.1", 1_000_000, 128_000, 10.0, 50.0, None
  ; "openai/gpt-6-astra", 1_050_000, 128_000, 10.0, 50.0, None
  ; "openai/gpt-5.6-terra", 1_050_000, 128_000, 2.0, 12.0, None
  ; "openai/gpt-5.6-luna", 1_050_000, 128_000, 0.2, 1.2, None
  ; "google/gemini-3.1-pro-preview", 1_048_576, 65_536, 2.0, 12.0, None
  ; "x-ai/grok-4.7", 500_000, 450_000, 1.6, 4.8, None
  ; "qwen/qwen3.8-flash", 1_000_000, 131_072, 0.15, 0.47, None
  ; "z-ai/glm-5.3-flashx", 1_048_576, 131_072, 0.37, 1.25, None
  ; "nvidia/nemotron-3.5-super-vl:free", 1_000_000, 131_072, 0.0, 0.0, None
  ]
;;

let openrouter_entry entries model_id =
  match
    List.filter
      (fun (entry : Model_catalog.model_entry) ->
         String.equal
           (Llm_provider.Model_identifiers.Model_id.to_string entry.model_id)
           model_id
         && entry.provider_name = Some "openrouter")
      entries
  with
  | [ entry ] -> entry
  | [] -> Alcotest.failf "no openrouter row for %s" model_id
  | _ :: _ :: _ -> Alcotest.failf "duplicate openrouter rows for %s" model_id
;;

let test_openrouter_rows_preserve_probe_truth () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"OpenRouter rows"
  in
  let entries = Model_catalog.model_entries catalog in
  List.iter
    (fun (model_id, context, max_output, price_in, price_out, image_input) ->
       let entry = openrouter_entry entries model_id in
       check
         (option string)
         (model_id ^ " capability base")
         (Some "openai_chat_extended")
         (Option.map Llm_provider.Capability_preset.to_string entry.base_label);
       check (option int) (model_id ^ " context") (Some context) entry.max_context_tokens;
       check
         (option int)
         (model_id ^ " max output")
         (Some max_output)
         entry.max_output_tokens;
       check
         (option (float 1e-9))
         (model_id ^ " input price")
         (Some price_in)
         entry.input_per_million;
       check
         (option (float 1e-9))
         (model_id ^ " output price")
         (Some price_out)
         entry.output_per_million;
       (* The gateway mirrors reasoning into reasoning_details[] on every one
          of these models, and gpt-5.5 puts its only reasoning artifact there
          with delta.reasoning = null. A row declaring plain "delta:reasoning"
          would read that null and drop the item. *)
       check bool (model_id ^ " reasoning stream") true
         (entry.reasoning_streaming_format
          = Some (Capability_vocab.Delta_reasoning_field_and_details "reasoning"));
       check bool (model_id ^ " reasoning output") true
         (entry.reasoning_output_format = Some Capability_vocab.Split_reasoning_fields);
       check bool (model_id ^ " reasoning replay") true
         (entry.reasoning_replay
          = Some Capability_vocab.Force_drop_without_tool_preserve_with_tool);
       check
         (option bool)
         (model_id ^ " image input")
         image_input
         entry.supports_image_input)
    openrouter_rows
;;

(* Rows that lower a claim the openai_chat_extended base makes. The tool_choice
   pair is a wire measurement; the modality trio is the gateway's own input
   list. Left at the base value each one would be a false claim. *)
let test_openrouter_rows_lower_contradicted_base_claims () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"OpenRouter overrides"
  in
  let entries = Model_catalog.model_entries catalog in
  List.iter
    (fun model_id ->
       let entry = openrouter_entry entries model_id in
       check
         (option bool)
         (model_id ^ " refuses required tool choice")
         (Some false)
         entry.supports_required_tool_choice;
       check
         (option bool)
         (model_id ^ " refuses named tool choice")
         (Some false)
         entry.supports_named_tool_choice)
    [ "anthropic/claude-fable-5.1"; "qwen/qwen3.8-flash" ];
  check
    (option bool)
    "glm-5.3-flashx is not offered structured_outputs"
    (Some false)
    (openrouter_entry entries "z-ai/glm-5.3-flashx").supports_structured_output;
  let qwen = openrouter_entry entries "qwen/qwen3.8-max-0902" in
  check
    (option bool)
    "qwen refuses required tool choice"
    (Some false)
    qwen.supports_required_tool_choice;
  check
    (option bool)
    "qwen refuses named tool choice"
    (Some false)
    qwen.supports_named_tool_choice;
  List.iter
    (fun model_id ->
       let entry = openrouter_entry entries model_id in
       check
         (option bool)
         (model_id ^ " is text-only")
         (Some false)
         entry.supports_multimodal_inputs)
    [ "z-ai/glm-5.3"; "deepseek/deepseek-v4-flash"; "deepseek/deepseek-v4-pro" ]
;;

(* The effort ladder is the difference between a thinking turn and an
   Undeclared_reasoning_effort_capability, and five endpoints refuse the
   disable rung outright, so the split is measured rung by rung rather than
   assumed uniform (probe7-*, 12 models x 7 rungs, 2026-09-10). *)
let openrouter_effort_ladders =
  let with_disable =
    [ "none"; "minimal"; "low"; "medium"; "high"; "xhigh"; "max" ]
  in
  let without_disable = [ "minimal"; "low"; "medium"; "high"; "xhigh"; "max" ] in
  List.map
    (fun model_id -> model_id, without_disable)
    [ "google/gemini-3.8-flash"
    ; "x-ai/grok-4.6"
    ; "z-ai/glm-5.3"
    ; "z-ai/glm-5.3-flash"
    ; "qwen/qwen3.8-max-0902"
    ; "anthropic/claude-fable-5.1"
    ; "openai/gpt-6-astra"
    ; "google/gemini-3.1-pro-preview"
    ; "x-ai/grok-4.7"
    ; "z-ai/glm-5.3-flashx"
    (* Free-model admission probe: this endpoint refuses disabled reasoning. *)
    ; "liquid/lfm-2.5-2.6b:free"
    ]
  @ List.map
      (fun model_id -> model_id, with_disable)
      [ "anthropic/claude-opus-5"
      ; "anthropic/claude-sonnet-5"
      ; "openai/gpt-5.5"
      ; "openai/gpt-5.6-sol"
      ; "moonshotai/kimi-k3"
      ; "deepseek/deepseek-v4-flash"
      ; "deepseek/deepseek-v4-pro"
      ; "openai/gpt-5.6-terra"
      ; "openai/gpt-5.6-luna"
      ; "qwen/qwen3.8-flash"
      (* Free-model admission probes explicitly reported zero reasoning
         tokens for an accepted [none] request. *)
      ; "cohere/north-mini-code:free"
      ]
;;

(* The 2026-10-28 refresh measured only [none], basic output and one tool call
   (evidence/2026-10-28-openrouter-bindings/status.txt). It did not measure a
   seven-rung ladder for either id; do not transfer the old snapshot's probes. *)
let openrouter_disable_probe_rows =
  [ "deepseek/deepseek-v4.1-flash-1214"
  ; "deepseek/deepseek-v4.1-flash-1017"
  ; "nvidia/nemotron-3.5-super-vl:free"
  ]
;;

let test_openrouter_rows_retain_effort_evidence () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"OpenRouter efforts"
  in
  let entries = Model_catalog.model_entries catalog in
  let catalog_model_ids =
    List.filter_map
      (fun (entry : Model_catalog.model_entry) ->
         if entry.provider_name = Some "openrouter" then
           Some (Llm_provider.Model_identifiers.Model_id.to_string entry.model_id)
         else None)
      entries
  in
  check
    (list string)
    "every OpenRouter row has retained effort evidence for its exact id"
    (List.sort String.compare
       (List.map fst openrouter_effort_ladders @ openrouter_disable_probe_rows))
    (List.sort String.compare catalog_model_ids);
  List.iter
    (fun (model_id, expected) ->
       let entry = openrouter_entry entries model_id in
       check
         (option (list string))
         (model_id ^ " effort ladder")
         (Some expected)
         (effort_words entry))
    openrouter_effort_ladders;
  List.iter
    (fun model_id ->
       let entry = openrouter_entry entries model_id in
       check bool (model_id ^ " retains its disable control") true
         (entry.thinking_control_format = Some Capabilities.Reasoning_enabled
          || Option.exists (List.mem Llm_provider.Reasoning_effort.None_)
               entry.accepted_reasoning_efforts))
    openrouter_disable_probe_rows
;;

(* GET /api/v1/models, checked 2026-11-01: DeepSeek 1017 exposes four accepted
   efforts and default_enabled=true. Nemotron exposes neither depth selection
   nor a declared default. Its documented boolean control can enable or
   disable reasoning without inventing a categorical depth or default. *)
let test_openrouter_refreshed_efforts_reach_the_wire () =
  let module Config = Llm_provider.Provider_config in
  let module Effort = Llm_provider.Reasoning_effort in
  let boolean_field request =
    let open Yojson.Safe.Util in
    let reasoning = member "reasoning" request in
    if reasoning = `Null then None else reasoning |> member "enabled" |> to_bool_option
  in
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"OpenRouter effort wire"
  in
  with_clean_model_catalog_override (fun () ->
    Llm_provider.Catalog_snapshot.publish
      (Agent_core_test_deps.admit_catalogs ~models:(Some catalog));
    List.iter
      (fun (model_id, accepted, boolean_control) ->
         let config ?enable_thinking ?reasoning_effort () =
           Config.make ~kind:OpenAI_compat ~provider_id:"openrouter" ~model_id
             ~base_url:"https://openrouter.ai/api/v1" ~max_tokens:1024
             ?enable_thinking ?reasoning_effort ()
         in
         let body config =
           check bool (model_id ^ " request is admitted") true
             (Result.is_ok (Llm_provider.Complete_common.validate_all config));
           Llm_provider.Backend_openai.build_request ~config ~messages:[] ()
           |> Yojson.Safe.from_string
         in
         List.iter
           (fun effort ->
              let request = body (config ~reasoning_effort:effort ()) in
              check string (model_id ^ " encodes its accepted effort")
                (Effort.to_string effort)
                Yojson.Safe.Util.(request |> member "reasoning_effort" |> to_string))
           accepted;
         List.iter
           (fun effort ->
              let config = config ~reasoning_effort:effort () in
              (match Config.validate_reasoning_effort_request_typed config with
               | Error (Config.Unsupported_reasoning_effort { accepted = actual; _ }) ->
                   check (list string) (model_id ^ " refuses depth outside its contract")
                     (List.map Effort.to_string accepted) (List.map Effort.to_string actual)
               | Error rejection -> fail (Config.reasoning_effort_request_rejection_to_message rejection)
               | Ok () -> failf "%s admitted unsupported %s" model_id (Effort.to_string effort));
              check bool (model_id ^ " rejects before completion dispatch") true
                (Result.is_error (Llm_provider.Complete_common.validate_all config)))
           (List.filter (fun effort -> not (List.mem effort accepted)) Effort.all);
         let omitted = body (config ()) in
         check bool (model_id ^ " leaves omitted effort absent") false
           (List.mem_assoc "reasoning_effort" (Yojson.Safe.Util.to_assoc omitted));
         check bool (model_id ^ " leaves omitted boolean control absent") false
           (List.mem_assoc "reasoning" (Yojson.Safe.Util.to_assoc omitted));
         let enabled = body (config ~enable_thinking:true ()) in
         check bool (model_id ^ " enables without inventing a depth") false
           (List.mem_assoc "reasoning_effort" (Yojson.Safe.Util.to_assoc enabled));
         check (option bool) (model_id ^ " encodes explicit enable when required")
           (if boolean_control then Some true else None)
           (boolean_field enabled);
         let disabled = body (config ~enable_thinking:false
           ?reasoning_effort:(if boolean_control then None else Some Effort.High) ()) in
         check (option string) (model_id ^ " uses a categorical disable only on that wire")
           (if boolean_control then None else Some "none")
           Yojson.Safe.Util.(disabled |> member "reasoning_effort" |> to_string_option);
         check (option bool) (model_id ^ " encodes explicit boolean disable")
           (if boolean_control then Some false else None)
           (boolean_field disabled))
      [ "deepseek/deepseek-v4.1-flash-1214", [Effort.None_; Effort.Low; Effort.High; Effort.Max], false
      ; "deepseek/deepseek-v4.1-flash-1017", [Effort.None_; Effort.Low; Effort.High; Effort.Max], false
      ; "nvidia/nemotron-3.5-super-vl:free", [], true
      ])
;;

(* F422: the six single-value capability vocab parsers answered [""] with
   [Some <default>], so an empty string was the one unknown value that never
   failed closed. The [_of_string] assertions below fail on origin/main
   (they return [Some Default_reasoning_replay], [Some Assistant_tool_content_null],
   [Some Chat_max_tokens], [Some Rich_json_schema], [Some No_reasoning_output_format],
   [Some No_content_inline_reasoning]) and pass once the arms are deleted.

   The catalog half pins the boundary that already refuses an empty value:
   [parse_entry] checks the raw string against [Capability_vocab.*_values]
   before it is stored, so a catalog row with [tool_schema_conformance = ""]
   fails closed with the key named. Together the two halves say that an empty
   vocab value is unknown at every layer, not "the default" at one of them. *)
let test_empty_capability_vocab_value_is_rejected () =
  let rejects name parse =
    check bool (name ^ " rejects \"\"") true (Option.is_none (parse ""));
    check bool (name ^ " rejects whitespace") true (Option.is_none (parse "  "))
  in
  rejects "reasoning_replay" Capability_vocab.reasoning_replay_override_of_string;
  rejects
    "assistant_tool_content_format"
    Capability_vocab.assistant_tool_content_format_of_string;
  rejects "chat_output_budget_field" Capability_vocab.chat_output_budget_field_of_string;
  rejects
    "responses_system_prompt_carrier"
    Capability_vocab.responses_system_prompt_carrier_of_string;
  rejects "prompt_cache_wire" Capability_vocab.prompt_cache_wire_of_string;
  rejects "tool_schema_conformance" Capability_vocab.tool_schema_conformance_of_string;
  rejects "reasoning_output_format" Capability_vocab.reasoning_output_format_of_string;
  rejects "content_inline_reasoning" Capability_vocab.content_inline_reasoning_of_string;
  let toml =
    "[[models]]\nmodel_id = \"vocab-model\"\ntool_schema_conformance = \"\"\n"
  in
  let expected_reason =
    "model entry \"vocab-model\" field \"tool_schema_conformance\" has unknown value \
     \"\" (canonical: rich, conformant)"
  in
  match Model_catalog.of_toml_string ~source:"empty vocab value" toml with
  | Error message -> check string "strict loader names the key" expected_reason message
  | Ok _ -> fail "strict loader accepted tool_schema_conformance = \"\""
;;

let test_openrouter_and_haiku_5_5_cache_multipliers () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"cache multipliers"
  in
  let entries = Model_catalog.model_entries catalog in
  (* Verified OpenRouter cache pricing multipliers *)
  let check_or model_id exp_write exp_1h exp_read =
    let entry = openrouter_entry entries model_id in
    check
      (option (float 0.0001))
      (model_id ^ " cache_write_multiplier")
      exp_write
      entry.cache_write_multiplier;
    check
      (option (float 0.0001))
      (model_id ^ " cache_write_1h_multiplier")
      exp_1h
      entry.cache_write_1h_multiplier;
    check
      (option (float 0.0001))
      (model_id ^ " cache_read_multiplier")
      exp_read
      entry.cache_read_multiplier
  in
  check_or "anthropic/claude-opus-5" (Some 1.25) (Some 2.0) (Some 0.1);
  check_or "anthropic/claude-sonnet-5" (Some 1.25) (Some 2.0) (Some 0.1);
  check_or "anthropic/claude-fable-5.1" (Some 1.25) (Some 2.0) (Some 0.025);
  check_or "openai/gpt-5.6-sol" (Some 1.25) None (Some 0.1);
  check_or "google/gemini-3.8-flash" None None (Some 0.1);
  check_or "x-ai/grok-4.6" (Some 1.0) None (Some 0.25);
  check_or "qwen/qwen3.8-max-0902" None None (Some 0.125);
  check_or "deepseek/deepseek-v4.1-flash-1214" (Some 1.0) None (Some 0.02);
  check_or "deepseek/deepseek-v4.1-flash-1017" (Some 1.0) None None;
  check_or "moonshotai/kimi-k3" None None None;
  (* Direct Anthropic claude-haiku-5-5 declares 100K tiered input/output rates
     and tier-invariant cache multipliers. *)
  match
    Model_catalog.lookup
      catalog
      (Llm_provider.Model_identifiers.Model_id.of_string_exn "claude-haiku-5-5")
  with
  | None -> Alcotest.fail "claude-haiku-5-5 resolves to no catalog row"
  | Some entry ->
    check (option (float 0.0001)) "haiku-5-5 short input" (Some 0.1) entry.input_per_million;
    check (option (float 0.0001)) "haiku-5-5 short output" (Some 0.5) entry.output_per_million;
    (match entry.long_context with
     | Some tier ->
       check int "haiku-5-5 long threshold" 100_000 tier.threshold_tokens;
       check (option (float 0.0001)) "haiku-5-5 long input" (Some 0.5) (Some tier.input_per_million);
       check (option (float 0.0001)) "haiku-5-5 long output" (Some 2.5) (Some tier.output_per_million)
     | None -> fail "haiku-5-5 declares no long-context tier");
    check (option (float 0.0001)) "haiku-5-5 write" (Some 1.25) entry.cache_write_multiplier;
    check (option (float 0.0001)) "haiku-5-5 1h write" (Some 2.0) entry.cache_write_1h_multiplier;
    check (option (float 0.0001)) "haiku-5-5 read" (Some 0.1) entry.cache_read_multiplier
;;

let test_provider_cache_session_wire_declarations () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"cache_session_wire"
  in
  let snapshot =
    match Llm_provider.Catalog_snapshot.of_model_catalog (Some catalog) with
    | Ok s -> s
    | Error err -> Alcotest.fail (Llm_provider.Catalog_snapshot.error_to_string err)
  in
  let wire provider_id =
    Llm_provider.Catalog_snapshot.policy_provider snapshot provider_id
    |> Option.map (fun (_, provider) -> provider.Llm_provider.Model_catalog.cache_session_wire)
  in
  let check_wire provider_id expected =
    check bool (provider_id ^ " cache_session_wire") true (wire provider_id = Some expected)
  in
  check_wire "openrouter" Llm_provider.Capability_vocab.Openrouter_session_id;
  check_wire "openai" Llm_provider.Capability_vocab.Prompt_cache_key;
  check_wire "openai-responses" Llm_provider.Capability_vocab.Prompt_cache_key;
  check_wire "mistral" Llm_provider.Capability_vocab.Prompt_cache_key;
  check_wire "glm" Llm_provider.Capability_vocab.Prompt_cache_key;
  check_wire "glm-coding" Llm_provider.Capability_vocab.Prompt_cache_key;
  check_wire "claude" Llm_provider.Capability_vocab.No_cache_session_wire;
  check_wire "deepseek" Llm_provider.Capability_vocab.No_cache_session_wire;
  check_wire "xai" Llm_provider.Capability_vocab.No_cache_session_wire;
  check bool "an undeclared provider has none" true (wire "undeclared-provider" = None);
  match
    Model_catalog.of_toml_string
      ~source:"invalid cache_session_wire"
      {|[[providers]]
id = "bad-wire"
kind = "openai_compat"
base_url = "https://example.invalid"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
cache_session_wire = "bogus_key"
|}
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "unknown cache_session_wire must fail closed"
;;

let test_openai_responses_developer_carrier_and_opt_out_declarations () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"openai-responses cache flags"
  in
  let snapshot =
    match Llm_provider.Catalog_snapshot.of_model_catalog (Some catalog) with
    | Ok s -> s
    | Error err -> Alcotest.fail (Llm_provider.Catalog_snapshot.error_to_string err)
  in
  let resolve provider_id model_id =
    let policy =
      Llm_provider.Capabilities.resolve_snapshot_request_policy
        ~snapshot
        ~wire:Llm_provider.Provider_kind.OpenAI_compat
        ~provider_id
        ~model_id
    in
    match Llm_provider.Capabilities.request_policy_capabilities policy with
    | Some caps -> caps
    | None -> Alcotest.failf "missing capabilities for %s/%s" provider_id model_id
  in
  List.iter
    (fun model_id ->
       let caps = resolve "openai-responses" model_id in
       check bool (model_id ^ " developer carrier") true
         (caps.responses_system_prompt_carrier
          = Llm_provider.Capabilities.Responses_developer_message);
       check bool (model_id ^ " explicit cache opt-out") true
         caps.supports_explicit_cache_opt_out)
    [ "gpt-5.6-luna"
    ; "gpt-5.6-sol"
    ; "gpt-5.6-terra"
    ; "gpt-6-sol"
    ; "gpt-6-astra"
    ; "gpt-6.2-sol"
    ; "gpt-6.2-astra"
    ; "gpt-6.3-astra"
    ];
  (* OpenRouter GPT-5.6/6 Chat Completions rows declare supports_explicit_cache_opt_out
     while keeping Responses_instructions (Chat Completions wire). *)
  List.iter
    (fun model_id ->
       let caps = resolve "openrouter" model_id in
       check bool ("openrouter/" ^ model_id ^ " keeps instructions carrier") true
         (caps.responses_system_prompt_carrier
          = Llm_provider.Capabilities.Responses_instructions);
       check bool ("openrouter/" ^ model_id ^ " declares explicit cache opt-out") true
         caps.supports_explicit_cache_opt_out)
    [ "openai/gpt-5.6-sol"
    ; "openai/gpt-5.6-terra"
    ; "openai/gpt-5.6-luna"
    ; "openai/gpt-6-astra"
    ];
  (* Pre-5.6 OpenAI Chat and implicit-only OpenRouter rows keep defaults. *)
  List.iter
    (fun (provider_id, model_id) ->
       let caps = resolve provider_id model_id in
       check bool (provider_id ^ "/" ^ model_id ^ " keeps instructions carrier") true
         (caps.responses_system_prompt_carrier
          = Llm_provider.Capabilities.Responses_instructions);
       check bool (provider_id ^ "/" ^ model_id ^ " keeps opt-out false") false
         caps.supports_explicit_cache_opt_out)
    [ "openai", "gpt-5.5"
    ; "openrouter", "deepseek/deepseek-v4.1-flash-1214"
    ; "openrouter", "deepseek/deepseek-v4.1-flash-1017"
    ; "openrouter", "google/gemini-3.8-flash"
    ]
;;

let test_openrouter_claude_prompt_cache_wire_declarations () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"openrouter prompt_cache_wire"
  in
  let snapshot =
    match Llm_provider.Catalog_snapshot.of_model_catalog (Some catalog) with
    | Ok s -> s
    | Error err -> Alcotest.fail (Llm_provider.Catalog_snapshot.error_to_string err)
  in
  check bool "openrouter declares supports_extended_cache_ttl" true
    (Llm_provider.Catalog_snapshot.supports_extended_cache_ttl snapshot ~provider_id:"openrouter");
  check bool "openrouter declares supports_provider_routing_filter" true
    (Llm_provider.Catalog_snapshot.supports_provider_routing_filter snapshot ~provider_id:"openrouter");
  List.iter
    (fun provider_id ->
       check bool (provider_id ^ " defaults supports_provider_routing_filter false") false
         (Llm_provider.Catalog_snapshot.supports_provider_routing_filter snapshot ~provider_id))
    [ "openai"; "openai-responses"; "mistral"; "claude"; "glm-coding"; "opencode_go" ];
  let resolve model_id =
    let policy =
      Llm_provider.Capabilities.resolve_snapshot_request_policy
        ~snapshot
        ~wire:Llm_provider.Provider_kind.OpenAI_compat
        ~provider_id:"openrouter"
        ~model_id
    in
    match Llm_provider.Capabilities.request_policy_capabilities policy with
    | Some caps -> caps
    | None -> Alcotest.failf "missing capabilities for openrouter/%s" model_id
  in
  List.iter
    (fun model_id ->
       let caps = resolve model_id in
       check bool (model_id ^ " prompt_cache_wire") true
         (caps.prompt_cache_wire
          = Llm_provider.Capabilities.Openrouter_top_level_cache_control);
       check bool (model_id ^ " supports_prompt_caching") true caps.supports_prompt_caching)
    [ "anthropic/claude-opus-5"
    ; "anthropic/claude-sonnet-5"
    ; "anthropic/claude-fable-5.1"
    ];
  List.iter
    (fun model_id ->
       let caps = resolve model_id in
       check bool (model_id ^ " stays No_prompt_cache_wire") true
         (caps.prompt_cache_wire = Llm_provider.Capabilities.No_prompt_cache_wire))
    [ "openai/gpt-5.6-sol"
    ; "deepseek/deepseek-v4.1-flash-1214"
    ; "deepseek/deepseek-v4.1-flash-1017"
    ; "google/gemini-3.8-flash"
    ; "qwen/qwen3.8-max-0902"
    ]
;;

let test_provider_cache_session_header_declarations () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog
      ~suite:"provider cache_session_header"
  in
  let snapshot =
    match Llm_provider.Catalog_snapshot.of_model_catalog (Some catalog) with
    | Ok s -> s
    | Error err -> Alcotest.fail (Llm_provider.Catalog_snapshot.error_to_string err)
  in
  let header provider_id =
    Option.bind
      (Llm_provider.Catalog_snapshot.policy_provider snapshot provider_id)
      (fun (_, provider) -> provider.Llm_provider.Model_catalog.cache_session_header)
  in
  check
    (option string)
    "opencode_go declares x-opencode-session"
    (Some "x-opencode-session")
    (header "opencode_go");
  check
    (option string)
    "xai declares x-grok-conv-id"
    (Some "x-grok-conv-id")
    (header "xai");
  List.iter
    (fun provider_id ->
       check
         (option string)
         (provider_id ^ " declares x-session-id")
         (Some "x-session-id")
         (header provider_id))
    [ "glm"; "glm-coding"; "kimi"; "kimi_coding"; "kimi_coding_anthropic" ];
  List.iter
    (fun provider_id ->
       check
         (option string)
         (provider_id ^ " defaults cache_session_header None")
         None
         (header provider_id))
    [ "openrouter"; "openai"; "openai-responses"; "claude"; "mistral" ];
  let parse_provider_header raw_header =
    Model_catalog.of_toml_string
      ~source:"cache_session_header validation"
      (Printf.sprintf
         {|[[providers]]
id = "custom-header-provider"
kind = "openai_compat"
base_url = "https://example.invalid"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
cache_session_header = %S
|}
         raw_header)
  in
  (match parse_provider_header "X-Custom-Session_1.2" with
   | Ok parsed ->
     (match Model_catalog.provider_entries parsed with
      | [ (entry : Model_catalog.provider_entry) ] ->
        check
          (option string)
          "valid RFC 7230 token is lowercased"
          (Some "x-custom-session_1.2")
          entry.cache_session_header
      | _ -> Alcotest.fail "expected single provider entry")
   | Error msg -> Alcotest.failf "valid RFC 7230 token should parse: %s" msg);
  List.iter
    (fun bad ->
       match parse_provider_header bad with
       | Error _ -> ()
       | Ok _ -> Alcotest.failf "invalid cache_session_header %S must fail closed" bad)
    [ ""
    ; " x-session"
    ; "x-session "
    ; "x-bad header"
    ; "x-bad:colon"
    ; "x-bad\r\nheader"
    ; "Authorization"
    ; "authorization"
    ; "X-API-Key"
    ; "x-goog-api-key"
    ; "Host"
    ; "Content-Length"
    ; "Content-Type"
    ; "Connection"
    ; "Transfer-Encoding"
    ; "Cookie"
    ; "Proxy-Authorization"
    ]
;;

let test_vendor_docs_ssot_catalog_alignment () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"vendor docs SSOT alignment"
  in
  let snapshot =
    Agent_core_test_deps.admit_catalogs ~models:(Some catalog)
  in
  with_clean_model_catalog_override (fun () ->
    Llm_provider.Catalog_snapshot.publish snapshot;
    (* Gemini 4 does not support explicit cachedContents; Gemini 3 does. *)
    List.iter
      (fun model_id ->
         match Capabilities.for_model_id model_id with
         | None -> failf "missing Gemini 4 catalog row %s" model_id
         | Some caps ->
           check bool (model_id ^ " opts out of explicit cachedContents") true
             (caps.prompt_cache_wire = Capabilities.No_prompt_cache_wire))
      [ "gemini-4-neon"; "gemini-4-hydrogen"; "gemini-4-carbon"; "gemini-4-argon" ];
    (match Capabilities.for_model_id "gemini-3.8-flash" with
     | None -> fail "missing gemini-3.8-flash catalog row"
     | Some caps ->
       check bool "gemini-3.8-flash keeps explicit cachedContents" true
         (caps.prompt_cache_wire = Capabilities.Gemini_explicit_cached_content);
       check (option int) "gemini-3.8-flash max_output_tokens is 65536" (Some 65_536)
         caps.max_output_tokens);
    (* kimi_coding_anthropic rows omit temperature and top_p on the wire. *)
    List.iter
      (fun model_id ->
         match
           Agent_core_test_deps.capabilities_at
             ~provider:(Model_catalog.Declared_provider "kimi_coding_anthropic")
             model_id
         with
         | None -> failf "missing kimi_coding_anthropic row %s" model_id
         | Some caps ->
           let dialect = Llm_provider.Reasoning_dialect.of_capabilities caps in
           check bool (model_id ^ " ignores temperature") true
             (Llm_provider.Reasoning_dialect.ignores_sampling_param
                dialect ~enable_thinking:None Capabilities.Temperature);
           check bool (model_id ^ " ignores top_p") true
             (Llm_provider.Reasoning_dialect.ignores_sampling_param
                dialect ~enable_thinking:None Capabilities.Top_p))
      [ "kimi-for-coding"; "kimi-for-coding-highspeed"; "k3.1-pro"; "k3.1-pro-highspeed"
      ; "k3.2-flash" ];
    (* Reconciled bare model SSOT rows. *)
    (match
       Model_catalog.lookup catalog
         (Llm_provider.Model_identifiers.Model_id.of_string_exn "kimi-for-coding")
     with
     | None -> fail "missing bare kimi-for-coding row"
     | Some entry ->
       check (option int) "bare kimi-for-coding context is 1M" (Some 1_048_576)
         entry.max_context_tokens;
       check (option int) "bare kimi-for-coding max_output_tokens is 131072" (Some 131_072)
         entry.max_output_tokens);
    (match
       Model_catalog.lookup catalog
         (Llm_provider.Model_identifiers.Model_id.of_string_exn "gpt-6.2-sol")
     with
     | None -> fail "missing bare gpt-6.2-sol row"
     | Some entry ->
       check (option int) "gpt-6.2-sol context is 500000" (Some 500_000)
         entry.max_context_tokens;
       check bool "gpt-6.2-sol has no effort split" true
         (entry.suggested_client_efforts = []));
    (match
       Model_catalog.lookup catalog
         (Llm_provider.Model_identifiers.Model_id.of_string_exn "gpt-6.3-astra")
     with
     | None -> fail "missing bare gpt-6.3-astra row"
     | Some entry ->
       check (option int) "gpt-6.3-astra context is 272000" (Some 272_000)
         entry.max_context_tokens;
       check (option bool) "gpt-6.3-astra supports audio input" (Some true)
         entry.supports_audio_input;
       check bool "gpt-6.3-astra suggests low, medium, high" true
         (entry.suggested_client_efforts
          = [ Llm_provider.Reasoning_effort.Low
            ; Llm_provider.Reasoning_effort.Medium
            ; Llm_provider.Reasoning_effort.High
            ]));
    List.iter
      (fun model_id ->
         match
           Model_catalog.lookup catalog
             (Llm_provider.Model_identifiers.Model_id.of_string_exn model_id)
         with
         | None -> failf "missing %s row" model_id
         | Some entry ->
           check (option (list string)) (model_id ^ " Ollama think efforts")
             (Some [ "low"; "medium"; "high" ])
             (effort_words entry))
      [ "gpt-oss:20b"; "gpt-oss-120b"; "gpt-oss:120b" ];
    (* Provider supports_prompt_cache_retention capability flag. *)
    check bool "openai-responses supports prompt_cache_retention" true
      (Llm_provider.Catalog_snapshot.supports_prompt_cache_retention
         snapshot ~provider_id:"openai-responses");
    List.iter
      (fun provider_id ->
         check bool (provider_id ^ " does not declare prompt_cache_retention") false
           (Llm_provider.Catalog_snapshot.supports_prompt_cache_retention
              snapshot ~provider_id))
      [ "claude"; "openrouter"; "kimi_coding"; "gemini"; "ollama" ];
    match
      Model_catalog.of_toml_string ~source:"invalid prompt_cache_retention"
        {|[[providers]]
id = "bad-retention"
kind = "openai_compat"
base_url = "https://example.invalid"
request_path = "/v1/responses"
auth = "none"
capabilities_base = "openai_chat"
supports_prompt_cache_retention = "yes"
|}
    with
    | Error msg ->
      check string "non-bool supports_prompt_cache_retention fails closed"
        "provider entry \"bad-retention\" field \"supports_prompt_cache_retention\" expected bool"
        msg
    | Ok _ -> fail "non-bool supports_prompt_cache_retention must fail closed")
;;

let test_text_only_catalog_rows_and_mistral_medium_35 () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"text-only catalog audit"
  in
  with_clean_model_catalog_override (fun () ->
    Llm_provider.Catalog_snapshot.publish
      (Agent_core_test_deps.admit_catalogs ~models:(Some catalog));
    let resolve ?provider model_id =
      let caps =
        match provider with
        | None -> Capabilities.for_model_id model_id
        | Some p ->
          Agent_core_test_deps.capabilities_at
            ~provider:(Llm_provider.Model_catalog.Declared_provider p)
            model_id
      in
      match caps with
      | Some c -> c
      | None ->
        failf "missing catalog row for %s/%s" (Option.value provider ~default:"bare") model_id
    in
    List.iter
      (fun (provider, model_id) ->
         let caps = resolve ?provider model_id in
         let label = Printf.sprintf "%s/%s" (Option.value provider ~default:"bare") model_id in
         check bool (label ^ " supports_image_input=false") false caps.supports_image_input)
      [ Some "deepseek", "deepseek-v4-pro"
      ; Some "deepseek", "deepseek-v4-flash"
      ; Some "deepseek-anthropic", "deepseek-v4-pro"
      ; Some "deepseek-anthropic", "deepseek-v4-flash"
      ; Some "deepseek-responses", "deepseek-v4-pro"
      ; Some "deepseek-responses", "deepseek-v4-flash"
      ; Some "opencode_go", "mimo-v2.6-flash"
      ; Some "cohere", "command-r-plus"
      ; Some "openai-speech", "gpt-4o-mini-tts"
      ; None, "qwen3"
      ; None, "qwen3.6"
      ; None, "qwen36-35b-a3b-mtp"
      ];
    let ds_anth = resolve ~provider:"deepseek-anthropic" "deepseek-v4-flash" in
    check bool "deepseek-anthropic deepseek-v4-flash supports_document_input=false" false
      ds_anth.supports_document_input;
    let ds_vis = resolve ~provider:"deepseek" "deepseek-v4-flash-vision-exp" in
    check bool "deepseek-v4-flash-vision-exp keeps supports_image_input=true" true
      ds_vis.supports_image_input;
    let mistral_med = resolve ~provider:"mistral" "mistral-medium-3.5" in
    check (option int) "mistral-medium-3.5 max_context_tokens=262144" (Some 262_144)
      mistral_med.max_context_tokens;
    check bool "mistral-medium-3.5 supports_image_input=true" true
      mistral_med.supports_image_input;
    check bool "mistral-medium-3.5 supports_multimodal_inputs=true" true
      mistral_med.supports_multimodal_inputs)
;;

let test_deepseek_v4_1_flash_1214_catalog_rows () =
  let catalog =
    Model_catalog_test_support.load_repo_model_catalog ~suite:"deepseek 1214 rows"
  in
  let lookup provider_name model_id =
    match
      lookup_for_provider
        catalog
        ~provider_name
        ~model_id:(Llm_provider.Model_identifiers.Model_id.of_string_exn model_id)
    with
    | Some entry -> entry
    | None -> failf "missing catalog row for %s/%s" provider_name model_id
  in
  List.iter
    (fun (provider_name, expected_efforts) ->
       let entry = lookup provider_name "deepseek-flash" in
       let label = provider_name ^ "/deepseek-flash" in
       check (option int) (label ^ " context") (Some 1_048_576) entry.max_context_tokens;
       check (option int) (label ^ " output") (Some 384_000) entry.max_output_tokens;
       check (option (float 0.0001)) (label ^ " input price") (Some 0.30) entry.input_per_million;
       check (option (float 0.0001)) (label ^ " output price") (Some 1.20) entry.output_per_million;
       check (option (float 0.0001)) (label ^ " cache_read") (Some 0.02) entry.cache_read_multiplier;
       check (option bool) (label ^ " image input") (Some true) entry.supports_image_input;
       check (option bool) (label ^ " multimodal") (Some true) entry.supports_multimodal_inputs;
       check (option (list string)) (label ^ " efforts") (Some expected_efforts)
         (effort_words entry))
    [ "deepseek", [ "low"; "high"; "max" ]
    ; "deepseek-anthropic", [ "low"; "high"; "max" ]
    ; "deepseek-responses", [ "none"; "low"; "high"; "max" ]
    ];
  let go_entry = lookup "opencode_go" "deepseek-v4.1-flash" in
  check (option int) "opencode_go deepseek-v4.1-flash context" (Some 1_000_000)
    go_entry.max_context_tokens;
  check (option int) "opencode_go deepseek-v4.1-flash output" (Some 384_000)
    go_entry.max_output_tokens;
  check (option (list string)) "opencode_go deepseek-v4.1-flash efforts"
    (Some [ "low"; "high"; "max" ]) (effort_words go_entry);
  check (option (float 0.0001)) "opencode_go deepseek-v4.1-flash cache_read" (Some 0.02)
    go_entry.cache_read_multiplier;
  check bool "opencode_go deepseek-v4.1-flash reads either member" true
    (go_entry.reasoning_streaming_format
     = Some
         (Capability_vocab.Delta_reasoning_field_either
            { replayed = "reasoning_content"; also_read = "reasoning" }));
  check bool "opencode_go deepseek-v4.1-flash replays on tools requests" true
    (go_entry.reasoning_replay = Some Capability_vocab.Force_preserve_with_request_tools);
  let ollama_entry = lookup "ollama_cloud" "deepseek-v4.1-flash:1214" in
  check (option int) "ollama_cloud deepseek-v4.1-flash:1214 context" (Some 1_048_576)
    ollama_entry.max_context_tokens;
  check (option bool) "ollama_cloud deepseek-v4.1-flash:1214 image input" (Some true)
    ollama_entry.supports_image_input;
  check bool "ollama_cloud deepseek-v4.1-flash:1214 replay" true
    (ollama_entry.reasoning_replay
     = Some Capability_vocab.Force_latest_user_turn_tool_calls)
;;

let () =
  run
    "model catalog default"
    [ ( "embedded catalog"
      , [ test_case "load_default" `Quick test_load_default_catalog
        ; test_case "text-only catalog rows and mistral-medium-3.5" `Quick
            test_text_only_catalog_rows_and_mistral_medium_35
        ; test_case "DeepSeek V4.1 Flash 1214 catalog rows" `Quick
            test_deepseek_v4_1_flash_1214_catalog_rows
        ; test_case
            "vendor docs SSOT catalog alignment"
            `Quick
            test_vendor_docs_ssot_catalog_alignment
        ; test_case
            "anthropic rows price cache tokens"
            `Quick
            test_anthropic_rows_price_cache_tokens
        ; test_case
            "OpenAI rows price 12h cache writes"
            `Quick
            test_openai_rows_price_12h_cache_writes
        ; test_case
            "gemini 3.8 flash prices a cached turn"
            `Quick
            test_gemini_3_8_flash_prices_cached_turn
        ; test_case
            "providers declare a positive default cache lifetime"
            `Quick
            test_provider_default_cache_lifetime
        ; test_case
            "providers give the cache lifetime to ask for"
            `Quick
            test_provider_default_cache_retention
        ; test_case
            "Claude rows keep sampling parameters off the wire"
            `Quick
            test_claude_rows_keep_sampling_parameters_off_the_wire
        ; test_case
            "Claude rows state forced tool_choice as the API takes it"
            `Quick
            test_claude_rows_state_forced_tool_choice_as_the_api_takes_it
        ; test_case
            "Ollama Cloud v1 vendor rows preserve probe truth"
            `Quick
            test_ollama_cloud_v1_vendor_rows_preserve_probe_truth
        ; test_case
            "no Ollama Cloud row states a wire"
            `Quick
            test_no_ollama_cloud_row_states_a_wire
        ; test_case
            "invalid generated input fails closed"
            `Quick
            test_in_memory_catalog_rejects_invalid_generated_input
        ; test_case
            "global uses embedded default"
            `Quick
            test_global_loads_default_catalog_for_capabilities
        ; test_case
            "serving constraint preserves exact interval"
            `Quick
            test_serving_constraint_projects_exact_interval
        ; test_case
            "stale serving evidence fails closed"
            `Quick
            test_serving_constraint_stale_evidence_fails_closed
        ; test_case
            "probe serving evidence requires expiry"
            `Quick
            test_probe_serving_constraint_requires_expiry
        ; test_case
            "catalog-only runtime projects serving evidence"
            `Quick
            test_catalog_only_runtime_projects_serving_constraint
        ; test_case
            "partial serving evidence fails closed"
            `Quick
            test_serving_constraint_partial_group_fails_closed
        ; test_case
            "subscription models resolve their own rows"
            `Quick
            test_subscription_models_resolve_their_own_rows
        ; test_case "Claude 5.6 always thinks adaptively" `Quick test_claude_5_6_always_adaptive
        ; test_case
            "Sonnet 5.5 thinking modes reach the wire"
            `Quick
            test_sonnet_5_5_thinking_modes_reach_the_wire
        ; test_case
            "Haiku 5.5 row reaches the wire"
            `Quick
            test_haiku_5_5_row_reaches_the_wire
        ; test_case "Haiku final assistant admission" `Quick test_haiku_prefill_admission
        ; test_case "Documented Claude prefill exclusions" `Quick
            test_documented_claude_prefill_exclusions
        ; test_case
            "subscription models admit their reasoning efforts"
            `Quick
            test_subscription_models_admit_their_reasoning_efforts
        ; test_case "Responses Sol rejects Codex-only Ultra" `Quick
            test_responses_sol_rejects_codex_only_ultra
        ; test_case
            "kimi coding rows leave temperature out"
            `Quick
            test_kimi_coding_rows_leave_temperature_out
        ; test_case
            "OpenRouter rows preserve probe truth"
            `Quick
            test_openrouter_rows_preserve_probe_truth
        ; test_case
            "OpenRouter rows lower contradicted base claims"
            `Quick
            test_openrouter_rows_lower_contradicted_base_claims
        ; test_case
            "OpenRouter rows retain effort evidence"
            `Quick
            test_openrouter_rows_retain_effort_evidence
        ; test_case
            "OpenRouter refreshed efforts reach the wire"
            `Quick
            test_openrouter_refreshed_efforts_reach_the_wire
        ; test_case
            "OpenRouter and Haiku 5.5 cache multipliers"
            `Quick
            test_openrouter_and_haiku_5_5_cache_multipliers
        ; test_case
            "provider cache_session_wire declarations"
            `Quick
            test_provider_cache_session_wire_declarations
        ; test_case
            "openai-responses developer carrier and explicit opt-out declarations"
            `Quick
            test_openai_responses_developer_carrier_and_opt_out_declarations
        ; test_case
            "openrouter claude prompt_cache_wire declarations"
            `Quick
            test_openrouter_claude_prompt_cache_wire_declarations
        ; test_case
            "provider cache_session_header declarations and validation"
            `Quick
            test_provider_cache_session_header_declarations
        ; test_case
            "empty capability vocab value is rejected"
            `Quick
            test_empty_capability_vocab_value_is_rejected
        ] )
    ]
;;
