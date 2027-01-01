open Runtime_provider_usage_types

(* Keep the provider's integer on the report for inspection. Only
   timestamps within the calendar MASC can read back can hold a scope.
   In particular, a millisecond epoch in a seconds field is no date. *)
let reset_for_routing = function
  | Some seconds as value ->
    if Option.is_some (Ptime.of_float_s (Float.of_int seconds)) then value else None
  | None -> None
;;

let window_is_spent (window : window) =
  match window.utilization with
  | Fraction used -> Float.compare used 1.0 >= 0
  | Percent used -> used >= 100
  | Usd { used; limit = Some limit } -> used >= limit
  | Usd { limit = None; _ } -> false
  | Credit_balance { remaining; _ } -> Float.compare remaining 0.0 <= 0
  | Credit_unlimited | Credit_overage _ | Credit_retracted -> false
;;

(* Only a window that gates model calls can explain a refused model call. *)
let gates_model_calls (window : window) =
  match window.role with
  | Gates_model_calls -> true
  | Counts_other_use | Display_only_credit | Unclassified_limit -> false
;;

type scope_room =
  | No_gating_window
  | Groups_incomplete
  | Room_left
  | Spent_until of float
  | Spent_without_reset

type gate_coverage =
  | One_spent_window_refuses
  | Every_window_must_be_spent
  | Every_model_group_must_be_spent

(* Whether a complete report of this source lets a scope be called refused. A
   sparse source holds only the windows it has stated so far, so a window it
   never stated is no evidence of room, and a spent one cannot say it covers
   every model; those sources have typed refusals of their own. OpenRouter's
   auxiliary account Credit report is observation-only, and so is OpenCode
   Go's: whether a spent meter blocks calls depends on the account's "Use
   balance" setting, which the answer does not state. *)
let gate_coverage = function
  | Antigravity_usage_read -> Some Every_model_group_must_be_spent
  | Deepseek_balance_read -> Some Every_window_must_be_spent
  | Openrouter_key_read | Zai_quota_limit_read | Kimi_coding_usages_read
  | Ollama_balance_read | Muse_usage_read -> Some One_spent_window_refuses
  | Claude_code_rate_limit_event | Codex_account_rate_limits_updated
  | Codex_account_rate_limits_read | Openrouter_credits_read
  | Opencode_go_usage_read -> None

(* One gating window as the table holds it, read at [now]. *)
type gating_reading =
  | Window_has_room
  | Window_spent_until of float
  | Window_spent_open

let gating_reading ~now (held : recorded) =
  if not (window_is_spent held.window)
  then Window_has_room
  else (
    match reset_for_routing held.window.resets_at with
    | None -> Window_spent_open
    | Some resets_at ->
      let resets_at = Float.of_int resets_at in
      if Float.compare resets_at now > 0
      then Window_spent_until resets_at
      else if Float.compare held.observed_at resets_at < 0
      then Window_has_room (* spent when seen, and its stated reset has passed *)
      else Window_spent_open (* seen spent after its own reset: no end to trust *))
;;

(* A call must clear every limit on it. Another model group, or another
   independent balance, is available as soon as one alternative has room.
   Preserve an unstated reset whenever the scope is actually refused. *)
let same_calls left right =
  match left, right with
  | Window_spent_open, _ | _, Window_spent_open -> Window_spent_open
  | Window_has_room, other | other, Window_has_room -> other
  | Window_spent_until a, Window_spent_until b -> Window_spent_until (Float.max a b)
;;

let alternatives left right =
  match left, right with
  | Window_has_room, _ | _, Window_has_room -> Window_has_room
  | Window_spent_open, _ | _, Window_spent_open -> Window_spent_open
  | Window_spent_until a, Window_spent_until b -> Window_spent_until (Float.min a b)
;;

let add_reading reading = function
  | None -> Some reading
  | Some prior -> Some (same_calls prior reading)
;;

let first_opening reading = function
  | None -> Some reading
  | Some prior -> Some (alternatives prior reading)
;;

let rec next_gate = function
  | [] -> []
  | (first : recorded) :: tail as rows ->
    if gates_model_calls first.window then rows else next_gate tail
;;

let per_window ~now combine first rest =
  List.fold_left
    (fun result row ->
       if gates_model_calls row.window then combine result (gating_reading ~now row)
       else result)
    (gating_reading ~now first) rest
;;

(* [None] when the rows do not cover every group. One left out may have room,
   so the scope is not spent. Room in a listed group is not taken either: a
   partial report decides nothing. *)
let per_model_group ~now (first : recorded) rest =
  match first.window.model_group with
  | None ->
    (* Old journals carry no group positions. Never guess one from a name. *)
    let ungrouped (r : recorded) =
      not (gates_model_calls r.window) || Option.is_none r.window.model_group
    in
    if List.for_all ungrouped rest then Some (per_window ~now alternatives first rest)
    else None
  | Some initial ->
    (* A complete set of positions is dense. Reject impossible counts
       before allocating anything based on a reported or stored count. *)
    if List.compare_length_with rest (initial.count - 1) < 0 then None
    else
      let groups = Array.make initial.count None in
      let rec earliest index result =
        if index = initial.count then result
        else
          match groups.(index) with
          | None -> None
          | Some reading -> earliest (index + 1) (first_opening reading result)
      in
      let rec collect rows =
        match next_gate rows with
        | [] -> earliest 0 None
        | r :: tail ->
          (match r.window.model_group with
           | Some group
             when group.count = initial.count && Float.equal r.observed_at first.observed_at ->
             groups.(group.index) <- add_reading (gating_reading ~now r) groups.(group.index);
             collect tail
           | Some _ | None -> None)
      in
      groups.(initial.index) <- Some (gating_reading ~now first);
      collect rest
;;

let scope_room ~coverage ~now (held : recorded list) =
  match next_gate held with
  | [] -> No_gating_window
  | first :: rest ->
    let reading =
      match coverage with
      | One_spent_window_refuses -> Some (per_window ~now same_calls first rest)
      | Every_window_must_be_spent -> Some (per_window ~now alternatives first rest)
      | Every_model_group_must_be_spent -> per_model_group ~now first rest
    in
    (match reading with
     | None -> Groups_incomplete
     | Some Window_has_room -> Room_left
     | Some Window_spent_open -> Spent_without_reset
     | Some (Window_spent_until at) -> Spent_until at)
;;

let latest_spent_reset ~now ~applies = function
  | Not_reported_since_start | Reported_no_windows _ -> None
  | Reported (first, rest) ->
    let latest prior row =
      if gates_model_calls row.window && applies row then
        match gating_reading ~now row with
        | Window_spent_until reset ->
          (match prior with
           | Some later when later >= reset -> prior
           | Some _ | None -> Some reset)
        | Window_has_room | Window_spent_open -> prior
      else prior
    in
    List.fold_left latest (latest None first) rest
;;

module Pool = Runtime_schema.Antigravity_pool

(* /usage carries protocol bucket IDs. The displayed name and position
   of a group can change between two readings. *)
let bucket_pool (row : recorded) : Pool.t option =
  if row.source <> Antigravity_usage_read || Option.is_none row.window.model_group
  then None
  else
    let decode kind (pool : Pool.t) = if row.window.kind = kind then Some pool else None in
    match row.window.limit_id with
    | Some "3p-weekly" -> decode Seven_day Third_party
    | Some "3p-5h" -> decode Five_hour Third_party
    | Some "gemini-weekly" -> decode Seven_day Gemini
    | Some "gemini-5h" -> decode Five_hour Gemini
    | Some _ | None -> None
;;

let pool_reset ~now ~usage pool =
  let applies row = bucket_pool row = Some pool in
  latest_spent_reset ~now ~applies usage
;;

module Refusal = struct
  type t =
    | Spent_until of float
    | Spent_without_reset
    | No_window_spent

  module Id = struct
    type t = string option

    let equal = Option.equal String.equal
    let seeded_hash seed = function None -> seed | Some id -> String.seeded_hash seed id
  end

  module Limit = Hashtbl.MakeSeeded (Id)

  (* A single limit needs only one accumulator. A distinct limit
     starts a table local to this report. *)
  type grouped =
    | Empty
    | One of string option * gating_reading
    | Several of gating_reading Limit.t

  let add key reading = function
    | Empty -> One (key, reading)
    | One (initial, prior) when Id.equal initial key ->
      One (key, same_calls prior reading)
    | One (initial, prior) ->
      let rows = Limit.create ~random:true 0 in
      Limit.add rows initial prior;
      Limit.add rows key reading;
      Several rows
    | Several rows as limits ->
      (match Limit.find_opt rows key with
       | None -> Limit.add rows key reading
       | Some prior -> Limit.replace rows key (same_calls prior reading));
      limits
  ;;

  let earliest = function
    | Empty -> None
    | One (_, reading) -> Some reading
    | Several rows -> Limit.fold (fun _ reading prior -> first_opening reading prior) rows None
  ;;

  (* The refused call did not say which limit it used. Only spent
     limits could have refused it. Hold until the first of those reopens.
     An undated refusal cannot establish such a time. *)
  let of_report (report : report) =
    let record limits (window : window) =
      if gates_model_calls window && window_is_spent window then
        let reading =
          match reset_for_routing window.resets_at with
          | None -> Window_spent_open
          | Some at -> Window_spent_until (Float.of_int at)
        in
        add window.limit_id reading limits
      else limits
    in
    match earliest (List.fold_left record Empty report.windows) with
    | Some (Window_spent_until at) -> Spent_until at
    | Some Window_spent_open -> Spent_without_reset
    | Some Window_has_room | None -> No_window_spent
  ;;
end

(* The Codex read lists every metered limit of the account, so one answer can
   say that none of them is spent. Its source has no [gate_coverage]: the
   windows the table holds of it are sparse, and the room is read from the
   answer itself. An update during a turn states one limit, and so does a
   Claude Code event. The other reads answer through [scope_room], and the
   two without a coverage never decide whether a call is refused. *)
let every_limit_has_room (report : report) =
  match report.source with
  | Codex_account_rate_limits_read ->
    List.exists gates_model_calls report.windows
    && (match Refusal.of_report report with
        | Refusal.No_window_spent -> true
        | Refusal.Spent_until _ | Refusal.Spent_without_reset -> false)
  | Codex_account_rate_limits_updated | Claude_code_rate_limit_event
  | Antigravity_usage_read | Deepseek_balance_read | Openrouter_key_read
  | Openrouter_credits_read | Zai_quota_limit_read | Kimi_coding_usages_read
  | Ollama_balance_read | Muse_usage_read | Opencode_go_usage_read -> false
;;
