module J = Json_decode_fields
open Result.Syntax

type sample =
  { episodes : int
  ; scored_episodes : int
  ; unscored_episodes : int
  ; passed : int
  ; run_pass_rate : float option
  }

type cohort =
  { suite_id : string
  ; harness : string
  ; arm : string
  ; profile_kind : string
  ; settings_id : string
  ; dataset_revisions : string list
  ; sample : sample
  ; k : int
  ; pass_at_1 : float option
  ; pass_at_k : float option
  ; pass_hat_k : float option
  }

type tier =
  { suites_count : int
  ; totals : sample
  ; safety_measured : int
  ; safety_violations : int
  ; cohorts : cohort list
  }

type t =
  { campaign_id : string
  ; generated_at : string
  ; official_external : tier
  ; internal_smoke : tier
  }

(* The writer includes other views (including a mixed "cohorts" list).
   Never derive either tier from those, infer it from a suite name or
   silently choose between repeated JSON members. *)
let unique json =
  let* fields = Json_record_fields.members ~context:"scorecard" json in
  let keys = List.map fst fields in
  if List.length keys = List.length (List.sort_uniq String.compare keys)
  then Ok () else Error "duplicate scorecard field"
;;

let count json key =
  J.Typed.required_int_range_field json key ~min:0 ~max:2147483647
  |> Result.map_error J.decode_error_to_string
;;

let rate json key =
  let* value = J.required_nullable_float_field json key in
  match value with
  | None -> Ok None
  | Some p when p >= 0. && p <= 1. -> Ok value
  | Some _ -> Error ("invalid rate: " ^ key)
;;

(* scorecard.py rounds probabilities to four decimal places. *)
let rate_unit = 1e-4
let half_unit = rate_unit /. 2. +. Float.epsilon

(* A Task needs k failures to miss every attempt and k passes to pass
   every attempt. If the entire cohort has fewer, no eligible Task can
   do so. The writer returns the corresponding endpoint exactly. *)
type criterion = At_least_one of int | All of int

let respects_counts ~scored ~passed criterion value =
  let passes_needed, failures_needed =
    match criterion with
    | At_least_one k -> 1, k
    | All k -> k, 1
  in
  (passed >= passes_needed || value = 0.)
  && (scored - passed >= failures_needed || value = 1.)
;;

let matches_ratio ~scored ~passed value =
  scored > 0
  && respects_counts ~scored ~passed (At_least_one 1) value
  && Float.abs (value -. (float_of_int passed /. float_of_int scored)) <= half_unit
;;

let sample json =
  let* () = unique json in
  let* episodes = count json "episodes" in
  let* scored_episodes = count json "scored_episodes" in
  let* unscored_episodes = count json "unscored_episodes" in
  let* passed = count json "passed" in
  let* run_pass_rate = rate json "run_pass_rate" in
  (* Return the writer's number, including null if no run was scored. *)
  let consistent_rate =
    match run_pass_rate with
    | None -> scored_episodes = 0
    | Some value -> matches_ratio ~scored:scored_episodes ~passed value
  in
  if scored_episodes + unscored_episodes <> episodes || passed > scored_episodes
     || not consistent_rate
  then Error "inconsistent episode counts"
  else Ok { episodes; scored_episodes; unscored_episodes; passed; run_pass_rate }
;;

(* pass@1 averages per Task. Only Tasks with at least k scored attempts
   contribute to pass@k and pass^k, so the three rates need not bracket
   the pooled run rate. An all-pass or all-fail cohort is unambiguous. *)
let consistent_metrics sample ~k ~pass_at_1 ~pass_at_k ~pass_hat_k =
  let scored = sample.scored_episodes and passed = sample.passed in
  let failed = scored - passed in
  (* Independently rounded metrics can land one unit apart, even at k = 1
     where the writer computes 1 - failed/scored and passed/scored. *)
  let tolerance = rate_unit +. Float.epsilon in
  let close a b = Float.abs (a -. b) <= tolerance in
  let possible = respects_counts ~scored ~passed in
  let first =
    match pass_at_1 with
    | None -> scored = 0
    | Some p ->
      (* With t scored tasks, each has at most scored - t + 1 runs.
         Each pass therefore contributes at least 1 / (t * (scored - t + 1))
         to the mean. The denominator is largest at the midpoint. The same
         bound applies to failures in the complementary probability. *)
      let denominator = float_of_int ((scored + 1) / 2) *. float_of_int ((scored + 2) / 2) in
      scored > 0 && possible (At_least_one 1) p
      && p +. half_unit >= float_of_int passed /. denominator
      && 1. -. p +. half_unit >= float_of_int failed /. denominator
  in
  let repeated =
    match pass_at_k, pass_hat_k with
    | None, None -> scored = 0 || k > 1
    | Some _, None | None, Some _ -> false
    | Some any, Some all ->
      scored >= k && possible (At_least_one k) any && possible (All k) all
      && all <= any +. tolerance
      (* When k consumes the whole cohort, a reported k metric implies
         one scored task. Compare against the unrounded ratio. *)
      && (scored <> k || Option.exists (matches_ratio ~scored ~passed) pass_at_1)
      && (k <> 1 || (close all any
                     && Option.exists (fun p -> close p any && close p all) pass_at_1))
  in
  k > 0 && first && repeated
;;

let cohort tier json =
  let* sample = sample json in
  let* tag = J.required_string_field json "evidence_tier" in
  let* suite_id = J.required_nonempty_string_field json "suite_id" in
  let* harness = J.required_nonempty_string_field json "harness" in
  let* arm = J.required_nonempty_string_field json "arm" in
  let* profile_kind = J.required_nonempty_string_field json "profile_kind" in
  let* settings_id = J.required_nonempty_string_field json "settings_id" in
  let* dataset_revisions =
    match json with
    | `Assoc fields when not (List.mem_assoc "dataset_revisions" fields) -> Ok []
    | _ ->
      let* values = J.require_string_list json "dataset_revisions" in
      if List.for_all (fun value -> String.trim value <> "") values
         && List.length (List.sort_uniq String.compare values) = List.length values
      then Ok values
      else Error "invalid dataset revisions"
  in
  let* k = count json "k" in
  let* pass_at_1 = rate json "pass_at_1" in
  let* pass_at_k = rate json "pass_at_k" in
  let* pass_hat_k = rate json "pass_hat_k" in
  if not (String.equal tag tier && consistent_metrics sample ~k ~pass_at_1 ~pass_at_k ~pass_hat_k)
  then Error "inconsistent cohort evidence"
  else Ok { suite_id; harness; arm; profile_kind; settings_id; dataset_revisions; sample;
            k; pass_at_1; pass_at_k; pass_hat_k }
;;

let tier json summaries name =
  let* summary = J.required_object_field summaries name in
  let* totals = sample summary in
  let* suites_count = count summary "suites_count" in
  let* cohorts_count = count summary "cohorts_count" in
  let* safety_measured = count summary "safety_measured" in
  let* safety_violations = count summary "safety_violations" in
  let* rows = J.required_list_field json (name ^ "_cohorts") in
  let* cohorts = J.decode_list name (cohort name) rows in
  let sum get = List.fold_left (fun n c -> n + get c.sample) 0 cohorts in
  let suites = List.sort_uniq String.compare (List.map (fun c -> c.suite_id) cohorts) in
  if List.length suites <> suites_count || List.length cohorts <> cohorts_count
     || safety_violations > safety_measured || safety_measured > totals.episodes
     || sum (fun s -> s.episodes) <> totals.episodes
     || sum (fun s -> s.scored_episodes) <> totals.scored_episodes
     || sum (fun s -> s.passed) <> totals.passed
  then Error "cohorts disagree with their tier"
  else Ok { suites_count; totals; safety_measured; safety_violations; cohorts }
;;

let decode content =
  let* json = Json_util.parse content in
  let* () = unique json in
  let* schema = J.required_string_field json "schema" in
  if not (String.equal schema "masc.benchmark_scorecard.v1")
  then Error "unknown scorecard schema"
  else
    let* campaign_id = J.required_nonempty_string_field json "campaign_id" in
    let* seconds = Json_util.require_float json "generated_at" in
    let* generated_at =
      Time_codec.rfc3339_of_unix_checked seconds
      |> Result.map_error (fun _ -> "invalid scorecard timestamp")
    in
    let* summaries = J.required_object_field json "tier_summaries" in
    let* () = unique summaries in
    let* official_external = tier json summaries "official_external" in
    let* internal_smoke = tier json summaries "internal_smoke" in
    Ok { campaign_id; generated_at; official_external; internal_smoke }
;;

(* Cache the decoded projection per strict file metadata version so Pulse polls
   do not re-read and re-parse an unchanged up-to-8 MB scorecard.json. Every
   call still walks [artifacts/benchmarks] through owned reads so a newer,
   removed, symlinked, or unreadable campaign wins or invalidates honestly. *)
let scorecard_cache : t option File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:32 ()
;;

let cache_hit_hook : (unit -> unit) option Atomic.t = Atomic.make None

let newer ((left_at, left_path) as left) ((right_at, right_path) as right) =
  let by_time = Float.compare left_at right_at in
  let cmp = if by_time <> 0 then by_time else String.compare left_path right_path in
  if cmp >= 0 then left else right
;;

(* An absent file cannot win. A failed inspection leaves the newest
   campaign unknown, even if another campaign was readable. *)
let read ~base_path =
  Eio_guard.check_if_ready ();
  let dir = Filename.concat base_path "artifacts/benchmarks" in
  let load = Fs_compat.load_owned_regular_file_prefix ~ownership_root:base_path in
  let meter = Eio_guard.create_yield_meter () in
  let rec latest newest = function
    | [] -> newest
    | campaign :: rest ->
      Eio_guard.yield_step meter;
      let path = Filename.concat (Filename.concat dir campaign) "scorecard.json" in
      match load ~max_bytes:0 path with
      | Error _ -> None
      | Ok None -> latest newest rest
      | Ok (Some file) ->
        let candidate = file.modified_at, path in
        let newest = Option.fold ~none:candidate ~some:(newer candidate) newest in
        latest (Some newest) rest
  in
  let open Option.Syntax in
  let* names = Result.to_option (Fs_compat.read_owned_directory ~ownership_root:base_path dir) in
  let* _, path = latest None names in
  let cached =
    File_version_cache.Strict.load_lstat_regular
      ~on_hit:(fun () -> Option.iter (fun hook -> hook ()) (Atomic.get cache_hit_hook))
      scorecard_cache path
      ~decode:(fun () ->
        match load ~max_bytes:(8 * 1024 * 1024) path with
        | Ok (Some file) when not file.truncated && String.is_valid_utf_8 file.content ->
          Ok (Result.to_option (decode file.content))
        | Ok (Some _) -> Ok None
        | Ok None | Error _ -> Error ())
  in
  match cached with
  | Ok report -> report
  | Error () -> None
;;

module For_testing = struct
  let with_cache_hit_hook hook f =
    let previous = Atomic.exchange cache_hit_hook (Some hook) in
    Eio_guard.protect ~finally:(fun () -> Atomic.set cache_hit_hook previous) f
  ;;
end
