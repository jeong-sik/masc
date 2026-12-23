type goal_activity_source =
  | Gas_task
  | Gas_approval
  | Gas_runtime
  | Gas_goal_metadata
  | Gas_multiple
[@@deriving enumerate]

let goal_activity_source_name = function
  | Gas_task -> "TASK"
  | Gas_approval -> "APPROVAL"
  | Gas_runtime -> "RUNTIME"
  | Gas_goal_metadata -> "GOAL_METADATA"
  | Gas_multiple -> "MULTIPLE"

type goal_activity_observed_view = {
  source : goal_activity_source;
  last_activity_at : string;
  stagnation_seconds : int;
  latest_keeper_ref : string option;
  latest_turn_ref : int option;
}

type goal_activity_view =
  | Activity_observed of goal_activity_observed_view
  | Activity_unavailable of string

type keeper_event =
  { at : float
  ; raw : string option
  ; reference : (string * int option) option
  }

(* Only the maximum and disagreements at that time matter. A later
   observation supersedes even an earlier tie. *)
let activity best at (raw, source) =
  match best with
  | None -> Some (at, raw, source)
  | Some (time, _, _) when at > time -> Some (at, raw, source)
  | Some (time, previous, kind) when Float.equal at time && kind <> source ->
    Some (time, previous, Gas_multiple)
  | Some _ -> best
;;

let include_keeper best event =
  match best with
  | None -> Some event
  | Some prior when event.at > prior.at -> Some event
  | Some prior when Float.equal event.at prior.at && prior.reference <> event.reference ->
    Some { prior with reference = None }
  | Some _ -> best
;;

let keeper_event ~keeper_name ~receipt ~decision =
  let receipt =
    Option.bind receipt (fun row ->
      Option.map
        (fun (at, raw) ->
          let turn = Keeper_row_facts.turn_number "turn_count" row in
          { at; raw = Some raw; reference = Some (keeper_name, turn) })
        (Keeper_row_facts.receipt_end row))
  in
  match decision with
  | Some (at, turn) when Keeper_memory_time.displayable at ->
    include_keeper receipt { at; raw = None; reference = Some (keeper_name, turn) }
  | Some _ | None -> receipt
;;

let project_activity ~now_ts ~updated_at ~tasks ~approvals ~runtime =
  let timestamped source best raw =
    match Masc_domain.parse_iso8601_opt raw with
    | None -> best
    | Some at -> activity best at (Some raw, source)
  in
  let latest = List.fold_left (timestamped Gas_task) None tasks in
  let latest =
    List.fold_left
      (fun best row ->
        match Keeper_row_facts.unique_time "requested_at" row with
        | None -> best
        | Some at -> activity best at (None, Gas_approval))
      latest approvals
  in
  let last_keeper = List.fold_left include_keeper None runtime in
  let latest =
    match last_keeper with
    | Some event -> activity latest event.at (event.raw, Gas_runtime)
    | None -> latest
  in
  match timestamped Gas_goal_metadata latest updated_at with
  | None -> Activity_unavailable "No timestamp candidate parsed for this goal"
  | Some (at, raw, source) ->
    let timestamp =
      match raw with Some _ -> raw | None -> Time_codec.rfc3339_of_unix_exact at
    in
    let latest_keeper_ref, latest_turn_ref =
      match Option.bind last_keeper (fun event -> event.reference) with
      | Some (name, turn) ->
        let turn = match turn with
          | Some n when n >= 0 && n <= Int32.to_int Int32.max_int -> Some n
          | Some _ | None -> None
        in
        Some name, turn
      | None -> None, None
    in
    let elapsed = Float.floor (max 0. (now_ts -. at)) in
    match timestamp with
    | None -> Activity_unavailable "Goal activity time cannot be represented exactly"
    | Some _ when not (Float.is_finite elapsed) || elapsed > Int32.to_float Int32.max_int ->
      Activity_unavailable "Goal stagnation is outside the GraphQL Int range"
    | Some last_activity_at ->
      Activity_observed
        { source; last_activity_at; stagnation_seconds = int_of_float elapsed
        ; latest_keeper_ref; latest_turn_ref }
;;
