let count key usage =
  match Json_util.assoc_member_opt key usage with
  | Some (`Int count) -> Some (Json_util.clamp_non_negative count)
  | Some (`Intlit digits) ->
    Option.map Json_util.clamp_non_negative (int_of_string_opt digits)
  | Some (`Null | `Bool _ | `Float _ | `String _ | `Assoc _ | `List _) | None -> None
;;

let reported response =
  match Json_util.assoc_member_opt "usage" response with
  | Some (`Assoc _ as usage) ->
    let { Types.cache_creation_input_tokens; cache_read_input_tokens }
      : Types.reported_cache_usage
      =
      Provider_http_codec.Cache_usage.responses usage
    in
    Some
      { Types.empty_delta_usage with
        input_tokens = count "input_tokens" usage
      ; output_tokens = count "output_tokens" usage
      ; cache_creation_input_tokens
      ; cache_read_input_tokens
      ; reasoning_tokens =
          Option.bind
            (Json_util.assoc_member_opt "output_tokens_details" usage)
            (count "reasoning_tokens")
      ; cache_write_breakdown = Provider_http_codec.Cache_usage.responses_breakdown usage
      }
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) | None ->
    None
;;

let counted (usage : Types.delta_usage) : Types.api_usage =
  let count = Option.value ~default:0 in
  { input_tokens = count usage.input_tokens
  ; output_tokens = count usage.output_tokens
  ; cache_creation_input_tokens = count usage.cache_creation_input_tokens
  ; cache_read_input_tokens = count usage.cache_read_input_tokens
  ; cost_usd = usage.cost_usd
  }
;;
