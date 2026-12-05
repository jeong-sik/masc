type mode =
  | Every_round
  | First_round

let mode_to_string = function
  | Every_round -> "every_round"
  | First_round -> "first_round"
;;

let all_modes = [ Every_round; First_round ]
let valid_mode_strings = List.map mode_to_string all_modes

let mode_of_string raw =
  List.find_opt (fun mode -> String.equal (mode_to_string mode) raw) all_modes
;;

let carried_on_round mode ~post_tool_round =
  match mode with
  | Every_round -> true
  | First_round -> not post_tool_round
;;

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

let observe meter ~model sample =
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
  let digits = string_of_int (Int.max 0 n) in
  let length = String.length digits in
  let buffer = Buffer.create (length + (length / 3)) in
  String.iteri
    (fun index digit ->
      if index > 0 && (length - index) mod 3 = 0 then Buffer.add_char buffer ',';
      Buffer.add_char buffer digit)
    digits;
  Buffer.contents buffer
;;

let last_request_text = function
  | Unreported -> "last request usage unknown"
  | Reported (sample : Keeper_usage_resolution.sample) ->
    let cache =
      match sample.cache_read_input_tokens with
      | None -> " (cache unknown)"
      | Some _ when sample.input_tokens <= 0 -> ""
      | Some read ->
        (* [input_tokens] is the inclusive prompt total, cache reads included
           (Llm_provider.Types.api_usage). *)
        Printf.sprintf
          " (cache %.0f%%)"
          (100. *. float_of_int (Int.max 0 read) /. float_of_int sample.input_tokens)
    in
    Printf.sprintf "last request %s input tokens%s" (group_digits sample.input_tokens) cache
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
    ; Option.map last_request_text meter.last
    ; Some (totals_text meter.usage)
    ; Some (cost_text meter.usage)
    ; Some (elapsed_text ~started:meter.started ~now)
    ]
  in
  "meter: " ^ String.concat " · " (List.filter_map Fun.id fields)
;;
