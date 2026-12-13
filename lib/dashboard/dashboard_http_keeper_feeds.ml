open Dashboard_http_keeper_types

(* What one turn row says about a value the runtime may or may not report.
   [Unreported] is the row's explicit [null]: the runtime gave no value
   (subscription runtimes give no cost; some give no usage). [Unread] is a
   row whose field is missing or has a shape the writer never produces. The
   three stay apart so an unknown value never reads as 0. *)
type 'a reading =
  | Reported of 'a
  | Unreported
  | Unread

type token_counts =
  { input : int
  ; output : int
  ; total : int
  }

let cost_reading_of_row json =
  match Json_util.assoc_member_opt "cost_usd" json with
  | Some (`Float value) when Float.is_finite value && value >= 0.0 -> Reported value
  | Some (`Int value) when value >= 0 -> Reported (float_of_int value)
  | Some `Null -> Unreported
  | Some _
  | None -> Unread

(* The writer ([Keeper_unified_metrics_snapshot]) puts either three integers
   or three [null]s in [usage]; any other shape is unread. *)
let token_reading_of_row json =
  match Json_util.assoc_member_opt "usage" json with
  | Some (`Assoc _ as usage) ->
      (match
         Json_util.assoc_member_opt "input_tokens" usage,
         Json_util.assoc_member_opt "output_tokens" usage,
         Json_util.assoc_member_opt "total_tokens" usage
       with
       | Some (`Int input), Some (`Int output), Some (`Int total)
         when input >= 0 && output >= 0 && total >= 0 ->
           Reported { input; output; total }
       | Some `Null, Some `Null, Some `Null -> Unreported
       | _ -> Unread)
  | Some _
  | None -> Unread

(* Cache token fields ([cache_read_tokens], [cache_creation_tokens]) are
   optional additive integers inside [usage]. Absent or [null] stays
   [Unreported] so cache telemetry is never fabricated as 0. *)
let cache_token_reading_of_row field json =
  match Json_util.assoc_member_opt "usage" json with
  | Some (`Assoc _ as usage) ->
      (match Json_util.assoc_member_opt field usage with
       | Some (`Int value) when value >= 0 -> Reported value
       | Some `Null | None -> Unreported
       | Some _ -> Unread)
  | Some _
  | None -> Unread

type 'a tally =
  { mutable reported : 'a
  ; mutable reported_samples : int
  ; mutable unreported_samples : int
  ; mutable unread_samples : int
  }

let empty_tally zero =
  { reported = zero; reported_samples = 0; unreported_samples = 0; unread_samples = 0 }

let add_reading tally ~add reading =
  match reading with
  | Reported value ->
      tally.reported <- add tally.reported value;
      tally.reported_samples <- tally.reported_samples + 1
  | Unreported -> tally.unreported_samples <- tally.unreported_samples + 1
  | Unread -> tally.unread_samples <- tally.unread_samples + 1

(* A sum is known only when some sample reported a value. *)
let reported_sum tally project =
  if tally.reported_samples = 0 then None else Some (project tally.reported)

let sample_counts tally =
  { Keeper_cost_view.reported = tally.reported_samples
  ; unreported = tally.unreported_samples
  ; unread = tally.unread_samples
  }

(* The longest window a keeper-costs request may ask for. Every day file the
   window touches is read on each refresh, and the route is a public read,
   so the window is bounded by what callers ask for: the web cost dashboard
   offers 30, 60, 360 and 1440 minutes, and a request with no window takes
   the default below. A view that needs a longer one raises this with it. *)
let keeper_costs_max_window_minutes = 24 * 60

let keeper_costs_default_window_minutes = keeper_costs_max_window_minutes

let keeper_costs_window_in_range minutes =
  minutes >= 1 && minutes <= keeper_costs_max_window_minutes

let keeper_costs_window_error got =
  Error
    (Printf.sprintf "window must be a whole number of minutes from 1 to %d, got %s"
       keeper_costs_max_window_minutes got)

(* [window] as the request spelled it. Absent is the default; anything that
   is not a whole number of minutes in [1, max] is refused, never clamped:
   a clamped answer would be labelled with a window nobody asked for. *)
let keeper_costs_window_of_query = function
  | None -> Ok keeper_costs_default_window_minutes
  | Some raw -> (
      match int_of_string_opt raw with
      | Some minutes when keeper_costs_window_in_range minutes -> Ok minutes
      | Some _ | None -> keeper_costs_window_error (Printf.sprintf "%S" raw))

(* The same refusal for a reader that has an integer, not a query string. *)
let keeper_costs_window_of_minutes minutes =
  if keeper_costs_window_in_range minutes
  then Ok minutes
  else keeper_costs_window_error (string_of_int minutes)

(* What one metrics row the window may hold says, placed in time where the
   row allows it. *)
type timed_row =
  | Turn_sample of
      { ts : float
      ; latency_ms : float
      ; cost : float reading
      ; tokens : token_counts reading
      ; cache_read : int reading
      ; cache_creation : int reading
      }
  | Unread_turn of { ts : float }
      (** A row that may have been a turn, at a readable time, whose kind or
          latency this build cannot read. *)

(* One day file's rows. A malformed row and a row with no readable time have
   nothing to place them by, so they count while their file's day is in the
   window: the count is rows that may be in the window, not rows known to
   be. *)
type file_rows =
  { timed : timed_row list
  ; untimed_unread : int
  ; malformed : int
  }

let no_rows = { timed = []; untimed_unread = 0; malformed = 0 }

let finite_ts json =
  match Json_util.assoc_member_opt "ts_unix" json with
  | Some (`Float value) when Float.is_finite value -> Some value
  | Some _ | None -> None

(* Each row is read once, when its file is first read up to it. A heartbeat
   never counts. A row of a kind this build cannot read (another schema, or
   no [record_kind]) may have been a turn, and so may a turn whose latency
   has a shape the writer never produces. *)
let add_file_row rows = function
  | Dated_jsonl.Malformed_json _ -> { rows with malformed = rows.malformed + 1 }
  | Dated_jsonl.Parsed json ->
      (match Keeper_metrics_record.kind_of_json json, finite_ts json with
       | Some Keeper_metrics_record.Heartbeat, _ -> rows
       | (None | Some Keeper_metrics_record.Turn), None ->
           { rows with untimed_unread = rows.untimed_unread + 1 }
       | None, Some ts -> { rows with timed = Unread_turn { ts } :: rows.timed }
       | Some Keeper_metrics_record.Turn, Some ts ->
           (match Json_util.assoc_member_opt "latency_ms" json with
            | Some (`Int latency_ms) when latency_ms >= 0 ->
                let sample =
                  Turn_sample
                    { ts
                    ; latency_ms = float_of_int latency_ms
                    ; cost = cost_reading_of_row json
                    ; tokens = token_reading_of_row json
                    ; cache_read = cache_token_reading_of_row "cache_read_tokens" json
                    ; cache_creation = cache_token_reading_of_row "cache_creation_tokens" json
                    }
                in
                { rows with timed = sample :: rows.timed }
            | Some _ | None -> { rows with timed = Unread_turn { ts } :: rows.timed }))

let window_seconds window_minutes = float_of_int window_minutes *. 60.0

(* A timed row counts while [ts + window >= now], so the first float after
   [ts + window] is the instant it stops counting. *)
let timed_in_window ~window_sec ~now ts = ts +. window_sec >= now

(* A day file counts while its day is on or after the day the window starts
   in, which it leaves [window_sec] after its own day ends. *)
let file_in_window ~window_sec ~now (day : Dated_jsonl_kept_days.day) =
  day.starts_at >= (Dated_jsonl_kept_days.day_of (now -. window_sec)).starts_at

let timed_ts = function
  | Turn_sample { ts; _ } | Unread_turn { ts } -> ts

module Kept = Dated_jsonl_kept_days
module Keeper_map = Map.Make (String)

(* Every listed Keeper's metrics day files of the widest window, per
   workspace, kept between reads (RFC-0480 §8 decision 2). A read folds only
   what each file gained since the last one. *)
let kept : (string, file_rows Kept.t Keeper_map.t) Hashtbl.t = Hashtbl.create 1
let kept_mu = Stdlib.Mutex.create ()

let kept_changed : (base_path:string -> unit) Atomic.t = Atomic.make (fun ~base_path:_ -> ())

let install_keeper_costs_kept_observer observer = Atomic.set kept_changed observer

let kept_for ~base_path =
  Stdlib.Mutex.protect kept_mu (fun () ->
    Option.value ~default:Keeper_map.empty (Hashtbl.find_opt kept base_path))

let refresh_keeper ~(config : Workspace.config) ~keeper_name ~now =
  let previous =
    Option.value ~default:Kept.empty
      (Keeper_map.find_opt keeper_name (kept_for ~base_path:config.base_path))
  in
  let days =
    Kept.days_between
      ~since:(now -. window_seconds keeper_costs_max_window_minutes)
      ~until:now
  in
  match
    Kept.refresh (Keeper_types_support.keeper_metrics_store config keeper_name)
      ~days ~init:no_rows ~f:add_file_row previous
  with
  | Error error -> Error (Dated_jsonl.read_error_to_string error)
  | Ok files ->
      Stdlib.Mutex.protect kept_mu (fun () ->
        let keepers =
          Option.value ~default:Keeper_map.empty (Hashtbl.find_opt kept config.base_path)
        in
        Hashtbl.replace kept config.base_path (Keeper_map.add keeper_name files keepers));
      Ok files

(* A Keeper the request did not list (removed, or its meta unread) is
   dropped; listed again, its files are read whole. *)
let keep_only ~base_path ~names =
  Stdlib.Mutex.protect kept_mu (fun () ->
    match Hashtbl.find_opt kept base_path with
    | None -> ()
    | Some keepers ->
        Hashtbl.replace kept base_path
          (Keeper_map.filter (fun name _ -> List.mem name names) keepers))

let earliest_of earliest at =
  Some (Option.fold earliest ~none:at ~some:(Float.min at))

let keeper_costs_next_change ~base_path ~now =
  let window_sec = window_seconds keeper_costs_default_window_minutes in
  Keeper_map.fold
    (fun _ files earliest ->
      Kept.fold files ~init:earliest ~f:(fun earliest day rows ->
        if not (file_in_window ~window_sec ~now day)
        then earliest
        else
          let holds_rows =
            (match rows.timed with
             | [] -> false
             | _ :: _ -> true)
            || rows.untimed_unread > 0
            || rows.malformed > 0
          in
          let earliest =
            if holds_rows
            then earliest_of earliest (day.starts_at +. Kept.seconds_per_day +. window_sec)
            else earliest
          in
          List.fold_left
            (fun earliest row ->
              let ts = timed_ts row in
              if timed_in_window ~window_sec ~now ts
              then earliest_of earliest (Float.succ (ts +. window_sec))
              else earliest)
            earliest rows.timed))
    (kept_for ~base_path) None

type keeper_cost_row_stats =
  { attributed_usd : float
  ; metered_turns : int
  ; subscription_zero_cost_turns : int
  ; unread_cost_turns : int
  ; sample_count : int
  }

let keeper_cost_row ~window_minutes ~now ~keeper_name reading =
  let window_sec = window_seconds window_minutes in
  let cost = empty_tally 0.0 in
  let tokens = empty_tally { input = 0; output = 0; total = 0 } in
  let cache_read = empty_tally 0 in
  let cache_creation = empty_tally 0 in
  let paired_cache_read = ref 0 in
  let paired_cache_input = ref 0 in
  let paired_cache_samples = ref 0 in
  let zero_cost_reported_samples = ref 0 in
  let sample_count = ref 0 in
  let latencies_rev = ref [] in
  let metrics_read =
    match reading with
    | Error reason -> Keeper_cost_view.Failed { reason }
    | Ok files ->
        let malformed_rows = ref 0 in
        let unread_turn_rows = ref 0 in
        Kept.fold files ~init:() ~f:(fun () day rows ->
          if file_in_window ~window_sec ~now day then begin
            malformed_rows := !malformed_rows + rows.malformed;
            unread_turn_rows := !unread_turn_rows + rows.untimed_unread;
            List.iter
              (fun row ->
                if timed_in_window ~window_sec ~now (timed_ts row) then
                  match row with
                  | Unread_turn _ -> incr unread_turn_rows
                  | Turn_sample sample ->
                      incr sample_count;
                      latencies_rev := sample.latency_ms :: !latencies_rev;
                      add_reading cost ~add:( +. ) sample.cost;
                      (match sample.cost with
                       | Reported v when Float.compare v 0.0 = 0 ->
                           incr zero_cost_reported_samples
                       | Reported _ | Unreported | Unread -> ());
                      add_reading tokens
                        ~add:(fun sum counts ->
                          { input = sum.input + counts.input
                          ; output = sum.output + counts.output
                          ; total = sum.total + counts.total
                          })
                        sample.tokens;
                      add_reading cache_read ~add:( + ) sample.cache_read;
                      add_reading cache_creation ~add:( + ) sample.cache_creation;
                      (match sample.tokens, sample.cache_read with
                       | Reported { input; _ }, Reported read when input > 0 ->
                           paired_cache_read := !paired_cache_read + read;
                           paired_cache_input := !paired_cache_input + input;
                           incr paired_cache_samples
                       | Reported _, Reported _
                       | Reported _, (Unreported | Unread)
                       | (Unreported | Unread), _ -> ()))
              rows.timed
          end);
        Keeper_cost_view.Read
          { malformed_rows = !malformed_rows
          ; unread_turn_rows = !unread_turn_rows
          }
  in
  let latency_arr =
    let arr = Array.of_list !latencies_rev in
    Array.sort Float.compare arr;
    arr
  in
  let percentile p =
    if Array.length latency_arr = 0 then None
    else Some (percentile_sorted_float latency_arr p)
  in
  let cache_hit_pct =
    if !paired_cache_samples = 0 || !paired_cache_input <= 0
    then None
    else
      let pct =
        100.0 *. float_of_int !paired_cache_read /. float_of_int !paired_cache_input
      in
      if Float.is_nan pct || not (Float.is_finite pct)
      then None
      else Some (Float.min 100.0 (Float.max 0.0 pct))
  in
  let row =
    { Keeper_cost_view.keeper_name
    ; total_cost_usd = reported_sum cost Fun.id
    ; cost_samples = sample_counts cost
    ; total_input_tokens = reported_sum tokens (fun sum -> sum.input)
    ; total_output_tokens = reported_sum tokens (fun sum -> sum.output)
    ; total_tokens = reported_sum tokens (fun sum -> sum.total)
    ; cache_read_tokens = reported_sum cache_read Fun.id
    ; cache_creation_tokens = reported_sum cache_creation Fun.id
    ; cache_hit_pct
    ; tokens_samples = sample_counts tokens
    ; p50_latency_ms = percentile 50.0
    ; p95_latency_ms = percentile 95.0
    ; sample_count = !sample_count
    ; metrics_read
    }
  in
  let metered_turns = max 0 (cost.reported_samples - !zero_cost_reported_samples) in
  let stats =
    { attributed_usd = cost.reported
    ; metered_turns
    ; subscription_zero_cost_turns =
        cost.unreported_samples + !zero_cost_reported_samples
    ; unread_cost_turns = cost.unread_samples
    ; sample_count = !sample_count
    }
  in
  row, stats

(** Per-keeper cost/latency aggregates for the O4 cost dashboard.

    Each Keeper's metrics day files of the widest window are kept between
    reads ({!Dated_jsonl_kept_days}): the first read of a file reads it
    whole, later reads fold only the rows it gained. The window counts the
    turn rows at or after its start in the day files from the day it starts
    in to today: p50/p95 latency and the cost and token sums. Cost and
    tokens are summed only over samples that reported them;
    [cost_samples] and [tokens_samples] say how many samples reported the
    value, gave [null], or could not be read. A sum is [None] when no sample
    in the window reported it.

    [metrics_read] says whether the whole window was read (#38364). It was
    once the last 500 lines, which a busy day outgrows: turns older than
    those lines vanished from the sums without a trace. [Read] carries the
    rows that were not JSON, any of which may have been a turn, so a sum
    beside a non-zero count is a floor. [Failed] is a store that could not
    be read; its sums are [None] and its counts 0, and say nothing.

    [Read.unread_turn_rows] counts turn rows the window may hold but whose
    [ts_unix] or [latency_ms] has a shape the writer never produces: a time
    that cannot place the row, or an in-window row with no readable latency.
    Either may have been a turn in the window, so a sum beside a non-zero
    count is a floor. A row whose kind this build cannot read (another
    schema, or no [record_kind]) is counted there too: it may have been a
    turn. A row whose time places it before the window start is outside it
    and counts nowhere. A row with no readable time counts while its day
    file is in the window: the count is rows that may be in the window, not
    rows known to be. *)
let project_keeper_cost_view ~window_minutes ~now_ts readings : Keeper_cost_view.t =
  let row_pairs =
    List.map
      (fun (keeper_name, reading) ->
        keeper_cost_row ~window_minutes ~now:now_ts ~keeper_name reading)
      readings
  in
  let keeper_rows = List.map fst row_pairs in
  let ( total_attributed_usd
      , total_metered_turns
      , total_subscription_zero
      , total_unread_cost
      , total_turns ) =
    List.fold_left
      (fun (usd, metered, sub_zero, unread, turns) (_, stats) ->
        ( usd +. stats.attributed_usd
        , metered + stats.metered_turns
        , sub_zero + stats.subscription_zero_cost_turns
        , unread + stats.unread_cost_turns
        , turns + stats.sample_count ))
      (0.0, 0, 0, 0, 0)
      row_pairs
  in
  { Keeper_cost_view.keepers = keeper_rows
  ; window_minutes
  ; generated_at = now_ts
  ; reconciliation =
      { keeper_attributed_usd = total_attributed_usd
      ; cost_reported_turns = total_metered_turns
      ; subscription_zero_cost_turns = total_subscription_zero
      ; unread_cost_turns = total_unread_cost
      ; total_turns
      }
  }
;;

let keeper_cost_aggregates
    ~(config : Workspace.config)
    ~(keepers : Keeper_meta_contract.keeper_meta list)
    ~(window_minutes : int)
    ~(now_ts : float)
  : Keeper_cost_view.t =
  let readings =
    List.map
      (fun (m : Keeper_meta_contract.keeper_meta) ->
        m.name, refresh_keeper ~config ~keeper_name:m.name ~now:now_ts)
      keepers
  in
  keep_only ~base_path:config.base_path
    ~names:(List.map (fun (m : Keeper_meta_contract.keeper_meta) -> m.name) keepers);
  (Atomic.get kept_changed) ~base_path:config.base_path;
  project_keeper_cost_view ~window_minutes ~now_ts readings
;;

type workspace_cost_readings =
  { observed_at : float
  ; readings : (string * (file_rows Kept.t, string) result) list
  }

let keeper_costs_flights : (string, (workspace_cost_readings, string) result) Single_flight.t =
  Single_flight.create ()

let keeper_costs_refresh_hook : (base_path:string -> unit) option Atomic.t =
  Atomic.make None

let check_eio_cancelled () =
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Fiber.check ()
  | Eio_guard.Non_eio -> ()
;;

let refresh_workspace_costs_once ~(config : Workspace.config)
  : (workspace_cost_readings, string) result =
  Option.iter
    (fun hook -> hook ~base_path:config.base_path)
    (Atomic.get keeper_costs_refresh_hook);
  match Keeper_meta_store.keeper_names_result config with
  | exception ((Eio.Io _ | Unix.Unix_error _ | Sys_error _) as exn) ->
      Error (Printexc.to_string exn)
  | Error detail -> Error detail
  | Ok keeper_names ->
      let keepers =
        List.filter_map
          (fun name ->
            check_eio_cancelled ();
            match Keeper_meta_store.read_meta_presence config name with
            | Ok (Keeper_meta_store.Meta_present m) -> Some m
            | Ok Keeper_meta_store.Meta_absent
            | Ok (Keeper_meta_store.Meta_not_current _)
            | Error _ -> None)
          keeper_names
      in
      (* NDT-OK: request-time clock for a cost window; a dashboard read, not durable output. *)
      let now_ts = Unix.gettimeofday () in
      let readings =
        List.map
          (fun (m : Keeper_meta_contract.keeper_meta) ->
            check_eio_cancelled ();
            m.name, refresh_keeper ~config ~keeper_name:m.name ~now:now_ts)
          keepers
      in
      keep_only ~base_path:config.base_path
        ~names:(List.map (fun (m : Keeper_meta_contract.keeper_meta) -> m.name) keepers);
      (Atomic.get kept_changed) ~base_path:config.base_path;
      Ok { observed_at = now_ts; readings }
;;

(** The cost window over the Keepers the workspace lists, read now. A listed
    Keeper whose meta has no readable row is left out: the operator snapshot's
    [keepers_unread] reports it once, and a reader that asks this answer for
    it finds no row and draws it unknown. [Error] is an inventory that could
    not be read.

    All windows share one widest-window (24h) per-workspace refresh coalesced
    via {!Single_flight} before entering the pool, then project the requested
    [window_minutes] in memory. *)
let keeper_costs ~(config : Workspace.config) ~(window_minutes : int)
  : (Keeper_cost_view.t, string) result =
  Single_flight.run keeper_costs_flights ~key:config.base_path
    ~submit:(Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__)
    (fun () -> refresh_workspace_costs_once ~config)
  |> Result.map (fun { observed_at; readings } ->
       project_keeper_cost_view ~window_minutes ~now_ts:observed_at readings)
;;

(** Read per-keeper [.decisions.jsonl] files and return a unified,
    time-sorted stream of recent events (turn telemetry, tool_exec,
    memory_search, etc.).  Each event is normalized to a flat record so
    the dashboard can render a single chronology without knowing the
    original schema variants. *)
type decision_log_read_error = {
  keeper : string;
  cause : Keeper_memory_recall_exn_class.t;
}

type decisions_observation = {
  json : Yojson.Safe.t;
  read_errors : decision_log_read_error list;
}

let keeper_decisions_observation
    ~(config : Workspace.config)
    ~(keepers : Keeper_meta_contract.keeper_meta list)
    ?(limit = 200)
    ()
  : decisions_observation =
  let limit = k2_feed_limit limit in
  let per_keeper_limit = limit * 2 in
  let read_errors = ref [] in
  let all_events =
    List.concat_map
      (fun (m : Keeper_meta_contract.keeper_meta) ->
        let path = Keeper_types_support.keeper_decision_log_path config m.name in
          let lines =
            match Keeper_memory_recall.read_file_tail_lines_result path
                ~max_bytes:decision_tail_max_bytes ~max_lines:per_keeper_limit with
            | Ok lines -> lines
            | Error cause ->
                Keeper_memory_recall.record_memory_recall_read_error
                  ~site:"dashboard_keeper_decisions" path cause;
                read_errors := {keeper = m.name; cause} :: !read_errors;
                []
          in
          List.filter_map
            (fun line ->
              try
                let json = Yojson.Safe.from_string line in
                let ts =
                  match Json_util.assoc_member_opt "ts_unix" json with
                  | Some (`Float f) -> f
                  | Some (`Int i) -> float_of_int i
                  | _ -> 0.0
                in
                let event_type =
                  match Json_util.assoc_member_opt "event" json with
                  | Some (`String s) -> s
                  | _ -> "turn"
                in
                let keeper_name =
                  match Json_util.assoc_member_opt "keeper_name" json with
                  | Some (`String s) -> s
                  | _ -> m.name
                in
                Some (ts, json, event_type, keeper_name)
              with
              | Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> None)
            lines)
      keepers
  in
  let sorted = List.sort (fun (ta, _, _, _) (tb, _, _, _) -> Float.compare tb ta) all_events in
  let rec take n = function
    | [] -> []
    | _ when n <= 0 -> []
    | x :: xs -> x :: take (n - 1) xs
  in
  let top = take limit sorted in
  let items =
    List.map
      (fun (_ts, json, event_type, keeper_name) ->
        let m key source = Option.value ~default:`Null (Json_util.assoc_member_opt key source) in
        let string_member_opt key source =
          match m key source with
          | `String s ->
            let trimmed = String.trim s in
            if String.equal trimmed "" then None else Some trimmed
          | _ -> None
        in
        let string_or_null key =
          match string_member_opt key json with
          | Some value -> `String value
          | None -> `Null
        in
        let float_or_null key =
          match m key json with
          | `Float f -> `Float f
          | `Int i -> `Float (float_of_int i)
          | _ -> `Null
        in
        let int_or_null key =
          match m key json with
          | `Int i -> `Int i
          | `Float f -> `Int (int_of_float f)
          | _ -> `Null
        in
        let int_member_opt key source =
          match m key source with
          | `Int value -> Some value
          | `Float value when Float.is_finite value -> Some (int_of_float value)
          | _ -> None
        in
        (* Usage, stop reason and error category are written inside the turn
           row's [telemetry] object (Keeper_unified_metrics_decision), not at
           the top level. Rows without a [telemetry] object carry none of
           them. *)
        let telemetry =
          match m "telemetry" json with
          | `Assoc _ as telemetry -> telemetry
          | _ -> `Null
        in
        let telemetry_float_or_null key =
          match m key telemetry with
          | `Float f -> `Float f
          | `Int i -> `Float (float_of_int i)
          | _ -> `Null
        in
        let telemetry_int_or_null key =
          match m key telemetry with
          | `Int i -> `Int i
          | _ -> `Null
        in
        let telemetry_string_or_null key =
          match string_member_opt key telemetry with
          | Some value -> `String value
          | None -> `Null
        in
        let first_string_or_null keys =
          match List.find_map (fun key -> string_member_opt key json) keys with
          | Some value -> `String value
          | None -> `Null
        in
        let context_json =
          let source =
            match m "context" json with
            | `Assoc _ as context -> context
            | _ -> json
          in
          let add_string key acc =
            match string_member_opt key source with
            | Some value -> (key, `String value) :: acc
            | None -> acc
          in
          let fields =
            []
            |> add_string "file_path"
            |> add_string "goal_id"
            |> add_string "task_id"
            |> add_string "board_post_id"
            |> add_string "comment_id"
            |> add_string "pr_id"
            |> add_string "git_ref"
            |> add_string "log_id"
            |> add_string "session_id"
            |> add_string "operation_id"
            |> add_string "worker_run_id"
          in
          let fields =
            match int_member_opt "line" source, int_member_opt "line_start" source with
            | Some line, _ -> ("line", `Int line) :: fields
            | None, Some line -> ("line", `Int line) :: fields
            | None, None -> fields
          in
          match List.rev fields with
          | [] -> `Null
          | fields -> `Assoc fields
        in
        let duration_ms =
          match float_or_null "duration_ms" with
          | `Null -> float_or_null "latency_ms"
          | value -> value
        in
        let terminal_reason_code =
          Json_util.string_opt_to_json (terminal_reason_code_of_decision_json json)
        in
        `Assoc
          [ "ts_unix", float_or_null "ts_unix"
          ; "keeper_name", `String keeper_name
          ; "event_type", `String event_type
          ; "outcome", string_or_null "outcome"
          ; "terminal_reason_code", terminal_reason_code
          ; ( "choice"
            , first_string_or_null
                [ "choice"; "decision"; "selected"; "selected_tool"; "action" ] )
          ; "reason", first_string_or_null [ "reason"; "rationale"; "why" ]
          ; "context", context_json
          ; "latency_ms", float_or_null "latency_ms"
          ; "cost_usd", telemetry_float_or_null "cost_usd"
          ; "input_tokens", telemetry_int_or_null "input_tokens"
          ; "output_tokens", telemetry_int_or_null "output_tokens"
          ; "stop_reason", telemetry_string_or_null "stop_reason"
          ; "error_category", telemetry_string_or_null "error_category"
          ; "tool", string_or_null "tool"
          ; "duration_ms", duration_ms
          ; "match_count", int_or_null "match_count"
          ])
      top
  in
  let read_errors = List.rev !read_errors in
  let read_error_fields =
    match read_errors with
    | [] -> []
    | _ :: _ ->
      [ "read_errors",
        `List (List.map (fun { keeper; cause } ->
          `Assoc
            [ "keeper_name", `String keeper
            ; "read_error_class", `String (Keeper_memory_recall_exn_class.to_label cause)
            ]) read_errors)
      ]
  in
  let json =
    `Assoc
      ([ "dashboard_surface", `String keeper_decisions_dashboard_surface
       ; "source", `String "keeper_decision_log"
       ; ( "retention"
         , keeper_decisions_retention_json ~keeper_count:(List.length keepers) )
       ; "events", `List items
       ; "limit", `Int limit
       (* NDT-OK: K2 feed metadata is an observation timestamp only; sorting and
          event identity use parsed event timestamps above. *)
       ; "generated_at", `Float (Unix.gettimeofday ())
       ; "generated_at_iso", `String (Masc_domain.now_iso ())
       ] @ read_error_fields)
  in
  {json; read_errors}
;;

let keeper_decisions_json ~config ~keepers ?limit () =
  (keeper_decisions_observation ~config ~keepers ?limit ()).json
;;

module For_testing = struct
  let with_keeper_costs_refresh_hook hook f =
    let previous = Atomic.exchange keeper_costs_refresh_hook (Some hook) in
    Fun.protect ~finally:(fun () -> Atomic.set keeper_costs_refresh_hook previous) f
  ;;
end
