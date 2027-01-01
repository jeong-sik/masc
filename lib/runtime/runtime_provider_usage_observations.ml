open Runtime_provider_usage_types

let kind_rank = function
  | Five_hour -> 0
  | Seven_day -> 1
  | Duration_minutes _ -> 2
  | Provider_label _ -> 3
;;

let compare_kind left right =
  match left, right with
  | Duration_minutes a, Duration_minutes b -> Positive_minutes.compare a b
  | Provider_label a, Provider_label b -> String.compare a b
  | (Five_hour | Seven_day | Duration_minutes _ | Provider_label _), _ ->
    Int.compare (kind_rank left) (kind_rank right)
;;

module Window_key = struct
  type t = string option * window_kind

  let compare (left_id, left_kind) (right_id, right_kind) =
    match Option.compare String.compare left_id right_id with
    | 0 -> compare_kind left_kind right_kind
    | order -> order
  ;;
end

module Window_map = Map.Make (Window_key)
module Source_map = Map.Make (struct
    type t = source
    let source_rank = function
      | Claude_code_rate_limit_event -> 0
      | Codex_account_rate_limits_updated -> 1
      | Codex_account_rate_limits_read -> 2
      | Openrouter_key_read -> 3
      | Openrouter_credits_read -> 4
      | Zai_quota_limit_read -> 5
      | Kimi_coding_usages_read -> 6
      | Ollama_balance_read -> 7
      | Antigravity_usage_read -> 8
      | Muse_usage_read -> 9
      | Deepseek_balance_read -> 10
      | Opencode_go_usage_read -> 11
    let compare a b = Int.compare (source_rank a) (source_rank b)
  end)

type t =
  { windows : recorded Window_map.t
  ; snapshots : float Source_map.t
  ; retracted_at : float Source_map.t
  ; claude_overage_order : float Window_map.t
  }

type apply_result = No_change | Ordering_only | Accepted of report

let empty =
  { windows = Window_map.empty
  ; snapshots = Source_map.empty
  ; retracted_at = Source_map.empty
  ; claude_overage_order = Window_map.empty
  }

let report_shape = function
  | Openrouter_key_read | Openrouter_credits_read | Zai_quota_limit_read | Kimi_coding_usages_read
  | Ollama_balance_read | Deepseek_balance_read | Antigravity_usage_read | Muse_usage_read
  | Opencode_go_usage_read -> Complete_snapshot
  | Claude_code_rate_limit_event | Codex_account_rate_limits_updated
  | Codex_account_rate_limits_read -> Sparse_update
;;

let key (window : window) = window.limit_id, window.kind

let is_retraction (window : window) =
  match window.utilization with
  | Credit_retracted -> true
  | Fraction _ | Percent _ | Usd _ | Credit_balance _ | Credit_unlimited | Credit_overage _ ->
    false
;;

let is_codex_source = function
  | Codex_account_rate_limits_updated | Codex_account_rate_limits_read -> true
  | Claude_code_rate_limit_event | Openrouter_key_read | Openrouter_credits_read
  | Zai_quota_limit_read | Kimi_coding_usages_read | Ollama_balance_read | Deepseek_balance_read
  | Antigravity_usage_read | Muse_usage_read | Opencode_go_usage_read -> false
;;

let same_retraction_scope source held_source =
  source = held_source || (is_codex_source source && is_codex_source held_source)
;;

let remember_claude_overage_order ~observed_at windows observations =
  let order =
    List.fold_left
      (fun order window ->
        let key = key window in
        match Window_map.find_opt key order with
        | Some at when Float.compare at observed_at >= 0 -> order
        | Some _ | None -> Window_map.add key observed_at order)
      observations.claude_overage_order
      windows
  in
  if order == observations.claude_overage_order then observations, No_change
  else { observations with claude_overage_order = order }, Ordering_only
;;

let precedes_claude_overage_rejection ~observed_at source (window : window) observations =
  source = Claude_code_rate_limit_event
  && (match window.utilization with
      | Credit_overage _ ->
        Option.exists (fun at -> Float.compare at observed_at >= 0)
          (Window_map.find_opt (key window) observations.claude_overage_order)
      | Fraction _ | Percent _ | Usd _ | Credit_balance _ | Credit_unlimited
      | Credit_retracted -> false)
;;

(* An answer that lists fewer model groups than the one before it, and no limit
   of this group, says nothing of the group. A limit of it that was seen spent
   stays until the reset it stated. A limit missing from a group the answer does
   list is gone: the provider turned it off. *)
let of_left_out_group ~observed_at ~reported observations (held : recorded) =
  match held.window.model_group with
  | None -> false
  | Some group ->
    let lists_fewer (window : window) =
      match window.model_group with
      | Some listed -> listed.count < group.count
      | None -> false
    in
    let is_reported held_key =
      List.exists (fun window -> Window_key.compare held_key (key window) = 0) reported
    in
    let group_is_listed =
      Window_map.exists
        (fun other_key (other : recorded) ->
           other.source = held.source
           && Float.equal other.observed_at held.observed_at
           && other.window.model_group = Some group
           && is_reported other_key)
        observations.windows
    in
    List.exists lists_fewer reported
    && (not group_is_listed)
    && Runtime_provider_usage_limits.gates_model_calls held.window
    && Runtime_provider_usage_limits.window_is_spent held.window
    && (match Runtime_provider_usage_limits.reset_for_routing held.window.resets_at with
        | Some reset -> Float.compare (Float.of_int reset) observed_at > 0
        | None -> false)
;;

let apply_report ~observed_at (report : report) observations =
  let shape = report_shape report.source in
  match shape, report.windows with
  | Sparse_update, [] -> observations, No_change
  | (Complete_snapshot | Sparse_update), reported_windows ->
    (match Source_map.find_opt report.source observations.snapshots with
     | Some at when at >= observed_at -> observations, No_change
     | Some _ | None ->
       let order_only, observations =
         match shape with
         | Sparse_update ->
           let retractions = List.filter is_retraction reported_windows in
           let windows, removed_any =
             Window_map.fold
               (fun held_key (held : recorded) (acc, removed) ->
                 let retracted =
                   same_retraction_scope report.source held.source
                   && held.observed_at < observed_at
                   && List.exists
                        (fun window -> Window_key.compare held_key (key window) = 0)
                        retractions
                 in
                 if retracted
                 then acc, (removed || not (is_retraction held.window))
                 else Window_map.add held_key held acc, removed)
               observations.windows
               (Window_map.empty, false)
           in
           (* A first Claude rejection records only event ordering. A first
              Codex credit retraction is a durable observation. *)
           if report.source = Claude_code_rate_limit_event
              && not removed_any
              && List.for_all is_retraction reported_windows
           then true, observations
           else (
             let record_retraction =
               removed_any || (retractions <> [] && is_codex_source report.source)
             in
             let retracted_at =
               if not record_retraction
               then observations.retracted_at
               else (
                 let next_at =
                   match Source_map.find_opt report.source observations.retracted_at with
                   | Some prev when Float.compare prev observed_at >= 0 -> prev
                   | Some _ | None -> observed_at
                 in
                 Source_map.add report.source next_at observations.retracted_at)
             in
             false, { observations with windows; retracted_at })
         | Complete_snapshot ->
           let windows =
             Window_map.filter
               (fun held_key (held : recorded) ->
                 not
                   (held.source = report.source
                    && held.observed_at < observed_at
                    && not
                         (List.exists
                            (fun window -> Window_key.compare held_key (key window) = 0)
                            reported_windows)
                    && not
                         (of_left_out_group ~observed_at ~reported:reported_windows
                            observations held)))
               observations.windows
           in
           ( false
           , { observations with
               windows
             ; snapshots = Source_map.add report.source observed_at observations.snapshots
             } )
       in
       if order_only
       then remember_claude_overage_order ~observed_at reported_windows observations
       else (
         (* Fold in wire order so a duplicate observes the first occurrence's
            timestamp and is refused like any other equal-time update. *)
         let windows, accepted_rev =
           List.fold_left
             (fun (windows, accepted) window ->
               let key = key window in
               if precedes_claude_overage_rejection ~observed_at report.source window observations
               then windows, accepted
               else match Window_map.find_opt key windows with
               | Some held when Float.compare held.observed_at observed_at >= 0 ->
                 windows, accepted
               | Some _ | None ->
                 ( Window_map.add key { window; source = report.source; observed_at } windows
                 , window :: accepted ))
             (observations.windows, [])
             reported_windows
         in
         let accepted =
           match shape, List.rev accepted_rev with
           | Sparse_update, [] -> No_change
           | (Complete_snapshot | Sparse_update), windows -> Accepted { report with windows }
         in
         { observations with windows }, accepted))
;;

let recorded_windows observations =
  Window_map.bindings observations.windows
  |> List.filter_map (fun (_, (held : recorded)) ->
       if is_retraction held.window then None else Some held)
;;

let newest_snapshot source observations =
  match Source_map.find_opt source observations.snapshots with
  | None -> []
  | Some at ->
    List.filter
      (fun (held : recorded) -> held.source = source && Float.equal held.observed_at at)
      (recorded_windows observations)
;;

let state observations =
  match recorded_windows observations with
  | first :: rest -> Reported (first, rest)
  | [] ->
    let take_latest source observed_at latest =
      match latest with
      | Some (_, at) when at >= observed_at -> latest
      | Some _ | None -> Some (source, observed_at)
    in
    let latest =
      Source_map.fold take_latest observations.snapshots None
      |> Source_map.fold take_latest observations.retracted_at
    in
    (match latest with
     | None -> Not_reported_since_start
     | Some (source, observed_at) -> Reported_no_windows { source; observed_at })
;;
