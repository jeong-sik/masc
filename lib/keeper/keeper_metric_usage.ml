module Resolution = Keeper_usage_resolution
module Evidence = Usage_counter_evidence

type 'a reading = Reported of 'a | Unreported | Unread
type tokens = { input : int; output : int; total : int }
type t =
  { tokens : tokens reading
  ; cache : Prompt_cache_counts.t reading
  ; resolution : Resolution.t reading
  }

let projection (resolution : Resolution.t) =
  let scope = Resolution.scope_of_basis resolution.basis in
  let trust = Resolution.delta_trust resolution in
  let count field = Json_encode.int_opt (Option.map field resolution.delta) in
  let cache field = Json_encode.int_opt (Option.bind resolution.delta field) in
  let total = Option.bind resolution.delta (fun delta ->
    if delta.output_tokens > max_int - delta.input_tokens then None
    else Some (Inference_utils.total_tokens (Resolution.spend_usage delta))) in
  `Assoc
    ([ "usage_scope", `String (Runtime_usage_scope.to_string scope)
     ; "input_tokens", count (fun delta -> delta.input_tokens)
     ; "output_tokens", count (fun delta -> delta.output_tokens)
     ; "cache_creation_tokens", cache (fun delta -> delta.cache_creation_input_tokens)
     ; "cache_read_tokens", cache (fun delta -> delta.cache_read_input_tokens)
     ; "total_tokens", Json_encode.int_opt total
     ; "resolution_status", `String (Resolution.status_to_string resolution.status)
     ] @ Keeper_usage_trust.json_fields trust)
;;

let values key json =
  let fields = match json with `Assoc fields -> fields | _ -> [] in
  List.filter_map (fun (name, value) ->
    if String.equal name key then Some value else None) fields
;;

let count ~optional key usage =
  match values key usage with
  | [ `Int n ] when n >= 0 -> Reported n
  | [ `Null ] -> Unreported
  | [] when optional -> Unreported
  | _ -> Unread
;;

let read_resolution row =
  match values "usage_resolution" row with
  | [] | [ `Null ] -> Unreported
  | [ json ] ->
    (match Resolution.of_json json with Ok value -> Reported value | Error _ -> Unread)
  | _ :: _ :: _ -> Unread
;;

let tokens_of usage input delta =
  match input, count ~optional:false "output_tokens" usage,
        count ~optional:false "total_tokens" usage with
  | Reported input, Reported output, Reported total
    when output <= max_int - input && total = input + output
         && Option.for_all (fun (s : Resolution.sample) ->
              s.input_tokens = input && s.output_tokens = output) delta ->
    Reported { input; output; total }
  | Unreported, Unreported, Unreported when Option.is_none delta -> Unreported
  | (Reported _ | Unreported | Unread), _, _ -> Unread
;;

let cache_of usage input delta =
  let read = count ~optional:true "cache_read_tokens" usage in
  let write = count ~optional:true "cache_creation_tokens" usage in
  match read, write with
  | Unread, _ | _, Unread -> Unread
  | Unreported, (Reported _ | Unreported) ->
    if Option.exists (fun (s : Resolution.sample) -> Option.is_some s.cache_read_input_tokens) delta
    then Unread else Unreported
  | Reported read, (Reported _ | Unreported) ->
    let write = match write with Reported n -> Some n | Unreported | Unread -> None in
    match Prompt_cache_counts.make ~input ~read:(Some read) ~write with
    | Some pair when Option.for_all (fun sample ->
        Keeper_prompt_cache_window.of_sample sample = Some pair) delta -> Reported pair
    | Some _ | None -> Unread
;;

let consistent usage resolution =
  let scope =
    match values "usage_scope" usage with
    | [] -> Option.is_none resolution
    | [ `String raw ] ->
      (match Runtime_usage_scope.of_string raw with
       | Some (Per_request | Turn_total | Conversation_cumulative as scope) ->
         Option.for_all (fun (r : Resolution.t) -> Resolution.scope_of_basis r.basis = scope) resolution
       | Some Usage_scope_unavailable | None -> false)
    | _ -> false
  in
  scope &&
  match values "resolution_status" usage with
  | [] -> Option.is_none resolution
  | [ `String raw ] ->
    (match Resolution.status_of_string raw with
     | Ok (Exact | Exact_cost_unavailable as status) ->
       Option.for_all (fun (r : Resolution.t) -> r.status = status) resolution
     | Ok (Usage_missing | Scope_unavailable | Invalid_observation | Baseline_missing | Counter_regressed)
     | Error _ -> false)
  | _ -> false
;;

let read row =
  let resolution = read_resolution row in
  let rejected = { tokens = Unread; cache = Unread; resolution } in
  match values "usage" row, resolution with
  | [ (`Assoc fields as usage) ], (Reported _ | Unreported) ->
    let input = count ~optional:false "input_tokens" usage in
    let resolved = match resolution with Reported r -> Some r | Unreported | Unread -> None in
    let delta = Option.bind resolved (fun (r : Resolution.t) -> r.delta) in
    let tokens = tokens_of usage input delta in
    let claim = Evidence.declaration fields in
    (match tokens with
     | Unread -> rejected
     | Unreported ->
       if claim = Missing || claim = Not_assessed then
         { tokens; cache = Unreported; resolution }
       else rejected
     | Reported { input; _ } ->
       if not (Evidence.permits_counters claim)
          || Option.exists (fun (r : Resolution.t) ->
               Option.is_none r.delta || claim <> Trusted) resolved
          || not (consistent usage resolved) then rejected
       else { tokens; cache = cache_of usage input delta; resolution })
  | _, (Unread | Unreported | Reported _) -> rejected
;;
