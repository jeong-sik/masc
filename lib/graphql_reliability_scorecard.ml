module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module R = Reliability_scorecard

let value name typ get =
  Schema.field name ~typ ~args:Arg.[] ~resolve:(fun _ row -> get row)
;;

let text name get = value name (Schema.non_null Schema.string) get
let count name get = value name (Schema.non_null Schema.int) get

let sample_fields (get : 'a -> R.sample) =
  [ count "episodes" (fun row -> (get row).episodes)
  ; count "scoredEpisodes" (fun row -> (get row).scored_episodes)
  ; count "unscoredEpisodes" (fun row -> (get row).unscored_episodes)
  ; count "passed" (fun row -> (get row).passed)
  ; value "runPassRate" Schema.float (fun row -> (get row).run_pass_rate)
  ]
;;

let cohort_typ =
  Schema.obj "ReliabilityCohort" ~fields:
    ([ text "suiteId" (fun (c : R.cohort) -> c.suite_id)
     ; text "harness" (fun (c : R.cohort) -> c.harness)
     ; text "arm" (fun (c : R.cohort) -> c.arm)
     ; text "profileKind" (fun (c : R.cohort) -> c.profile_kind)
     ; text "settingsId" (fun (c : R.cohort) -> c.settings_id)
     ; value "datasetRevisions" (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
         (fun (c : R.cohort) -> c.dataset_revisions)
     ; count "k" (fun (c : R.cohort) -> c.k)
     ; value "passAt1" Schema.float (fun (c : R.cohort) -> c.pass_at_1)
     ; value "passAtK" Schema.float (fun (c : R.cohort) -> c.pass_at_k)
     ; value "passHatK" Schema.float (fun (c : R.cohort) -> c.pass_hat_k)
     ] @ sample_fields (fun (c : R.cohort) -> c.sample))
;;

let tier_typ =
  Schema.obj "ReliabilityTier" ~fields:
    ([ count "suitesCount" (fun (t : R.tier) -> t.suites_count)
     ; count "safetyMeasured" (fun (t : R.tier) -> t.safety_measured)
     ; count "safetyViolations" (fun (t : R.tier) -> t.safety_violations)
     ; value "cohorts" (Schema.non_null (Schema.list (Schema.non_null cohort_typ)))
         (fun (t : R.tier) -> t.cohorts)
     ] @ sample_fields (fun (t : R.tier) -> t.totals))
;;

type status = Available | Unavailable

let scorecard_typ =
  let status_typ =
    Schema.enum "ReliabilityScorecardStatus" ~values:
      [ Schema.enum_value "AVAILABLE" ~value:Available
      ; Schema.enum_value "UNAVAILABLE" ~value:Unavailable
      ]
  in
  Schema.obj "ReliabilityScorecard" ~fields:
    [ value "status" (Schema.non_null status_typ)
        (function Some _ -> Available | None -> Unavailable)
    ; value "campaignId" Schema.string (Option.map (fun (r : R.t) -> r.campaign_id))
    ; value "generatedAt" Schema.string (Option.map (fun (r : R.t) -> r.generated_at))
    ; value "officialExternal" tier_typ (Option.map (fun (r : R.t) -> r.official_external))
    ; value "internalSmoke" tier_typ (Option.map (fun (r : R.t) -> r.internal_smoke))
    ]
;;

let field =
  Schema.io_field "reliabilityScorecard"
    ~doc:"The latest stored benchmark campaign. Each tier counts its own scored runs. Missing or unusable evidence is unavailable."
    ~typ:(Schema.non_null scorecard_typ) ~args:Arg.[]
    ~resolve:(fun info () ->
      let open Result.Syntax in
      let* live =
        Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"reliabilityScorecard"
      in
      Ok (Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        R.read ~base_path:live.workspace_config.base_path)))
;;
