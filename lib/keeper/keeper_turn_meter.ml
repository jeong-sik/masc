type last_request =
  | Unreported
  | Reported of Keeper_usage_resolution.sample

type t =
  { started : Mtime.t
  ; usage : Agent_core.Types.usage_stats
    (* Totals and pricing gaps as Agent Core keeps them for its own run:
       a response without usage counts in [missing_usage_responses], a
       response without a cost leaves a [pricing_gap]. *)
  ; last : last_request option  (* [None] until the turn's first response. *)
  }

let start ~started = { started; usage = Agent_core.Types.empty_usage; last = None }

let observe meter ~model (sample : Keeper_usage_resolution.sample option) =
  let sample =
    match sample with
    | Some s when s.input_tokens < 0 || s.output_tokens < 0 -> None
    | Some _ | None -> sample
  in
  { meter with
    usage =
      Agent_core.Agent_turn.accumulate_usage
        ~current_usage:meter.usage
        ~response_model:(Some model)
        ~response_usage:(Option.map Keeper_usage_resolution.spend_usage sample)
  ; last =
      Some
        (match sample with
         | Some sample -> Reported sample
         | None -> Unreported)
  }
;;

let round meter = meter.usage.api_calls + 1

let group_digits n =
  let digits = string_of_int n in
  let length = String.length digits in
  let buffer = Buffer.create (length + (length / 3)) in
  String.iteri
    (fun index digit ->
      if index > 0 && (length - index) mod 3 = 0 then Buffer.add_char buffer ',';
      Buffer.add_char buffer digit)
    digits;
  Buffer.contents buffer
;;

type cache_share = Unknown | Empty_input | Percent of float

let last_request_cache meter =
  match meter.last with
  | None | Some Unreported -> Unknown
  | Some (Reported s) ->
    (match Prompt_cache_counts.make ~input:s.input_tokens
             ~read:s.cache_read_input_tokens ~write:s.cache_creation_input_tokens with
     | None -> Unknown
     | Some counts ->
       match Prompt_cache_counts.percent counts with
       | None -> Empty_input
       | Some percent -> Percent percent)
;;

let last_request_text meter =
  match meter.last with
  | None -> None
  | Some Unreported -> Some "last request usage unknown"
  | Some (Reported sample) ->
    let cache =
      match last_request_cache meter with
      | Unknown -> " (cache unknown)"
      | Empty_input -> ""
      | Percent share when share > 0. && share < 0.01 -> " (cache <0.01%)"
      | Percent share when share > 99.99 && share < 100. -> " (cache >99.99%)"
      | Percent share -> Printf.sprintf " (cache %.4g%%)" share
    in
    Some (Printf.sprintf "last request %s input tokens%s" (group_digits sample.input_tokens) cache)
;;

let totals_text (usage : Agent_core.Types.usage_stats) =
  let reported = usage.api_calls - usage.missing_usage_responses in
  if usage.api_calls > 0 && reported <= 0
  then "this turn usage unknown"
  else (
    let totals =
      Printf.sprintf
        "this turn %s in / %s out"
        (group_digits usage.total_input_tokens)
        (group_digits usage.total_output_tokens)
    in
    if usage.missing_usage_responses > 0
    then
      Printf.sprintf
        "%s (usage unknown for %d of %d requests)"
        totals
        usage.missing_usage_responses
        usage.api_calls
    else totals)
;;

(* One cent: the smallest amount the line writes in dollars and cents. *)
let smallest_shown_usd = 0.01

let cost_text (usage : Agent_core.Types.usage_stats) =
  match usage.pricing_gap with
  | Some _ -> "cost unknown"
  | None when usage.missing_usage_responses > 0 -> "cost unknown"
  | None when usage.estimated_cost_usd = 0. -> "$0.00"
  | None when usage.estimated_cost_usd < smallest_shown_usd -> Printf.sprintf "<$%.2f" smallest_shown_usd
  | None -> Printf.sprintf "$%.2f" usage.estimated_cost_usd
;;

let elapsed_text ~started ~now =
  let seconds =
    Int64.to_int (Int64.div (Mtime.Span.to_uint64_ns (Mtime.span started now)) 1_000_000_000L)
  in
  if seconds < 60
  then Printf.sprintf "%ds" seconds
  else if seconds < 3600
  then Printf.sprintf "%dm %ds" (seconds / 60) (seconds mod 60)
  else Printf.sprintf "%dh %dm" (seconds / 3600) (seconds mod 3600 / 60)
;;

let render meter ~now =
  let fields =
    [ Some (Printf.sprintf "round %d" (round meter))
    ; last_request_text meter
    ; Some (totals_text meter.usage)
    ; Some (cost_text meter.usage)
    ; Some (elapsed_text ~started:meter.started ~now)
    ]
  in
  "meter: " ^ String.concat " · " (List.filter_map Fun.id fields)
;;
