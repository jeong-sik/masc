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
   window touches is read on each refresh, so the window is bounded by what
   callers ask for: the web cost dashboard offers 30, 60, 360 and 1440
   minutes. A view that needs a longer one raises this with it. *)
let keeper_costs_max_window_minutes = 24 * 60

let keeper_costs_window_in_range minutes =
  minutes >= 1 && minutes <= keeper_costs_max_window_minutes

(* A window outside [1, max] is refused, never clamped: a clamped answer would
   be labelled with a window nobody asked for. *)
let keeper_costs_window_of_minutes minutes =
  if keeper_costs_window_in_range minutes
  then Ok minutes
  else
    Error
      (Printf.sprintf "window must be a whole number of minutes from 1 to %d, got %d"
         keeper_costs_max_window_minutes minutes)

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
let max_cached_workspaces = 32
let kept : (string, file_rows Kept.t Keeper_map.t) Hashtbl.t = Hashtbl.create 1
let kept_mu = Stdlib.Mutex.create ()

let kept_changed : (base_path:string -> unit) Atomic.t = Atomic.make (fun ~base_path:_ -> ())

let install_keeper_costs_kept_observer observer = Atomic.set kept_changed observer

let kept_for ~base_path =
  Stdlib.Mutex.protect kept_mu (fun () ->
    Option.value ~default:Keeper_map.empty (Hashtbl.find_opt kept base_path))

let store_kept ~base_path ~keeper_name files =
  Stdlib.Mutex.protect kept_mu (fun () ->
    if not (Hashtbl.mem kept base_path) && Hashtbl.length kept >= max_cached_workspaces
    then Hashtbl.clear kept;
    let keepers =
      Option.value ~default:Keeper_map.empty (Hashtbl.find_opt kept base_path)
    in
    Hashtbl.replace kept base_path (Keeper_map.add keeper_name files keepers))

(* The kept value itself comes back while its files stand as they were read,
   so the same object says that nothing changed. *)
let refresh_keeper_tracked ~(config : Workspace.config) ~keeper_name ~now =
  let days =
    Kept.days_between
      ~since:(now -. window_seconds keeper_costs_max_window_minutes)
      ~until:now
  in
  let previous =
    Keeper_map.find_opt keeper_name (kept_for ~base_path:config.base_path)
    |> Option.value ~default:Kept.empty
  in
  let store = Keeper_types_support.keeper_metrics_store config keeper_name in
  match Kept.refresh store ~days ~init:no_rows ~f:add_file_row previous with
  | Error error ->
      let reason = Dated_jsonl.read_error_to_string error in
      Log.Dashboard.warn "keeper costs: the metrics of %s could not be read: %s"
        keeper_name reason;
      Error reason
  | Ok files when files == previous -> Ok (files, false)
  | Ok files ->
      store_kept ~base_path:config.base_path ~keeper_name files;
      Ok (files, true)

(* A Keeper the request did not list (removed, or its meta unread) is
   dropped; listed again, its files are read whole. Returns whether any
   previously kept entry was removed. *)
let keep_only ~base_path ~names =
  let name_set = Set_util.StringSet.of_list names in
  Stdlib.Mutex.protect kept_mu (fun () ->
    match Hashtbl.find_opt kept base_path with
    | None -> false
    | Some keepers ->
        let removed = ref false in
        let filtered =
          Keeper_map.filter
            (fun name _ ->
              if Set_util.StringSet.mem name name_set then true
              else begin
                removed := true;
                false
              end)
            keepers
        in
        if !removed then Hashtbl.replace kept base_path filtered;
        !removed)

let refresh_readings ~(config : Workspace.config) ~names ~now =
  let changed = ref false in
  let readings =
    List.map
      (fun keeper_name ->
        Eio_guard.check_if_ready ();
        match refresh_keeper_tracked ~config ~keeper_name ~now with
        | Ok (files, did_change) ->
            if did_change then changed := true;
            keeper_name, Ok files
        | Error _ as err ->
            changed := true;
            keeper_name, err)
      names
  in
  let removed = keep_only ~base_path:config.base_path ~names in
  if !changed || removed then (Atomic.get kept_changed) ~base_path:config.base_path;
  readings

let earliest_of earliest at =
  Some (Option.fold earliest ~none:at ~some:(Float.min at))

let earliest_expiry_of_files ~window_sec ~now files earliest =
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
        earliest rows.timed)

let keeper_costs_next_change ~base_path ~now =
  let window_sec = window_seconds keeper_costs_max_window_minutes in
  Keeper_map.fold
    (fun _ files earliest -> earliest_expiry_of_files ~window_sec ~now files earliest)
    (kept_for ~base_path) None

let keeper_cost_row ~window_minutes ~now ~keeper_name reading =
  let window_sec = window_seconds window_minutes in
  let cost = empty_tally 0.0 in
  let tokens = empty_tally { input = 0; output = 0; total = 0 } in
  let cache_read = empty_tally 0 in
  let cache_creation = empty_tally 0 in
  let paired_cache_read = ref 0 in
  let paired_cache_input = ref 0 in
  let paired_cache_samples = ref 0 in
  let sample_count = ref 0 in
  let latencies = Measured_samples.create () in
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
                      Measured_samples.add latencies sample.latency_ms;
                      add_reading cost ~add:( +. ) sample.cost;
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
  let latency = Measured_samples.summary_in_place Linear ~tail:P95 latencies in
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
  ; p50_latency_ms = Option.map (fun (s : Measured_samples.summary) -> s.median) latency
  ; p95_latency_ms = Option.map (fun (s : Measured_samples.summary) -> s.tail) latency
  ; sample_count = !sample_count
  ; metrics_read
  }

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
  { Keeper_cost_view.keepers =
      List.map
        (fun (keeper_name, reading) ->
          keeper_cost_row ~window_minutes ~now:now_ts ~keeper_name reading)
        readings
  ; window_minutes
  ; generated_at = now_ts
  }
;;

type cached_cost_view =
  { ccv_readings : (string * file_rows Kept.t) list
  ; ccv_valid_from : float
  ; ccv_valid_until : float option
  ; ccv_view : Keeper_cost_view.t
  }

let projected_view_cache_max_entries = 64
let projected_view_cache : (string * int, cached_cost_view) Hashtbl.t = Hashtbl.create 8
let projected_view_mu = Stdlib.Mutex.create ()

let all_ok_readings readings =
  let rec loop acc = function
    | [] -> Some (List.rev acc)
    | (name, Ok files) :: rest -> loop ((name, files) :: acc) rest
    | (_, Error _) :: _ -> None
  in
  loop [] readings

let rec same_readings_physical left right =
  match left, right with
  | [], [] -> true
  | (n1, f1) :: r1, (n2, f2) :: r2 ->
      String.equal n1 n2 && f1 == f2 && same_readings_physical r1 r2
  | [], _ :: _ | _ :: _, [] -> false

let next_change_of_ok_readings ~window_minutes ~now ok_readings =
  let window_sec = window_seconds window_minutes in
  List.fold_left
    (fun earliest (_, files) -> earliest_expiry_of_files ~window_sec ~now files earliest)
    None ok_readings

let project_keeper_cost_view_cached ~base_path ~window_minutes ~now_ts readings =
  if not (Float.is_finite now_ts) then
    project_keeper_cost_view ~window_minutes ~now_ts readings
  else
  match all_ok_readings readings with
  | None -> project_keeper_cost_view ~window_minutes ~now_ts readings
  | Some ok_readings ->
      let key = (base_path, window_minutes) in
      let cached =
        Stdlib.Mutex.protect projected_view_mu (fun () ->
          match Hashtbl.find_opt projected_view_cache key with
          | Some entry
            when Float.compare now_ts entry.ccv_valid_from >= 0
                 && (match entry.ccv_valid_until with
                     | None -> true
                     | Some until -> Float.compare now_ts until < 0)
                 && same_readings_physical entry.ccv_readings ok_readings ->
              Some { entry.ccv_view with Keeper_cost_view.generated_at = now_ts }
          | Some _ | None -> None)
      in
      (match cached with
       | Some view -> view
       | None ->
           let view = project_keeper_cost_view ~window_minutes ~now_ts readings in
           let valid_until =
             next_change_of_ok_readings ~window_minutes ~now:now_ts ok_readings
           in
           Stdlib.Mutex.protect projected_view_mu (fun () ->
             if not (Hashtbl.mem projected_view_cache key)
                && Hashtbl.length projected_view_cache >= projected_view_cache_max_entries
             then Hashtbl.clear projected_view_cache;
             Hashtbl.replace projected_view_cache key
               { ccv_readings = ok_readings
               ; ccv_valid_from = now_ts
               ; ccv_valid_until = valid_until
               ; ccv_view = view
               });
           view)

let keeper_cost_aggregates
    ~(config : Workspace.config)
    ~(keepers : Keeper_meta_contract.keeper_meta list)
    ~(window_minutes : int)
    ~(now_ts : float)
  : Keeper_cost_view.t =
  let names = List.map (fun (m : Keeper_meta_contract.keeper_meta) -> m.name) keepers in
  refresh_readings ~config ~names ~now:now_ts
  |> project_keeper_cost_view_cached ~base_path:config.base_path ~window_minutes ~now_ts
;;

type workspace_cost_readings =
  { observed_at : float
  ; readings : (string * (file_rows Kept.t, string) result) list
  }

let keeper_costs_flights : (string, (workspace_cost_readings, string) result) Single_flight.t =
  Single_flight.create ()

let keeper_costs_refresh_hook : (base_path:string -> unit) option Atomic.t =
  Atomic.make None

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
      let present_names =
        List.filter_map
          (fun name ->
            Eio_guard.check_if_ready ();
            match Keeper_meta_store.read_meta_presence config name with
            | Ok (Keeper_meta_store.Meta_present m) -> Some m.name
            | Ok Keeper_meta_store.Meta_absent
            | Ok (Keeper_meta_store.Meta_not_current _)
            | Error _ -> None)
          keeper_names
      in
      (* NDT-OK: request-time clock for a cost window; a dashboard read, not durable output. *)
      let now_ts = Unix.gettimeofday () in
      Ok
        { observed_at = now_ts
        ; readings = refresh_readings ~config ~names:present_names ~now:now_ts
        }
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
  let project { observed_at; readings } =
    project_keeper_cost_view_cached
      ~base_path:config.base_path ~window_minutes ~now_ts:observed_at readings
  in
  Single_flight.run keeper_costs_flights ~key:config.base_path
    ~submit:(Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__)
    (fun () -> refresh_workspace_costs_once ~config)
  |> Result.map (fun readings ->
       Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () -> project readings))
;;

module For_testing = struct
  let with_keeper_costs_refresh_hook hook f =
    let previous = Atomic.exchange keeper_costs_refresh_hook (Some hook) in
    Fun.protect ~finally:(fun () -> Atomic.set keeper_costs_refresh_hook previous) f
  ;;
end
