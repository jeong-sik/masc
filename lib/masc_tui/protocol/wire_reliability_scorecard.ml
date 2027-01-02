open Result.Syntax
module G = Reliability_scorecard_graphql_t

type cohort = {
  suite_id : string;
  harness : string;
  arm : string;
  profile_kind : string;
  settings_id : string;
  dataset_revisions : string list;
  k : int;
  pass_at_1 : float option;
  pass_at_k : float option;
  pass_hat_k : float option;
  episodes : int;
  scored_episodes : int;
  unscored_episodes : int;
  passed : int;
  run_pass_rate : float option;
}

type tier = {
  suites_count : int;
  safety_measured : int;
  safety_violations : int;
  cohorts : cohort list;
  episodes : int;
  scored_episodes : int;
  unscored_episodes : int;
  passed : int;
  run_pass_rate : float option;
}

type available_scorecard = {
  campaign_id : string option;
  generated_at : string option;
  official_external : tier option;
  internal_smoke : tier option;
}

type scorecard =
  | Available of available_scorecard
  | Unavailable

type error_class =
  | Error_forbidden
  | Error_invalid_request
  | Error_unavailable

type scorecard_read =
  | Scorecard_ready of scorecard
  | Scorecard_refused of {
      kind : error_class;
      message : string;
    }

let reliability_scorecard_path = Reliability_scorecard_graphql_query.get_path

let require_nonblank ~field value =
  let trimmed = String.trim value in
  if String.equal trimmed "" then
    Error (Printf.sprintf "reliabilityScorecard %s must not be blank" field)
  else Ok trimmed

let require_nonneg ~field value =
  if value < 0 then
    Error
      (Printf.sprintf "reliabilityScorecard %s must be non-negative (got %d)"
         field value)
  else Ok value

let require_positive ~field value =
  if value <= 0 then
    Error
      (Printf.sprintf "reliabilityScorecard %s must be positive (got %d)" field
         value)
  else Ok value

let decode_rate ~field = function
  | None -> Ok None
  | Some p when Float.is_finite p && p >= 0.0 && p <= 1.0 -> Ok (Some p)
  | Some p ->
      Error
        (Printf.sprintf
           "reliabilityScorecard %s must be finite in [0.0, 1.0] (got %g)"
           field p)

let check_episode_counts ~context ~episodes ~scored_episodes ~unscored_episodes
    ~passed =
  let* episodes = require_nonneg ~field:(context ^ ".episodes") episodes in
  let* scored_episodes =
    require_nonneg ~field:(context ^ ".scoredEpisodes") scored_episodes
  in
  let* unscored_episodes =
    require_nonneg ~field:(context ^ ".unscoredEpisodes") unscored_episodes
  in
  let* passed = require_nonneg ~field:(context ^ ".passed") passed in
  if scored_episodes + unscored_episodes <> episodes then
    Error
      (Printf.sprintf
         "reliabilityScorecard %s scoredEpisodes (%d) + unscoredEpisodes (%d) <> episodes (%d)"
         context scored_episodes unscored_episodes episodes)
  else if passed > scored_episodes then
    Error
      (Printf.sprintf
         "reliabilityScorecard %s passed (%d) > scoredEpisodes (%d)" context
         passed scored_episodes)
  else Ok (episodes, scored_episodes, unscored_episodes, passed)

let decode_list ~label f items =
  let rec loop idx acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest -> (
        match f item with
        | Ok value -> loop (idx + 1) (value :: acc) rest
        | Error reason -> Error (Printf.sprintf "%s[%d]: %s" label idx reason))
  in
  loop 0 [] items

let decode_cohort (c : G.reliability_cohort) =
  let* suite_id = require_nonblank ~field:"cohort.suiteId" c.cohort_suite_id in
  let* harness = require_nonblank ~field:"cohort.harness" c.cohort_harness in
  let* arm = require_nonblank ~field:"cohort.arm" c.cohort_arm in
  let* profile_kind =
    require_nonblank ~field:"cohort.profileKind" c.cohort_profile_kind
  in
  let* settings_id =
    require_nonblank ~field:"cohort.settingsId" c.cohort_settings_id
  in
  let* k = require_positive ~field:"cohort.k" c.cohort_k in
  let* episodes, scored_episodes, unscored_episodes, passed =
    check_episode_counts ~context:"cohort" ~episodes:c.cohort_episodes
      ~scored_episodes:c.cohort_scored_episodes
      ~unscored_episodes:c.cohort_unscored_episodes ~passed:c.cohort_passed
  in
  let* pass_at_1 = decode_rate ~field:"cohort.passAt1" c.cohort_pass_at_1 in
  let* pass_at_k = decode_rate ~field:"cohort.passAtK" c.cohort_pass_at_k in
  let* pass_hat_k = decode_rate ~field:"cohort.passHatK" c.cohort_pass_hat_k in
  let* run_pass_rate =
    decode_rate ~field:"cohort.runPassRate" c.cohort_run_pass_rate
  in
  Ok
    {
      suite_id;
      harness;
      arm;
      profile_kind;
      settings_id;
      dataset_revisions = c.cohort_dataset_revisions;
      k;
      pass_at_1;
      pass_at_k;
      pass_hat_k;
      episodes;
      scored_episodes;
      unscored_episodes;
      passed;
      run_pass_rate;
    }

let decode_tier ~label (t : G.reliability_tier) =
  let* suites_count =
    require_nonneg ~field:(label ^ ".suitesCount") t.tier_suites_count
  in
  let* safety_measured =
    require_nonneg ~field:(label ^ ".safetyMeasured") t.tier_safety_measured
  in
  let* safety_violations =
    require_nonneg ~field:(label ^ ".safetyViolations")
      t.tier_safety_violations
  in
  let* () =
    if safety_violations > safety_measured then
      Error
        (Printf.sprintf
           "reliabilityScorecard %s.safetyViolations (%d) > safetyMeasured (%d)"
           label safety_violations safety_measured)
    else Ok ()
  in
  let* episodes, scored_episodes, unscored_episodes, passed =
    check_episode_counts ~context:label ~episodes:t.tier_episodes
      ~scored_episodes:t.tier_scored_episodes
      ~unscored_episodes:t.tier_unscored_episodes ~passed:t.tier_passed
  in
  let* run_pass_rate =
    decode_rate ~field:(label ^ ".runPassRate") t.tier_run_pass_rate
  in
  let* cohorts =
    decode_list ~label:(label ^ ".cohorts") decode_cohort t.tier_cohorts
  in
  Ok
    {
      suites_count;
      safety_measured;
      safety_violations;
      cohorts;
      episodes;
      scored_episodes;
      unscored_episodes;
      passed;
      run_pass_rate;
    }

let decode_tier_opt ~label = function
  | None -> Ok None
  | Some t -> Result.map Option.some (decode_tier ~label t)

let classify_graphql_error_code = function
  | Some ("FORBIDDEN" | "UNAUTHORIZED") -> Error_forbidden
  | Some
      ( "KEEPER_ROSTER_UNAVAILABLE"
      | "UNAVAILABLE"
      | "INTERNAL_ERROR"
      | "INTERNAL_SERVER_ERROR"
      | "TIMEOUT"
      | "SERVICE_UNAVAILABLE" ) ->
      Error_unavailable
  | Some _ | None -> Error_invalid_request

let extract_graphql_error (envelope : Yojson.Safe.t) =
  match envelope with
  | `Assoc fields -> (
      match List.assoc_opt "errors" fields with
      | None | Some `Null | Some (`List []) -> Ok None
      | Some (`List (first :: _)) -> (
          match first with
          | `Assoc err_fields ->
              let message =
                match List.assoc_opt "message" err_fields with
                | Some (`String msg) when not (String.equal (String.trim msg) "") ->
                    String.trim msg
                | Some
                    ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _
                    | `List _ | `Null | `String _ )
                | None ->
                    "GraphQL reliabilityScorecard query returned an error"
              in
              let code =
                match List.assoc_opt "extensions" err_fields with
                | Some (`Assoc ext_fields) -> (
                    match List.assoc_opt "code" ext_fields with
                    | Some (`String c) -> Some c
                    | Some
                        ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _
                        | `List _ | `Null )
                    | None ->
                        None)
                | Some
                    ( `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _
                    | `Null | `String _ )
                | None ->
                    None
              in
              Ok (Some (classify_graphql_error_code code, message))
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
          | `List _ ->
              Ok
                (Some
                   ( Error_invalid_request
                   , "GraphQL reliabilityScorecard query returned an error" )))
      | Some
          ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `String _ ) ->
          Error "GraphQL response 'errors' field must be an array")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "GraphQL response envelope must be a JSON object"

let decode_reliability_scorecard_read (json : Yojson.Safe.t) =
  let* err_opt = extract_graphql_error json in
  match err_opt with
  | Some (kind, message) -> Ok (Scorecard_refused { kind; message })
  | None -> (
      let* data = Planning_graphql_normalize.extract_data json in
      match
        Reliability_scorecard_graphql_j.query_root_of_string
          (Yojson.Safe.to_string data)
      with
      | exception Atdgen_runtime.Oj_run.Error msg ->
          Error ("reliabilityScorecard GraphQL decode: " ^ msg)
      | exception Yojson.Json_error msg ->
          Error ("reliabilityScorecard JSON decode: " ^ msg)
      | root -> (
          let sc = root.reliability_scorecard in
          match sc.sc_status with
          | G.Scorecard_unavailable -> Ok (Scorecard_ready Unavailable)
          | G.Scorecard_available ->
              let* official_external =
                decode_tier_opt ~label:"officialExternal" sc.sc_official_external
              in
              let* internal_smoke =
                decode_tier_opt ~label:"internalSmoke" sc.sc_internal_smoke
              in
              Ok
                (Scorecard_ready
                   (Available
                      {
                        campaign_id = Wire_common.nonblank_opt_str sc.sc_campaign_id;
                        generated_at = Wire_common.nonblank_opt_str sc.sc_generated_at;
                        official_external;
                        internal_smoke;
                      }))))
