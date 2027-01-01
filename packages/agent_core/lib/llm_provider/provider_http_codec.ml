type t =
  | Anthropic_messages
  | Openai_chat
  | Openai_responses
  | Ollama_chat
  | Gemini_generate_content
  | Glm_chat

let anthropic_messages = Anthropic_messages
let openai_chat = Openai_chat
let openai_responses = Openai_responses
let ollama_chat = Ollama_chat
let gemini_generate_content = Gemini_generate_content

let output_token_envelope = function
  | Anthropic_messages -> Types.Anthropic_messages_max_tokens
  | Openai_chat | Glm_chat -> Types.Openai_chat_max_tokens
  | Openai_responses -> Types.Openai_responses_max_output_tokens
  | Ollama_chat -> Types.Ollama_options_num_predict
  | Gemini_generate_content -> Types.Gemini_generation_config_max_output_tokens
;;

type json_schema_wire =
  | Raw_schema
  | Openai_named_schema

let fingerprint_tag = function
  | Anthropic_messages -> "anthropic-messages"
  | Openai_chat -> "openai-chat"
  | Openai_responses -> "openai-responses"
  | Ollama_chat -> "ollama-chat"
  | Gemini_generate_content -> "gemini-generate-content"
  | Glm_chat -> "glm-chat"
;;

let is_chat_completions_tag tag =
  List.exists (fun codec -> String.equal tag (fingerprint_tag codec)) [ Openai_chat; Glm_chat ]
;;

let json_schema_wire ?(chat_dialect = Capabilities.Openai_json_schema) = function
  | Openai_chat ->
    (match chat_dialect with
     | Capabilities.Openai_json_schema -> Openai_named_schema
     | Capabilities.Json_object_schema -> Raw_schema)
  | Openai_responses | Glm_chat -> Openai_named_schema
  | Anthropic_messages | Ollama_chat | Gemini_generate_content -> Raw_schema
;;

let supports_json_mode = function
  | Openai_chat | Openai_responses | Ollama_chat | Gemini_generate_content | Glm_chat ->
    true
  | Anthropic_messages -> false
;;

let of_config (config : Provider_config.t) =
  (* [kind] owns the wire contract. In particular, Kimi remains Anthropic
     Messages through custom proxy paths; callers targeting Kimi's OpenAI-
     compatible endpoint must declare [OpenAI_compat]. The only path-selected
     sub-protocol is the validated OpenAI Responses endpoint. *)
  match config.kind with
  | Provider_config.Anthropic | Provider_config.Kimi -> Anthropic_messages
  | Provider_config.OpenAI_compat
    when Provider_config.request_path_targets_responses_api config.request_path ->
    Openai_responses
  | Provider_config.OpenAI_compat -> Openai_chat
  | Provider_config.Ollama -> Ollama_chat
  | Provider_config.Gemini -> Gemini_generate_content
  | Provider_config.Glm -> Glm_chat
;;

module Field = struct
  type 'a field = Absent | Invalid | Reported of 'a

  let value = function Reported v -> Some v | Invalid | Absent -> None

  (* A duplicate key is ambiguous even when its two values agree. Distinct
     aliases may coexist when they report exactly the same count. *)
  let member key = function
    | `Assoc fields ->
      let rec loop found = function
        | [] -> found
        | (name, value) :: rest ->
          if String.equal name key then
            (match found with
             | Absent -> loop (Reported value) rest
             | Reported _ | Invalid -> Invalid)
          else loop found rest
      in
      loop Absent fields
    | _ -> Invalid
  ;;

  let as_count = function
    | Reported (`Int n) when n >= 0 -> Reported n
    | Absent -> Absent
    | Invalid | Reported _ -> Invalid
  ;;

  let count json name = as_count (member name json)

  (* Resolve key uniqueness before interpreting a nullable provider field.
     A duplicate null is still ambiguous. *)
  let optional_member name json =
    match member name json with
    | Absent | Reported `Null -> Absent
    | (Reported _ | Invalid) as field -> field
  ;;

  let optional_count json name = as_count (optional_member name json)

  let agree a b =
    match a, b with
    | Absent, value | value, Absent -> value
    | Reported a, Reported b when a = b -> Reported a
    | Invalid, _ | _, Invalid | Reported _, Reported _ -> Invalid
  ;;

  let aliases json first second = agree (count json first) (count json second)

  let nested json name key =
    match member name json with
    | Absent -> Absent
    | Invalid -> Invalid
    | Reported fields -> count fields key
  ;;

  let replace codec previous next =
    match next with
    | Absent -> previous
    | Reported _ -> next
    | Invalid ->
      (* An Anthropic event consumer overlays optional, cumulative fields.
         Malformed updates have no representation as a new counter. *)
      (match codec with
       | Anthropic_messages ->
         (match previous with Reported _ -> previous | Absent | Invalid -> Invalid)
       | Openai_chat | Glm_chat | Openai_responses | Gemini_generate_content | Ollama_chat ->
         Invalid)
  ;;
end

module Cache_usage = struct
  open Field

  type counts =
    { read : int field
    ; creation : int field
    ; short : int field
    ; long : int field
    ; newer_lifetime : Types.cache_write_lifetime option
    (* Previously reported counts remain evidence for diagnostics. Only
       the fields above may contribute to a current inclusive input. *)
    ; prior_read : int option
    ; prior_creation : int option
    }

  let empty =
    { read = Absent; creation = Absent; short = Absent; long = Absent
    ; newer_lifetime = None; prior_read = None; prior_creation = None }
  let invalid =
    { empty with read = Invalid; creation = Invalid; short = Invalid; long = Invalid }

  let timing json = nested json "timings" "cache_n"

  let anthropic_input ~exclusive ~creation ~read =
    if exclusive < 0 || creation < 0 || read < 0
       || read > max_int - creation || exclusive > max_int - creation - read
    then None
    else Some (exclusive + creation + read)
  ;;

  (* [short] and [long] are the provider's two lifetime counters. Only
     Anthropic defines a creation total in terms of those counters. *)
  let write_buckets ~read name usage =
    match optional_member name usage with
    | Absent -> fun _ -> Absent
    | Invalid -> fun _ -> Invalid
    | Reported counters -> read counters
  ;;

  let openai_fields key usage =
    match optional_member key usage with
    | Absent -> empty
    | Invalid -> invalid
    | Reported details ->
      let bucket = write_buckets ~read:optional_count "cache_write_tokens_details" details in
      { empty with read = count details "cached_tokens"
      ; creation = optional_count details "cache_write_tokens"
      ; short = bucket "ttl_30m_tokens"; long = bucket "ttl_12h_tokens" }
  ;;

  let chat_fields usage =
    let fields = openai_fields "prompt_tokens_details" usage in
    { fields with read = agree (count usage "prompt_cache_hit_tokens") fields.read }
  ;;

  let responses_fields = openai_fields "input_tokens_details"

  let anthropic_read_field usage = count usage "cache_read_input_tokens"

  let only_lifetime short long : Types.cache_write_lifetime option =
    match short, long with
    | true, false -> Some Types.Provider_default
    | false, true -> Some Types.One_hour
    | true, true | false, false -> None
  ;;

  let anthropic_fields usage =
    (* The creation total and object are nullable. A counter supplied
       inside CacheCreation must still be a nonnegative integer. *)
    let bucket = write_buckets ~read:count "cache_creation" usage in
    let creation = optional_count usage "cache_creation_input_tokens" in
    let short = bucket "ephemeral_5m_input_tokens" in
    let long = bucket "ephemeral_1h_input_tokens" in
    let newer_lifetime =
      if creation = Invalid then only_lifetime (Option.is_some (value short)) (Option.is_some (value long))
      else None
    in
    { empty with read = anthropic_read_field usage; creation; short; long; newer_lifetime }
  ;;

  let of_usage codec usage =
    match codec with
    | Openai_chat | Glm_chat -> chat_fields usage
    | Openai_responses -> responses_fields usage
    | Anthropic_messages -> anthropic_fields usage
    | Gemini_generate_content ->
      { empty with read = optional_count usage "cachedContentTokenCount" }
    | Ollama_chat -> empty
  ;;

  let total_creation fields =
    match fields.creation with
    | (Reported _ | Invalid) as total -> total
    | Absent ->
      (match fields.short, fields.long with
       | Invalid, _ | _, Invalid -> Invalid
       | Absent, n | n, Absent -> n
       | Reported a, Reported b ->
         if b > max_int - a then Invalid else Reported (a + b))
  ;;

  (* An explicit rejection withdraws the denominator, even when an
     earlier flat count was zero. A later valid total, or both refreshed
     lifetimes without a contradictory total, can establish it again. *)
  let merge_creation previous next =
    match next.creation with
    | Reported _ -> next.creation, None
    | Invalid ->
      let newer_lifetime =
        if previous.creation = Invalid && next.short = Absent && next.long = Absent
        then previous.newer_lifetime
        else next.newer_lifetime
      in
      Invalid, newer_lifetime
    | Absent ->
      match previous.creation with
      | Absent -> Absent, None
      | (Invalid | Reported _) as creation ->
        let updated field (lifetime : Types.cache_write_lifetime) =
          match field with
          | Reported _ -> true
          | Invalid -> false
          | Absent -> previous.newer_lifetime = Some lifetime
        in
        let short = updated next.short Types.Provider_default in
        let long = updated next.long Types.One_hour in
        if short && long then Absent, None
        else creation, only_lifetime short long
  ;;

  let last_report field prior =
    match field with
    | Reported n -> Some n
    | Invalid -> prior
    | Absent -> None
  ;;

  let merge codec previous next =
    match codec with
    | Anthropic_messages ->
      let latest held = function
        | Absent -> held
        | (Reported _ | Invalid) as present -> present
      in
      let read = latest previous.read next.read in
      let creation, newer_lifetime = merge_creation previous next in
      let lifetime prior update =
        match creation with
        | Reported _ -> replace codec prior update
        | Invalid | Absent -> latest prior update
      in
      let merged =
        { empty with read; creation; newer_lifetime
        ; short = lifetime previous.short next.short
        ; long = lifetime previous.long next.long }
      in
      { merged with
        prior_read = (if read = Invalid then last_report previous.read previous.prior_read else None)
      ; prior_creation =
          (if total_creation merged = Invalid
           then last_report (total_creation previous) previous.prior_creation else None) }
    | Openai_chat | Glm_chat | Openai_responses | Gemini_generate_content | Ollama_chat ->
      { empty with read = replace codec previous.read next.read
      ; creation = replace codec previous.creation next.creation
      ; short = replace codec previous.short next.short
      ; long = replace codec previous.long next.long }
  ;;

  let resolve ?input_tokens ?cache_n codec fields : Types.reported_cache_usage =
    let cache_read_input_tokens =
      match fields.read with
      | Absent -> Types.cache_read_from_timing ~input_tokens ~cache_n
      | (Invalid | Reported _) as field -> last_report field fields.prior_read
    in
    let total = match codec with
      | Anthropic_messages -> total_creation fields
      | Openai_chat | Glm_chat | Openai_responses | Gemini_generate_content | Ollama_chat ->
        fields.creation
    in
    { cache_read_input_tokens; cache_creation_input_tokens = last_report total fields.prior_creation }
  ;;

  (* A missing lifetime contributes no allocated tokens. A rejected one
     also prevents pricing, even if its siblings account for the total. *)
  let allocation ~creation ~default ~hour ~extended =
    let amount field = Option.value (value field) ~default:0 in
    let record key field fields =
      match field with Invalid -> key :: fields | Absent | Reported _ -> fields
    in
    if default = Absent && hour = Absent && extended = Absent && creation <> Invalid
    then None
    else
      Some
        { Types.provider_default_input_tokens = amount default
        ; one_hour_input_tokens = amount hour
        ; twelve_hour_input_tokens = amount extended
        ; rejected_fields =
            [] |> record Types.Twelve_hour_bucket extended |> record Types.One_hour_bucket hour
               |> record Types.Default_bucket default |> record Types.Write_total creation
        }
  ;;

  let write_updates ~creation ~default ~hour ~extended =
    let add key field rest =
      match field with Absent -> rest | Invalid | Reported _ -> key :: rest
    in
    [] |> add Types.Twelve_hour_bucket extended |> add Types.One_hour_bucket hour
       |> add Types.Default_bucket default |> add Types.Write_total creation
  ;;

  let openai_allocation fields =
    allocation ~creation:fields.creation ~default:fields.short ~hour:Absent ~extended:fields.long
  ;;

  type cache_creation_breakdown =
    { total_input_tokens : int option
    ; ephemeral_5m_input_tokens : int option
    ; ephemeral_1h_input_tokens : int option
    ; inferred_write_lifetime : Types.cache_write_lifetime option
    ; cache_write_breakdown : Types.cache_write_breakdown option
    }

  let creation_breakdown counts =
    let total_input_tokens = value (total_creation counts) in
    let ephemeral_5m_input_tokens = value counts.short in
    let ephemeral_1h_input_tokens = value counts.long in
    let cache_write_breakdown =
      allocation ~creation:counts.creation ~default:counts.short ~hour:counts.long ~extended:Absent
    in
    let inferred_write_lifetime =
      Types.single_cache_write_lifetime ~total:total_input_tokens ~requested:None
        ~default_bucket:(Some Types.Provider_default) cache_write_breakdown
    in
    { total_input_tokens; ephemeral_5m_input_tokens; ephemeral_1h_input_tokens
    ; inferred_write_lifetime; cache_write_breakdown }
  ;;

  let anthropic_creation usage = creation_breakdown (anthropic_fields usage)
  let anthropic_read usage = value (anthropic_read_field usage)
end

module Timing = struct
  open Field

  let number fields key =
    let finite n = if Float.is_finite n && n >= 0. then Reported n else Invalid in
    match member key fields with
    | Absent -> Absent
    | Reported (`Int n) -> finite (float_of_int n)
    | Reported (`Float n) -> finite n
    | Reported (`Intlit s) ->
      (match float_of_string_opt s with None -> Invalid | Some n -> finite n)
    | Invalid | Reported _ -> Invalid
  ;;

  let ollama_counter fields key =
    match member key fields with
    | Absent -> Absent
    | Reported (`Int n) when n >= 0 -> Reported n
    | Reported (`Intlit s) ->
      (match int_of_string_opt s with Some n when n >= 0 -> Reported n | _ -> Invalid)
    | Reported (`Float n) when n >= 0. && n < float_of_int max_int && Float.is_integer n ->
      Reported (int_of_float n)
    | Invalid | Reported _ -> Invalid
  ;;

  type ollama_cache =
    | No_cache_field
    | Invalid_inclusive
    | Invalid_exclusive
    | Invalid_cache
    | Inclusive of int
    | Exclusive of int

  let ollama_cache json =
    let nested section key =
      match member section json with
      | Reported (`Assoc _ as fields) -> ollama_counter fields key
      | Absent | Reported _ -> Absent
      | Invalid ->
        (* A repeated container is ambiguous only if one copy actually
           carries the counter. Empty timing objects do not replace usage. *)
        match json with
        | `Assoc fields when List.exists (function
            | name, `Assoc values -> String.equal name section && List.mem_assoc key values
            | _ -> false) fields -> Invalid
        | _ -> Absent
    in
    let inclusive =
      agree (ollama_counter json "prompt_eval_cached_count")
        (agree (nested "prompt_tokens_details" "cached_tokens")
           (ollama_counter json "cached_tokens"))
    and exclusive =
      agree (ollama_counter json "cache_n") (nested "timings" "cache_n")
    in
    match inclusive, exclusive with
    | Absent, Absent -> No_cache_field
    | Reported count, Absent -> Inclusive count
    | Absent, Reported count -> Exclusive count
    | Invalid, Absent -> Invalid_inclusive
    | Absent, Invalid -> Invalid_exclusive
    | (Invalid | Reported _), (Invalid | Reported _) -> Invalid_cache
  ;;

  let ollama_prompt ~prompt_eval_count ~cache =
    match prompt_eval_count with
    | None -> None, None
    | Some n when n < 0 -> None, None
    | Some n ->
      match cache with
      | No_cache_field -> Some n, Some n
      | Invalid_inclusive -> Some n, None
      | Invalid_exclusive -> None, Some n
      | Invalid_cache -> None, None
      | Inclusive read ->
        Some n, (if read >= 0 && read <= n then Some (n - read) else None)
      | Exclusive read -> Json_util.checked_add_non_negative n read, Some n
  ;;

  let ollama_fields json =
    ollama_counter json "prompt_eval_count", ollama_counter json "eval_count"
  ;;

  type ollama_counts =
    { evaluated : int option
    ; decoded : int option
    ; invalid_count : bool
    }

  let ollama_counts json =
    let prompt, output = ollama_fields json in
    if prompt = Absent && output = Absent then None
    else
      Some { evaluated = value prompt; decoded = value output
           ; invalid_count = prompt = Invalid || output = Invalid }
  ;;

  let ollama_ms fields key = Option.map (fun ns -> ns /. 1e6) (value (number fields key))

  let section json name =
    match member name json with
    | Reported (`Assoc _ as fields) -> Reported fields
    | Absent | Reported `Null -> Absent
    | Invalid | Reported _ -> Invalid
  ;;

  let read fields f =
    match fields with Reported fields -> f fields | Absent -> Absent | Invalid -> Invalid

  let group ~json ~times ~usage ~count_key ~duration_key ~rate_key ~rate_alias ~tokens ~alternate =
    let rate fields = agree (number fields rate_key) (number fields rate_alias) in
    let usage_rate = read usage rate in
    let per_second = agree (read times rate) (agree (number json rate_alias) usage_rate) in
    let duration = read times (fun fields -> number fields duration_key) in
    let n =
      match read times (fun fields -> count fields count_key) with
      | Absent when duration = Absent && Option.is_some (value usage_rate) ->
        (* MLX reports a count and rate together in usage. Never pair that
           count with a duration from another component. *)
        read usage (fun fields -> aliases fields tokens alternate)
      | (Absent | Invalid | Reported _) as field -> field
    in
    let ms =
      match duration with
      | Reported ms -> Some ms
      | Invalid -> None
      | Absent ->
        (match value n, value per_second with
         | Some n, Some rate when rate > 0. ->
           let derived = float_of_int n *. 1000. /. rate in
           if Float.is_finite derived then Some derived else None
         | None, _ | Some _, _ -> None)
    in
    value n, ms, value per_second
  ;;

  let chat json =
    let times = section json "timings" in
    let usage = section json "usage" in
    let group = group ~json ~times ~usage in
    let prompt_n, prompt_ms, prompt_per_second =
      group ~count_key:"prompt_n" ~duration_key:"prompt_ms"
        ~rate_key:"prompt_per_second" ~rate_alias:"prompt_tps"
        ~tokens:"prompt_tokens" ~alternate:"input_tokens"
    in
    let predicted_n, predicted_ms, predicted_per_second =
      group ~count_key:"predicted_n" ~duration_key:"predicted_ms"
        ~rate_key:"predicted_per_second" ~rate_alias:"generation_tps"
        ~tokens:"completion_tokens" ~alternate:"output_tokens"
    in
    match times, prompt_per_second, predicted_per_second with
    | (Absent | Invalid), None, None -> None
    | Reported _, _, _ | _, Some _, _ | _, _, Some _ ->
      let cache_n = value (read times (fun fields -> count fields "cache_n")) in
      Some { Types.prompt_n; prompt_ms; prompt_per_second; predicted_n; predicted_ms;
             predicted_per_second; cache_n }
  ;;

  let merge_chat ~(previous : Types.inference_timings option)
      (update : Types.inference_timings option) =
    match previous, update with
    | _, None -> previous
    | None, Some _ -> update
    | Some prior, Some next ->
      let prompt =
        match next.prompt_n, next.prompt_ms, next.prompt_per_second with
        | None, None, None -> prior
        | _ -> next
      in
      let decode =
        match next.predicted_n, next.predicted_ms, next.predicted_per_second with
        | None, None, None -> prior
        | _ -> next
      in
      Some { Types.prompt_n = prompt.prompt_n; prompt_ms = prompt.prompt_ms
           ; prompt_per_second = prompt.prompt_per_second
           ; predicted_n = decode.predicted_n; predicted_ms = decode.predicted_ms
           ; predicted_per_second = decode.predicted_per_second
           ; cache_n = (match next.cache_n with None -> prior.cache_n | Some _ as n -> n) }
  ;;
end

module Token_usage = struct
  open Field

  type observation =
    { input : int field
    ; output : int field
    ; reasoning : int field
    ; tool_prompt : int field
    ; cache : Cache_usage.counts
    ; timing : int field
    }

  let empty =
    { input = Absent; output = Absent; reasoning = Absent
    ; tool_prompt = Absent; cache = Cache_usage.empty; timing = Absent }
  let invalid =
    { input = Invalid; output = Invalid; reasoning = Invalid
    ; tool_prompt = Invalid; cache = Cache_usage.invalid; timing = Invalid }

  let chat_metadata_only json =
    match member "choices" json with
    | Reported (`List []) ->
      (match member "usage" json with
       | Absent | Reported (`Null | `Assoc []) -> true
       | Invalid | Reported _ -> false)
    | Absent | Invalid | Reported _ -> false
  ;;

  let details json name = nested json name "reasoning_tokens"

  (* Gemini bills both kinds of input and both kinds of output. A
     terminal refusal may report thoughts without a candidate. Preserve
     missing versus zero for each direction, as in Gemini_usage.billed. *)
  let gemini_billed_count first extra =
    match first, extra with
    | Invalid, _ | _, Invalid -> Invalid
    | Absent, x | x, Absent -> x
    | Reported a, Reported b ->
      (match Json_util.checked_add_non_negative a b with
       | Some count -> Reported count
       | None -> Invalid)
  ;;

  (* Keep the four cumulative counters separate across sparse frames. Adding
     an extra before merging would either lose the base or add it twice. *)
  let normalize codec observed =
    match codec with
    | Gemini_generate_content ->
      { observed with
        input = gemini_billed_count observed.input observed.tool_prompt
      ; output = gemini_billed_count observed.output observed.reasoning }
    | Anthropic_messages | Openai_chat | Glm_chat | Openai_responses | Ollama_chat -> observed
  ;;

  let frame codec json =
    let envelope =
      match codec with
      | Openai_chat | Glm_chat -> (match json with `List (first :: _) -> first | _ -> json)
      | Anthropic_messages | Openai_responses | Gemini_generate_content | Ollama_chat -> json
    in
    let timing = match codec with
      | Openai_chat | Glm_chat -> Cache_usage.timing envelope
      | Anthropic_messages | Openai_responses | Gemini_generate_content | Ollama_chat -> Absent
    in
    let usage = match codec with
      | Gemini_generate_content -> member "usageMetadata" envelope
      | Ollama_chat -> Reported envelope
      | Openai_chat | Glm_chat | Anthropic_messages | Openai_responses ->
        member "usage" envelope
    in
    match usage with
    | Absent | Reported `Null -> if timing = Absent then empty else { empty with timing }
    | Invalid -> invalid
    | Reported fields ->
      let cache = Cache_usage.of_usage codec fields in
      (match codec with
       | Openai_chat | Glm_chat ->
         { cache; timing
         ; input = aliases fields "prompt_tokens" "input_tokens"
         ; output = aliases fields "completion_tokens" "output_tokens"
         ; reasoning = details fields "completion_tokens_details"
         ; tool_prompt = Absent
         }
       | Anthropic_messages | Openai_responses ->
         { cache; timing
         ; input = count fields "input_tokens"
         ; output = count fields "output_tokens"
         ; reasoning = details fields "output_tokens_details"
         ; tool_prompt = Absent
         }
       | Gemini_generate_content ->
         { cache; timing
         ; input = optional_count fields "promptTokenCount"
         ; output = optional_count fields "candidatesTokenCount"
         ; reasoning = optional_count fields "thoughtsTokenCount"
         ; tool_prompt = optional_count fields "toolUsePromptTokenCount"
         }
       | Ollama_chat ->
         let prompt, output = Timing.ollama_fields fields in
         let kv = Timing.ollama_cache fields in
         let input =
           match prompt with
           | Invalid -> Invalid
           | Absent -> Absent
           | Reported n ->
             (match Timing.ollama_prompt ~prompt_eval_count:(Some n) ~cache:kv with
              | Some count, _ -> Reported count
              | None, _ -> Invalid)
         in
         let read = match kv with
           | Timing.No_cache_field -> Absent
           | Invalid_cache | Invalid_inclusive | Invalid_exclusive -> Invalid
           | Inclusive count | Exclusive count -> Reported count
         in
         { cache = { cache with read }; timing; input; output
         ; reasoning = Absent; tool_prompt = Absent })
  ;;

  let merge codec previous next =
    if next == empty then previous
    else if previous == empty then next
    else
      { input = (if next.input = Absent then previous.input else next.input)
      ; output = replace codec previous.output next.output
      ; reasoning = replace codec previous.reasoning next.reasoning
      ; tool_prompt = replace codec previous.tool_prompt next.tool_prompt
      ; timing = replace codec previous.timing next.timing
      ; cache = Cache_usage.merge codec previous.cache next.cache
      }
  ;;

  let observe codec previous json =
    let next = frame codec json in
    match codec with
    | Ollama_chat -> next
    | Openai_chat | Glm_chat | Anthropic_messages | Openai_responses | Gemini_generate_content ->
      merge codec previous next
  ;;

  (* Messages counts regular input separately. The cache components are
     optional. A rejected component must never act like an omitted one. *)
  let inclusive_input observed =
    let creation = Cache_usage.total_creation observed.cache in
    match observed.input, creation, observed.cache.read with
    | Invalid, _, _ | _, Invalid, _ | _, _, Invalid -> Invalid
    | Absent, _, _ -> Absent
    | Reported exclusive, (Absent | Reported _), (Absent | Reported _) ->
      let amount field = Option.value (value field) ~default:0 in
      match Cache_usage.anthropic_input ~exclusive ~creation:(amount creation)
              ~read:(amount observed.cache.read) with
      | None -> Invalid
      | Some n -> Reported n
  ;;

  type anthropic_wire_usage =
    | Usage_unreported
    | Input_rejected
    | Input_reported of
        { exclusive_input_tokens : int
        ; output_tokens : int option
        ; cache : Types.reported_cache_usage
        }

  let anthropic_wire_usage json =
    match optional_member "usage" json with
    | Absent -> Usage_unreported
    | Invalid -> Input_rejected
    | Reported _ ->
      let observed = frame Anthropic_messages json in
      match observed.input, inclusive_input observed with
      | Reported exclusive_input_tokens, Reported _ ->
        Input_reported
          { exclusive_input_tokens
          ; output_tokens = value observed.output
          ; cache = Cache_usage.resolve Anthropic_messages observed.cache
          }
      | (Absent | Invalid), _ | Reported _, (Absent | Invalid) -> Input_rejected
  ;;

  let anthropic_event previous json =
    let update = frame Anthropic_messages json in
    let observed = merge Anthropic_messages previous update in
    let creation = update.cache.creation <> Absent || update.cache.short <> Absent
                   || update.cache.long <> Absent in
    let input = creation || update.input <> Absent || update.cache.read <> Absent in
    let writes = Cache_usage.creation_breakdown observed.cache in
    let total = if input then inclusive_input observed else Absent in
    let delta : Types.delta_usage =
      { input_tokens = value total
      ; input_snapshot = total <> Absent
      ; output_snapshot = false
      ; output_tokens = value update.output
      ; cache_creation_input_tokens = (if creation then writes.total_input_tokens else None)
      ; cache_read_input_tokens = value update.cache.read
      ; cache_write_lifetime = (if creation then writes.inferred_write_lifetime else None)
      ; cache_write_breakdown = (if creation then writes.cache_write_breakdown else None)
      ; reasoning_tokens = None
      ; cache_read_snapshot = false
      ; cache_write_updates = []
      ; cache_snapshot = false
      ; gateway_spend = None
      ; cost_usd = None
      }
    in
    observed, delta
  ;;

  let cache_counts codec observed =
    match codec with
    | Openai_chat | Glm_chat ->
      Cache_usage.resolve ?cache_n:(value observed.timing) ?input_tokens:(value observed.input)
        codec observed.cache
    | Openai_responses | Anthropic_messages | Gemini_generate_content | Ollama_chat ->
      Cache_usage.resolve codec observed.cache
  ;;

  let usage_changed codec ~before observed =
    before != observed
    && (before.input <> observed.input || before.output <> observed.output
        || before.cache <> observed.cache
        || (cache_counts codec before).cache_read_input_tokens
           <> (cache_counts codec observed).cache_read_input_tokens)
  ;;

  let write_details codec observed =
    match codec with
    | Anthropic_messages ->
      let writes = Cache_usage.creation_breakdown observed.cache in
      writes.inferred_write_lifetime, writes.cache_write_breakdown
    | Openai_chat | Glm_chat | Openai_responses ->
      None, Cache_usage.openai_allocation observed.cache
    | Gemini_generate_content | Ollama_chat -> None, None
  ;;

  (* The integer allocation alone cannot distinguish an omitted lifetime
     from an explicit zero. Carry the fields named on the wire and overlay
     each independently before applying the ordinary allocation rules. *)
  let overlay_cache_writes ~(previous : Types.delta_usage) (delta : Types.delta_usage) =
    if delta.cache_snapshot then delta
    else if delta.cache_write_updates = [] && delta.cache_creation_input_tokens = None
            && delta.cache_write_breakdown = None then
      { delta with
        cache_creation_input_tokens = previous.cache_creation_input_tokens
      ; cache_write_breakdown = previous.cache_write_breakdown
      ; cache_write_updates = previous.cache_write_updates }
    else
      let rejected (d : Types.delta_usage) key =
        Option.exists (fun (b : Types.cache_write_breakdown) -> List.mem key b.rejected_fields)
          d.cache_write_breakdown
      in
      let supplied (d : Types.delta_usage) key =
        match d.cache_write_updates with
        | _ :: _ as fields -> List.mem key fields
        | [] ->
          (* Old events carried a complete allocation when supplied, but
             still reported or rejected the flat total independently. *)
          (match key with
           | Types.Write_total -> Option.is_some d.cache_creation_input_tokens || rejected d key
           | Default_bucket | One_hour_bucket | Twelve_hour_bucket ->
             Option.is_some d.cache_write_breakdown)
      in
      let field key get =
        let source = if supplied delta key then delta else previous in
        if rejected source key then Invalid
        else if not (supplied source key) then Absent
        else
          match get source with
          | Some n when n >= 0 -> Reported n
          | Some _ | None -> Invalid
      in
      let bucket key get = field key (fun d -> Option.map get d.cache_write_breakdown) in
      let creation = field Types.Write_total (fun d -> d.cache_creation_input_tokens) in
      let default = bucket Types.Default_bucket (fun b -> b.provider_default_input_tokens) in
      let hour = bucket Types.One_hour_bucket (fun b -> b.one_hour_input_tokens) in
      let extended = bucket Types.Twelve_hour_bucket (fun b -> b.twelve_hour_input_tokens) in
      (* Messages and older events report a lifetime group. As in
         [Cache_usage.resolve], a rejected group preserves the last
         reported total for diagnostics. The rejection remains binding.
         A named sparse update can explicitly withdraw the count. *)
      let reported =
        match creation, delta.cache_write_updates with
        | Invalid, [] -> previous.cache_creation_input_tokens
        | Invalid, _ :: _ | (Absent | Reported _), _ -> value creation
      in
      { delta with
        cache_creation_input_tokens = reported
      ; cache_write_updates = Cache_usage.write_updates ~creation ~default ~hour ~extended
      ; cache_write_breakdown = Cache_usage.allocation ~creation ~default ~hour ~extended }
  ;;

  let with_usage codec observed (delta : Types.delta_usage) =
    let delta =
      match codec with
      | Openai_chat | Glm_chat | Openai_responses ->
        (* A malformed update withdraws a reading. Omission keeps the
           last observation until another explicit value is supplied. *)
        { delta with
          input_snapshot = observed.input <> Absent
        ; input_tokens = value observed.input
        ; output_snapshot = observed.output <> Absent
        ; output_tokens = value observed.output
        ; reasoning_tokens = value observed.reasoning
        ; cache_write_updates =
            Cache_usage.write_updates ~creation:observed.cache.creation
              ~default:observed.cache.short ~hour:Absent ~extended:observed.cache.long }
      | Anthropic_messages | Ollama_chat | Gemini_generate_content -> delta
    in
    let cache = cache_counts codec observed in
    let cache_write_lifetime, cache_write_breakdown = write_details codec observed in
    { delta with
      cache_creation_input_tokens = cache.cache_creation_input_tokens
    ; cache_read_input_tokens = cache.cache_read_input_tokens
    ; cache_snapshot = true
    ; cache_write_lifetime
    ; cache_write_breakdown
    }
  ;;

  (* Raw stream decoders emit sparse updates. A cumulative snapshot is
     only available after merging frames. Use the same uniqueness and
     alias agreement checks at both boundaries. *)
  let openai_delta codec ~include_timing json =
    match member "usage" json with
    | Absent | Reported `Null -> None
    | (Invalid | Reported _) as reading ->
      let observation = frame codec json in
      let observation =
        if include_timing then observation else { observation with timing = Absent }
      in
      let delta = with_usage codec observation Types.empty_delta_usage in
      let fields = match reading with
        | Reported (`Assoc _ as obj) -> Some obj
        | Absent | Invalid | Reported _ -> None
      in
      (* A rejected envelope has no usable cache fields. A valid sparse
         packet updates just the counts it supplies. *)
      let sparse =
        { delta with
          cache_read_snapshot = observation.cache.read <> Absent
        ; cache_snapshot = Option.is_none fields }
      in
      Some (fields, sparse)
  ;;

  let chat_delta ~include_timing = openai_delta Openai_chat ~include_timing
  let responses_delta json =
    Option.map snd (openai_delta Openai_responses ~include_timing:false json)
  ;;

  let missing_prompt observed =
    observed.input = Absent && observed.cache.read <> Absent
  ;;

  let iter_events codec observed emit (events : Types.sse_event list) =
    match codec with
    | Gemini_generate_content | Ollama_chat ->
      let observed = normalize codec observed in
      (* Compatibility records cannot express a withdrawn direction.
         Replay the actual observations, keeping the other direction. *)
      List.iter (function
        | Types.MessageDelta frame
          when Option.is_some frame.usage || observed.input = Invalid || observed.output = Invalid
               || missing_prompt observed
               || (codec = Ollama_chat && (observed.input <> Absent || observed.output <> Absent)) ->
          let usage =
            { Types.empty_delta_usage with
              input_snapshot = observed.input <> Absent || missing_prompt observed
            ; input_tokens = value observed.input
            ; output_snapshot = observed.output <> Absent
            ; output_tokens = value observed.output
            ; reasoning_tokens = value observed.reasoning
            ; cache_snapshot = true
            ; cache_read_input_tokens = value observed.cache.read }
          in
          emit (Types.MessageDelta { frame with usage = Some usage })
        | (MessageDelta _ | MessageStart _ | Connected | MessageStop
          | ContentBlockStart _ | ContentBlockDelta _ | ContentBlockStop _
          | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping
          | Timeout _ | StreamIncomplete _ | SSEError _ | NDJSONError _ | SSEParseFailed _
          | SSEUndeclaredReasoningMember _ | NDJSONParseFailed _ | SSEUnknownEventType _
          | SSEUnsupportedPart _ | SSEUnsupportedResponse _) as event -> emit event) events
    | Anthropic_messages | Openai_chat | Glm_chat | Openai_responses ->
      let rec iter (events : Types.sse_event list) =
        match events with
        | [] -> ()
        | [ (MessageStart { usage = Some _; _ } as start) ] ->
          (* A start with lifetime details already has its own delta.
             Even without details a flat start cannot encode absence. *)
          emit start;
          let usage = with_usage codec observed Types.empty_delta_usage in
          if Option.is_none usage.cache_creation_input_tokens
             || Option.is_none usage.cache_read_input_tokens
             || observed.input = Invalid || observed.output = Invalid
          then emit (Types.MessageDelta { stop_reason = None; usage = Some usage })
        | MessageDelta ({ usage = None; _ } as frame) :: rest
          when codec = Openai_responses &&
               (observed.cache <> Cache_usage.empty || observed.input = Invalid || observed.output = Invalid) ->
          (* The Responses reader can omit a malformed terminal usage.
             Preserve the accepted or withdrawn cache evidence at this stop. *)
          let usage = with_usage codec observed Types.empty_delta_usage in
          emit (Types.MessageDelta { frame with usage = Some usage });
          iter rest
        | MessageDelta ({ usage = Some delta; _ } as frame) :: rest ->
          let usage = with_usage codec observed delta in
          emit (Types.MessageDelta { frame with usage = Some usage });
          iter rest
        | ((MessageDelta { usage = None; _ } | MessageStart _ | Connected | MessageStop
           | ContentBlockStart _ | ContentBlockDelta _ | ContentBlockStop _
           | InlineContentReplay _ | ResponsesOutputItems _ | PromptProgress _ | Ping
           | Timeout _ | StreamIncomplete _ | SSEError _ | NDJSONError _ | SSEParseFailed _
           | SSEUndeclaredReasoningMember _ | NDJSONParseFailed _ | SSEUnknownEventType _
           | SSEUnsupportedPart _ | SSEUnsupportedResponse _) as event) :: rest ->
          emit event;
          iter rest
      in
      iter events
  ;;

  let invalid_cache_partition codec observed =
    match codec with
    | Anthropic_messages -> inclusive_input observed = Invalid
    | Gemini_generate_content | Ollama_chat -> observed.input = Invalid || missing_prompt observed
    | Openai_chat | Glm_chat | Openai_responses ->
      observed.input = Invalid || observed.cache.creation = Invalid
  ;;

  let prefill_cache_hit observed response =
    match Types.cache_hit response with
    | Some _ as hit -> hit
    | None
      when Option.is_none response.usage && observed.cache.read = Absent
           && (match Types.cache_partition ~input_tokens:None response.telemetry with
               | Cache_rejected _ -> false
               | Cache_reported _ | Cache_unreported -> true)
           && observed.input = Absent
           && Option.is_none (Types.reported_tokens response).reported_input_tokens ->
      (* Native timing-only frames describe actual prefill activity even
         when no prompt count exists to attribute tokens to billing. *)
      Option.map (fun n -> n > 0) (value observed.timing)
    | None -> None
  ;;

  let charge_only = function
    | Some amount when Float.is_finite amount && amount >= 0. ->
      Some { Types.zero_api_usage with cost_usd = Some amount }
    | Some _ | None -> None
  ;;

  let compatibility_usage (usage : Types.delta_usage) : Types.api_usage option =
    if (usage.input_snapshot && Option.is_none usage.input_tokens)
       || (usage.output_snapshot && Option.is_none usage.output_tokens)
    then charge_only usage.cost_usd
    else
      Some
        { input_tokens = Option.value usage.input_tokens ~default:0
        ; output_tokens = Option.value usage.output_tokens ~default:0
        ; cache_creation_input_tokens = Option.value usage.cache_creation_input_tokens ~default:0
        ; cache_read_input_tokens = Option.value usage.cache_read_input_tokens ~default:0
        ; cost_usd = usage.cost_usd
        }
  ;;

  let attach codec observed (response : Types.api_response) =
    let observed = normalize codec observed in
    let base = Option.value response.telemetry ~default:Types.default_inference_telemetry in
    let base = match codec with
      | Anthropic_messages | Openai_chat | Glm_chat | Openai_responses ->
        let cache_write_lifetime, cache_write_breakdown = write_details codec observed in
        { base with cache_write_lifetime; cache_write_breakdown }
      | Gemini_generate_content | Ollama_chat -> base
    in
    let timings, reported_cache_usage =
      match codec with
      | Ollama_chat ->
        (* Ollama_wire resolves inclusive and exclusive cache counts from
           a whole reading, including cache-only observations. *)
        base.timings, base.reported_cache_usage
      | Openai_chat | Glm_chat ->
        let cache_n = value observed.timing in
        let timings = Option.map (fun (t : Types.inference_timings) -> { t with cache_n })
            base.timings in
        timings, Some (cache_counts codec observed)
      | Anthropic_messages | Openai_responses | Gemini_generate_content ->
        base.timings, Some (cache_counts codec observed)
    in
    let input = match codec with
      | Anthropic_messages -> inclusive_input observed
      | Openai_chat | Glm_chat | Ollama_chat | Gemini_generate_content | Openai_responses ->
        observed.input
    in
    let usage =
      match response.usage, reported_cache_usage with
      | Some u, _ when (codec = Openai_chat || codec = Glm_chat || codec = Openai_responses)
                       && (input = Invalid || observed.output = Invalid) ->
        charge_only u.cost_usd
      | Some _, _ when (codec = Gemini_generate_content || codec = Ollama_chat)
                       && (input = Invalid || observed.output = Invalid || missing_prompt observed) -> None
      | Some _, _ when codec = Anthropic_messages && input = Invalid -> None
      | Some u, Some captured ->
        let cache_read_input_tokens = Option.value captured.cache_read_input_tokens ~default:0 in
        let cache_creation_input_tokens = Option.value captured.cache_creation_input_tokens ~default:0 in
        let input_tokens =
          match codec with
          | Anthropic_messages -> Option.value (value input) ~default:0
          | Openai_chat | Glm_chat | Ollama_chat | Gemini_generate_content | Openai_responses ->
            u.input_tokens
        in
        Some { u with input_tokens; cache_read_input_tokens; cache_creation_input_tokens }
      | None, _ | Some _, None -> response.usage
    in
    (* The integer compatibility record cannot tell an explicit zero from
       an omitted direction. Only the validated provider fields can. *)
    let reported_token_usage : Types.reported_token_usage =
      { reported_input_tokens = value input; reported_output_tokens = value observed.output }
    in
    { response with usage; telemetry =
        Some { base with timings; reported_token_usage = Some reported_token_usage
                       ; invalid_cache_partition = invalid_cache_partition codec observed
                       ; reasoning_tokens = value observed.reasoning; reported_cache_usage } }
  ;;

  let subtotal (response : Types.api_response) =
    match response.telemetry with
    | Some { reported_token_usage =
               Some { reported_input_tokens = Some input; reported_output_tokens = Some output }; _ } ->
      (match Types.cache_partition ~input_tokens:(Some input) response.telemetry, response.usage with
       | Cache_rejected _, _ -> None
       | _, Some usage
         when usage.input_tokens = input && usage.output_tokens = output && output >= 0
              && Prompt_cache_counts.consistent ~input:(Some input)
                   ~read:(Some usage.cache_read_input_tokens) ~write:(Some usage.cache_creation_input_tokens)
              && Option.fold ~none:true ~some:(fun cost -> Float.is_finite cost && cost >= 0.) usage.cost_usd ->
         Some usage
       | _, None when input = 0 && output = 0 -> Some Types.zero_api_usage
       | (Cache_reported _ | Cache_unreported), _ -> None)
    | Some _ | None -> None
  ;;
end

module Stream_model = struct
  type observation = Missing | Reported of string | Conflict

  let empty = Missing

  let observe current name =
    if String.trim name = "" then current
    else match current with
      | Missing -> Reported name
      | Reported prior when String.equal prior name -> current
      | Reported _ | Conflict -> Conflict
  ;;

  let observe_response current json =
    match Field.member "model" json with
    | Reported (`String name) -> observe current name
    | Reported `Null | Absent -> current
    | Reported _ | Invalid -> Conflict
  ;;

  let attach codec observation (response : Types.api_response) =
    let set reported_model =
      let telemetry = Option.value response.telemetry ~default:Types.default_inference_telemetry in
      { response with telemetry = Some { telemetry with reported_model = Some reported_model } }
    in
    match observation, Types.reported_model_id response with
    | Missing, _ -> response
    | Reported name, Some prior when String.equal name prior -> response
    | Reported _, Some _ | Conflict, _ -> set Types.Conflicting_stream_models
    | Reported name, None ->
      (match codec with
       | Ollama_chat ->
         (* Ollama identifies the model on each NDJSON row. There is no
            message prelude to wait for, and no need to manufacture one. *)
         { (set (Types.Provider_reported_model name)) with model = name }
       | Openai_chat | Openai_responses | Glm_chat ->
         set (Types.Unpaired_stream_model name)
       | Gemini_generate_content | Anthropic_messages -> response)
  ;;
end
