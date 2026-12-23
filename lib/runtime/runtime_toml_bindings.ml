open Runtime_toml_base

let validate_provider_slug ~path slug =
  if slug = ""
  then Error (error path "provider slug must not be empty")
  else (
    let len = String.length slug in
    let rec check i =
      if i >= len
      then Ok ()
      else (
        let code = Char.code slug.[i] in
        if code <= 0x20 || code = 0x7f
        then
          Error
            (error path
               (Printf.sprintf
                  "provider slug %S must not contain whitespace or control characters"
                  slug))
        else check (i + 1))
    in
    check 0)
;;

let provider_only_key = "provider-only"
let provider_ignore_key = "provider-ignore"

let validate_provider_slug_list ~path ~key = function
  | None -> Ok []
  | Some [] ->
    Error
      (error (path ^ "." ^ key)
         (Printf.sprintf "%s must not be empty; omit the key to leave routing unfiltered" key))
  | Some slugs ->
    let field_path = path ^ "." ^ key in
    let rec loop seen acc = function
      | [] -> Ok (List.rev acc)
      | slug :: rest ->
        (match validate_provider_slug ~path:field_path slug with
         | Error _ as err -> err
         | Ok () ->
           let norm = String.lowercase_ascii slug in
           if List.mem norm seen
           then
             Error
               (error field_path
                  (Printf.sprintf "%s must not contain duplicate provider slug %S" key slug))
           else loop (norm :: seen) (slug :: acc) rest)
    in
    loop [] [] slugs
;;

let parse_effort_string ~(path : string) ~(key : string) (raw : string)
  : (Llm_provider.Reasoning_effort.t, parse_error list) result
  =
  match Llm_provider.Reasoning_effort.of_string raw with
  | Some effort -> Ok effort
  | None ->
    Error
      (error
         (path ^ "." ^ key)
         (Printf.sprintf
            "%s %S is not a known effort; expected one of %s"
            key
            raw
            Llm_provider.Reasoning_effort.values_for_log))
;;

module Pool = Runtime_schema.Antigravity_pool

let parse_antigravity_pool ~path ~key raw =
  List.find_opt (fun pool -> String.equal (Pool.name pool) raw) Pool.all
  |> Option.to_result
       ~none:
         (error
            (path ^ "." ^ key)
            (Printf.sprintf "expected one of %s" (String.concat ", " (List.map Pool.name Pool.all))))
;;

(* A price per million tokens: 0 for a model that costs nothing, never below. *)
let parse_price ~path number tbl =
  let key = Runtime_number_key.name number in
  match typed_find "a float" path tbl key Otoml.get_float with
  | Ok (Some value) when not (Float.is_finite value && value >= 0.0) ->
    Error
      (error
         (path ^ "." ^ key)
         (Printf.sprintf "%s must be a finite number of 0 or more; got %g" key value))
  | (Ok None | Error _ | Ok (Some _)) as result -> result
;;

(* The values of a step that go beside [spec], the ones its model is sent. The caller hands over the
   keys it lets a step state. *)
let parse_binding_row ~(path : string) ~(spec : Runtime_schema.model_spec) (provider_id : string) (tbl : Otoml.t)
  : (Runtime_schema.binding, parse_error list) result
  =
  let disable_parallel_tool_use_result =
    typed_find_or "a boolean" path tbl "disable-parallel-tool-use"
      Otoml.get_boolean ~default:false
  in
  (* Whether the provider can carry the declared lifetime is the runtime
     adapter's decision, which reads the catalog provider row. *)
  let cache_retention_result =
    match typed_find "a string" path tbl "cache-retention" Otoml.get_string with
    | Ok None -> Ok None
    | Ok (Some raw) ->
      (match Runtime_schema.cache_retention_of_string raw with
       | Some retention -> Ok (Some retention)
       | None ->
         Error
           (error
              (path ^ ".cache-retention")
              (Printf.sprintf
                 "cache-retention must be \"5m\", \"1h\", \"in_memory\", or \"24h\"; got %S"
                 raw)))
    | Error _ as e -> e
  in
  (* Upstream provider allow/deny lists (e.g. OpenRouter [provider.only] /
     [provider.ignore]). A step alone states them, so no account's list can
     disagree with it, and [order]/[sort] are left out to preserve sticky
     routing. *)
  let provider_only_result =
    Result.bind
      (typed_find "an array of strings" path tbl provider_only_key
         (Otoml.get_array Otoml.get_string))
      (validate_provider_slug_list ~path ~key:provider_only_key)
  in
  let provider_ignore_result =
    Result.bind
      (typed_find "an array of strings" path tbl provider_ignore_key
         (Otoml.get_array Otoml.get_string))
      (validate_provider_slug_list ~path ~key:provider_ignore_key)
  in
  (* Request-side output budget. AGENT_CORE omits the wire field when this is
     absent, so the provider's own default decides -- 65536 on ollama.com/v1,
     which is where a collapsed generation runs to. Positive or omitted: 0 would
     mean "ask for no output at all", which no caller wants and every envelope
     rejects differently. *)
  let max_tokens_result =
    let key = Runtime_number_key.(name Max_tokens) in
    match typed_find "an integer" path tbl key Otoml.get_integer with
    | Ok None -> Ok None
    | Ok (Some n) when n > 0 -> Ok (Some n)
    | Ok (Some n) ->
      Error
        (error
           (path ^ "." ^ key)
           (Printf.sprintf
              "max-tokens must be a positive integer, or omitted to let the provider \
               apply its own default; got %d"
              n))
    | Error _ as e -> e
  in
  let keep_alive_result = typed_find "a string" path tbl "keep-alive" Otoml.get_string in
  let num_ctx_result =
    let key = Runtime_number_key.(name Num_ctx) in
    match typed_find "an integer" path tbl key Otoml.get_integer with
    | Ok (Some n) when n <= 0 ->
      Error (error (path ^ "." ^ key) (Printf.sprintf "num-ctx must be a positive integer; got %d" n))
    | (Ok None | Error _ | Ok (Some _)) as result -> result
  in
  let repeat_penalty_result =
    let key = Runtime_number_key.(name Repeat_penalty) in
    match typed_find "a float" path tbl key Otoml.get_float with
    | Ok (Some value) when Float.compare value 0.0 <= 0 ->
      Error
        (error
           (path ^ "." ^ key)
           (Printf.sprintf
              "repeat-penalty must be greater than 0 (1.0 disables the penalty); got %g"
              value))
    | (Ok (None) | Error _ | Ok (Some _)) as other -> other
  in
  let repeat_last_n_result =
    let key = Runtime_number_key.(name Repeat_last_n) in
    match typed_find "an integer" path tbl key Otoml.get_integer with
    | Ok (Some value) when value < -1 ->
      Error
        (error
           (path ^ "." ^ key)
           (Printf.sprintf
              "repeat-last-n must be -1 (whole context), 0 (disabled), or a positive \
               window; got %d"
              value))
    | (Ok (None) | Error _ | Ok (Some _)) as other -> other
  in
  let return_progress_result =
    typed_find "a boolean" path tbl "return-progress" Otoml.get_boolean
  in
  let ( let* ) = Result.bind in
  let* disable_parallel_tool_use = disable_parallel_tool_use_result in
  let* cache_retention = cache_retention_result in
  let* provider_only = provider_only_result in
  let* provider_ignore = provider_ignore_result in
  let* () =
    let ignored = List.map String.lowercase_ascii provider_ignore in
    match
      List.filter
        (fun slug -> List.mem (String.lowercase_ascii slug) ignored)
        provider_only
    with
    | [] -> Ok ()
    | clashes ->
      Error
        (error (path ^ ".provider-only")
           (Printf.sprintf
              "provider-only and provider-ignore must not overlap (conflict: %s)"
              (String.concat ", " clashes)))
  in
  let* max_tokens = max_tokens_result in
  let* keep_alive = keep_alive_result in
  let* num_ctx = num_ctx_result in
  let* repeat_penalty = repeat_penalty_result in
  let* repeat_last_n = repeat_last_n_result in
  let* return_progress = return_progress_result in
  Ok
    { Runtime_schema.provider_id
    ; model_id = spec.id
    ; table_key = None
    ; enabled = true
    ; is_default = false
    ; wizard_default = false
    ; antigravity_quota_pool = None
    ; max_context = None
    ; max_concurrent = None
    ; disable_parallel_tool_use
    ; cache_retention
    ; provider_only
    ; provider_ignore
    ; max_tokens
    ; price_input = None
    ; price_output = None
    ; keep_alive
    ; num_ctx
    ; repeat_penalty
    ; repeat_last_n
    ; return_progress
    ; effort = None
    ; spec
    }
;;

(* [repeat-penalty] and [repeat-last-n] are fields of Ollama's own
   [/api/chat] [options] object. No other request builder has a field to put
   them in, so on any other wire the declaration was accepted, dropped without
   a word, and the operator was left believing the knob was live -- while the
   repetition loop it exists to stop kept running.

   Probed 2026-08-25 against ollama.com/v1/chat/completions with
   deepseek-v4-flash:0731 at seed 7: repeat_penalty=1.15 returned 65 completion
   tokens against a 63-token baseline, so the OpenAI-compatible endpoint ignores
   the name rather than honouring it under a different one. That endpoint's own
   repetition controls are [frequency_penalty] / [presence_penalty], which are
   different functions of the token history and not this value under another
   spelling -- so there is nothing to translate to, and the declaration is
   refused rather than silently reinterpreted. *)
let ollama_only_refusals ~path (provider : Runtime_schema.provider) (binding : Runtime_schema.binding) =
  match provider.api_format with
  | Ollama_api -> []
  | ( Messages_api
    | Chat_completions_api
    | Gemini_api
    | Vertex_gemini_api
    | Codex_app_server_runtime
    | Claude_code_runtime
    | Acp_runtime ) as api_format ->
    let refuse key =
      error
        (path ^ "." ^ key)
        (Printf.sprintf
           "%s is an Ollama /api/chat option and provider %S speaks %s, whose \
            request has no field for it -- the value would be dropped without a \
            trace. Remove it, or bind this model to a provider declared with \
            protocol = \"ollama-http\"."
           key
           provider.id
           (Runtime_schema.show_api_format api_format))
    in
    let refused key = Option.fold ~none:[] ~some:(fun _ -> refuse key) in
    refused Runtime_number_key.(name Repeat_penalty) binding.repeat_penalty
    @ refused Runtime_number_key.(name Repeat_last_n) binding.repeat_last_n
;;

module Pools = Map.Make (String)

(* A usage report of Antigravity names a pool and not its models. The build
   knows which pool each model spends, by the name the client takes. *)
let with_antigravity_pools ~shipped ~providers bindings =
  let reports_pools (binding : Runtime_schema.binding) =
    List.exists
      (fun (provider : Runtime_schema.provider) ->
         String.equal provider.id binding.provider_id
         &&
         match provider.acp with
         | Some { driver = Antigravity; _ } -> true
         | Some { driver = Kimi_code | Mistral_vibe | Muse_code | Grok_build; _ } | None -> false)
      providers
  in
  if not (List.exists reports_pools bindings)
  then bindings
  else (
    let pools = Pools.of_list (shipped ()) in
    let pool_of (spec : Runtime_schema.model_spec) =
      match Runtime_acp_client.model_selection_of_string spec.api_name with
      | Keep_cli_default -> None
      | Explicit_model name -> Pools.find_opt name pools
    in
    List.map
      (fun (binding : Runtime_schema.binding) ->
         if reports_pools binding
         then { binding with antigravity_quota_pool = pool_of binding.spec }
         else binding)
      bindings)
;;
