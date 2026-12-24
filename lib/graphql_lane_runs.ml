module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

let lane_run_key_codec = Graphql_connections.make_timed_id_key_codec ~prefix:"laneRun"

let lane_run_kind_typ =
  Schema.enum "LaneRunKind"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (String.uppercase_ascii
                (Retained_lane_runs.run_kind_label v))
             ~value:v)
         Retained_lane_runs.all_of_run_kind)

let lane_run_kind_arg_typ =
  Arg.enum "LaneRunKind"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (String.uppercase_ascii
                (Retained_lane_runs.run_kind_label v))
             ~value:v)
         Retained_lane_runs.all_of_run_kind)

let lane_run_status_filter_arg_typ =
  Arg.enum "LaneRunStatusFilter"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (String.uppercase_ascii
                (Retained_lane_runs.status_filter_label v))
             ~value:v)
         Retained_lane_runs.all_of_status_filter)

let lane_run_status_typ =
  Schema.enum "LaneRunStatus"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (String.uppercase_ascii (Lane_run_status.label v))
             ~value:v)
         Lane_run_status.all)

let lane_run_failure_typ =
  Schema.obj "LaneRunFailure"
    ~fields:
      [ Schema.field "code"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Lane_run_status.failure) ->
            f.Lane_run_status.code)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Lane_run_status.failure) ->
            f.Lane_run_status.detail)
      ]

let lane_run_completion_origin_typ =
  Schema.enum "LaneRunCompletionOrigin"
    ~values:
      [ Schema.enum_value "PRODUCER" ~value:Exact_lane_run_registry.Producer
      ; Schema.enum_value "RESTART_REPLAY"
          ~value:Exact_lane_run_registry.Restart_replay
      ]

let lane_run_intended_status_typ =
  Schema.enum "LaneRunIntendedStatus"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (String.uppercase_ascii
                (Retained_lane_runs.intended_status_label v))
             ~value:v)
         Retained_lane_runs.all_of_intended_status)

let lane_run_persistence_state_typ =
  Schema.enum "LaneRunPersistenceState"
    ~values:
      [ Schema.enum_value "NOT_PERSISTED"
          ~value:Exact_lane_run_registry.Not_persisted
      ; Schema.enum_value "DURABILITY_UNKNOWN"
          ~value:Exact_lane_run_registry.Durability_unknown
      ]

let lane_run_usage_typ =
  Schema.obj "LaneRunUsage"
    ~fields:
      [ Schema.field "inputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Exact_lane_run_registry.usage) -> u.input_tokens)
      ; Schema.field "outputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Exact_lane_run_registry.usage) -> u.output_tokens)
      ; Schema.field "cacheCreationInputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Exact_lane_run_registry.usage) ->
            u.cache_creation_input_tokens)
      ; Schema.field "cacheReadInputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Exact_lane_run_registry.usage) ->
            u.cache_read_input_tokens)
      ; Schema.field "costUsd"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (u : Exact_lane_run_registry.usage) -> u.cost_usd)
      ]

let lane_run_persistence_failure_typ =
  Schema.obj "LaneRunPersistenceFailure"
    ~fields:
      [ Schema.field "intendedStatus"
          ~typ:(Schema.non_null lane_run_intended_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (pf : Retained_lane_runs.persistence_failure) ->
            pf.intended_status)
      ; Schema.field "intendedFailure"
          ~typ:lane_run_failure_typ
          ~args:Arg.[]
          ~resolve:(fun _ (pf : Retained_lane_runs.persistence_failure) ->
            pf.intended_failure)
      ; Schema.field "error"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (pf : Retained_lane_runs.persistence_failure) ->
            pf.error)
      ; Schema.field "state"
          ~typ:(Schema.non_null lane_run_persistence_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (pf : Retained_lane_runs.persistence_failure) ->
            pf.state)
      ]

type lane_run_slot_observation_state =
  | Lrso_unobserved
  | Lrso_unavailable
  | Lrso_available
[@@deriving enumerate]

let lane_run_slot_observation_state_name = function
  | Lrso_unobserved -> "UNOBSERVED"
  | Lrso_unavailable -> "UNAVAILABLE"
  | Lrso_available -> "AVAILABLE"

let lane_run_slot_observation_state_typ =
  Schema.enum "LaneRunSlotObservationState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (lane_run_slot_observation_state_name v) ~value:v)
         all_of_lane_run_slot_observation_state)

let lane_run_slot_observations_typ =
  Schema.obj "LaneRunSlotObservations"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null lane_run_slot_observation_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _
              (obs : (Exact_lane_slot_observation.t list, string) result option) ->
            match obs with
            | None -> Lrso_unobserved
            | Some (Error _) -> Lrso_unavailable
            | Some (Ok _) -> Lrso_available)
      ; Schema.field "detail"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _
              (obs : (Exact_lane_slot_observation.t list, string) result option) ->
            match obs with
            | Some (Error detail) -> Some detail
            | None | Some (Ok _) -> None)
      ; Schema.field "observationsJson"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _
              (obs : (Exact_lane_slot_observation.t list, string) result option) ->
            match obs with
            | Some (Ok values) ->
                Some
                  (Yojson.Safe.to_string
                     (Exact_lane_run_registry.slot_observations_to_json values))
            | None | Some (Error _) -> None)
      ]

let lane_run_typ =
  Schema.obj "LaneRun"
    ~doc:
      "One run retained by the exact output, Task verification or Goal \
       verification registry. failure is set exactly when an exact output run \
       FAILED."
    ~fields:
      [ Schema.field "runId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.run_id)
      ; Schema.field "runKind"
          ~typ:(Schema.non_null lane_run_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.run_kind)
      ; Schema.field "lane"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.lane)
      ; Schema.field "subjectId"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.subject_id)
      ; Schema.field "status"
          ~typ:(Schema.non_null lane_run_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.status)
      ; Schema.field "failure"
          ~typ:lane_run_failure_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.failure)
      ; Schema.field "startedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.started_at)
      ; Schema.field "actor"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.actor)
      ; Schema.field "cursor"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            Graphql_relay_connection.encode_key_cursor lane_run_key_codec
              (r.Retained_lane_runs.started_at, r.Retained_lane_runs.run_id))
      ; Schema.field "elapsedSeconds"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.elapsed_s)
      ; Schema.field "selectedSlot"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.selected_slot)
      ; Schema.field "completionOrigin"
          ~typ:lane_run_completion_origin_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.completion_origin)
      ; Schema.field "usage"
          ~typ:lane_run_usage_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.usage)
      ; Schema.field "persistenceFailure"
          ~typ:lane_run_persistence_failure_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.persistence_failure)
      ; Schema.field "slotObservations"
          ~typ:lane_run_slot_observations_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Retained_lane_runs.row) ->
            r.Retained_lane_runs.slot_observations)
      ]

type lane_run_page_view =
  { lrp_runs : Retained_lane_runs.row list
  ; lrp_total : int
  ; lrp_has_more : bool
  ; lrp_next_cursor : string option
  ; lrp_generated_at : string
  }

let lane_run_page_typ =
  Schema.obj "LaneRunPage"
    ~fields:
      [ Schema.field "runs"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null lane_run_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> p.lrp_runs)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> List.length p.lrp_runs)
      ; Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> p.lrp_total)
      ; Schema.field "hasMore"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> p.lrp_has_more)
      ; Schema.field "nextCursor"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> p.lrp_next_cursor)
      ; Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : lane_run_page_view) -> p.lrp_generated_at)
      ]

type lane_run_payload_availability_state =
  | Lrpa_available
  | Lrpa_not_loaded
  | Lrpa_unavailable
[@@deriving enumerate]

let lane_run_payload_availability_state_name = function
  | Lrpa_available -> "AVAILABLE"
  | Lrpa_not_loaded -> "NOT_LOADED"
  | Lrpa_unavailable -> "UNAVAILABLE"

let lane_run_payload_availability_state_typ =
  Schema.enum "LaneRunPayloadAvailabilityState"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value
             (lane_run_payload_availability_state_name v)
             ~value:v)
         all_of_lane_run_payload_availability_state)

type lane_run_payload_error_code =
  | Lrpe_source_unavailable
  | Lrpe_missing_registration
  | Lrpe_missing_completion
  | Lrpe_invalid_payload
  | Lrpe_snapshot_changed
[@@deriving enumerate]

let lane_run_payload_error_code_name = function
  | Lrpe_source_unavailable -> "SOURCE_UNAVAILABLE"
  | Lrpe_missing_registration -> "MISSING_REGISTRATION"
  | Lrpe_missing_completion -> "MISSING_COMPLETION"
  | Lrpe_invalid_payload -> "INVALID_PAYLOAD"
  | Lrpe_snapshot_changed -> "SNAPSHOT_CHANGED"

let lane_run_payload_error_code_of :
    Exact_lane_run_registry.payload_read_error -> lane_run_payload_error_code =
  function
  | Source_unavailable _ -> Lrpe_source_unavailable
  | Missing_registration -> Lrpe_missing_registration
  | Missing_completion -> Lrpe_missing_completion
  | Invalid_payload _ -> Lrpe_invalid_payload
  | Snapshot_changed -> Lrpe_snapshot_changed

let lane_run_payload_error_code_typ =
  Schema.enum "LaneRunPayloadErrorCode"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (lane_run_payload_error_code_name v) ~value:v)
         all_of_lane_run_payload_error_code)

let lane_run_payload_error_typ =
  Schema.obj "LaneRunPayloadError"
    ~fields:
      [ Schema.field "code"
          ~typ:(Schema.non_null lane_run_payload_error_code_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (err : Exact_lane_run_registry.payload_read_error) ->
            lane_run_payload_error_code_of err)
      ; Schema.field "message"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (err : Exact_lane_run_registry.payload_read_error) ->
            Exact_lane_run_registry.payload_read_error_to_string err)
      ]

let lane_run_payload_availability_typ =
  Schema.obj "LaneRunPayloadAvailability"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null lane_run_payload_availability_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Exact_lane_run_registry.payload_availability) ->
            match a with
            | Available -> Lrpa_available
            | Not_loaded -> Lrpa_not_loaded
            | Unavailable _ -> Lrpa_unavailable)
      ; Schema.field "error"
          ~typ:lane_run_payload_error_typ
          ~args:Arg.[]
          ~resolve:(fun _ (a : Exact_lane_run_registry.payload_availability) ->
            match a with
            | Unavailable err -> Some err
            | Available | Not_loaded -> None)
      ]

let lane_run_skill_evidence_state_typ =
  Schema.enum "LaneRunSkillEvidenceState"
    ~values:[ Schema.enum_value "NO_KEEPER_SKILLS" ~value:() ]

type lane_run_detail_found =
  { lrdf_generated_at : string
  ; lrdf_run : Retained_lane_runs.row
  ; lrdf_payload : Retained_lane_runs.payload
  }

let lane_run_detail_found_typ =
  Schema.obj "LaneRunDetailFound"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) -> d.lrdf_generated_at)
      ; Schema.field "run"
          ~typ:(Schema.non_null lane_run_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) -> d.lrdf_run)
      ; Schema.field "inputJson"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) ->
            Yojson.Safe.to_string d.lrdf_payload.input_json)
      ; Schema.field "outputJson"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) ->
            Option.map Yojson.Safe.to_string d.lrdf_payload.output_json)
      ; Schema.field "inputAvailability"
          ~typ:(Schema.non_null lane_run_payload_availability_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) ->
            d.lrdf_payload.input_availability)
      ; Schema.field "outputAvailability"
          ~typ:lane_run_payload_availability_typ
          ~args:Arg.[]
          ~resolve:(fun _ (d : lane_run_detail_found) ->
            d.lrdf_payload.output_availability)
      ; Schema.field "skillEvidenceState"
          ~typ:(Schema.non_null lane_run_skill_evidence_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : lane_run_detail_found) -> ())
      ]

let lane_run_detail_not_found_typ =
  Schema.obj "LaneRunDetailNotFound"
    ~fields:
      [ Schema.field "runId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (run_id : string) -> run_id)
      ]

let lane_run_detail_ambiguous_typ =
  Schema.obj "LaneRunDetailAmbiguous"
    ~fields:
      [ Schema.field "runId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((run_id, _reason) : string * string) -> run_id)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_run_id, reason) : string * string) -> reason)
      ]

let lane_run_detail_result_typ :
    (Graphql_request_context.ctx, [ `LaneRunDetailResult ]) Schema.abstract_typ =
  Schema.union "LaneRunDetailResult"

let lane_run_detail_as_found =
  Schema.add_type lane_run_detail_result_typ lane_run_detail_found_typ

let lane_run_detail_as_not_found =
  Schema.add_type lane_run_detail_result_typ lane_run_detail_not_found_typ

let lane_run_detail_as_ambiguous =
  Schema.add_type lane_run_detail_result_typ lane_run_detail_ambiguous_typ

(* A list and its page aliases must filter the same rows. Share the verifier
   snapshots with their own top-level queries, including the skipped-scan rule. *)
let load_lane_runs_memoized (live : Graphql_request_context.live_ctx) =
  Graphql_request_context.memoize "lane_runs" live.Graphql_request_context.lane_runs_cache (fun () ->
      let mlr_exact_runs =
        Exact_lane_run_registry.list_runs (Exact_lane_run_registry.global ())
      in
      let mlr_verification_runs = (Graphql_request_context.load_verification_runs_memoized live).Graphql_request_context.mvr_runs in
      let mlr_goal_verification_runs =
        (Graphql_request_context.load_goal_verification_runs_memoized live).Graphql_request_context.mgvr_rows
        |> List.filter_map (function
          | Goal_verification_run_registry.Review run -> Some run
          | Goal_verification_run_registry.Scan_skipped _ -> None)
      in
      { Graphql_request_context.mlr_generated_at = Masc_domain.now_iso ()
      ; mlr_exact_runs
      ; mlr_verification_runs
      ; mlr_goal_verification_runs
      ; mlr_details = Hashtbl.create 4
      })

let lookup_lane_run snapshot ~run_id =
  let open Retained_lane_runs in
  match Hashtbl.find_opt snapshot.Graphql_request_context.mlr_details run_id with
  | Some detail -> detail
  | None ->
      let detail =
        match
          lookup_with ~run_id ~exact_runs:snapshot.Graphql_request_context.mlr_exact_runs
            ~verification_runs:snapshot.Graphql_request_context.mlr_verification_runs
            ~goal_verification_runs:snapshot.Graphql_request_context.mlr_goal_verification_runs
        with
        | Lookup_found (Exact_run summary as selected) ->
            (* Only the exact registry keeps payloads outside its projection.
               A completion or eviction between selection and this read must
               not attach another observation's result to the selected row. *)
            (match
               Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   Exact_lane_run_registry.get (Exact_lane_run_registry.global ()) ~run_id)
             with
             | Some loaded when row (Exact_run loaded) = row selected ->
                 Lookup_found (Exact_run loaded)
             | Some _ | None ->
                 let changed = Exact_lane_run_registry.Unavailable Snapshot_changed in
                 Lookup_found
                   (Exact_run
                      { summary with
                        input_availability = changed
                      ; output_availability =
                          Option.map (fun _ -> changed) summary.output_availability
                      }))
        | (Lookup_found (Task_verification_run _ | Goal_verification_run _)
          | Lookup_not_found | Lookup_ambiguous) as result -> result
      in
      Hashtbl.replace snapshot.Graphql_request_context.mlr_details run_id detail;
      detail

let select_lane_runs_page live ~limit ~lane_id ~run_kind ~status ~cursor =
  let trim_non_blank text =
    let trimmed = String.trim text in
    if String.equal trimmed "" then None else Some trimmed
  in
  let limit =
    Option.value ~default:Retained_lane_runs.page_default limit
    |> max 1
    |> min Retained_lane_runs.page_max
  in
  let lane_res =
    match Option.bind lane_id trim_non_blank with
    | None -> Ok None
    | Some lane ->
        if Option.is_some (Lane_run_identity.of_id lane) then Ok (Some lane)
        else
          Error
            (Gql_field_error.Failed
               (Printf.sprintf "unknown standalone lane %S" lane))
  in
  let before_res =
    match Option.bind cursor trim_non_blank with
    | None -> Ok None
    | Some raw ->
        Graphql_relay_connection.decode_key_cursor lane_run_key_codec raw
        |> Result.map Option.some
        |> Result.map_error Gql_field_error.failed
  in
  match lane_res, before_res with
  | (Error _ as err), (Ok _ | Error _) | Ok _, (Error _ as err) -> err
  | Ok lane, Ok before ->
      let snapshot = load_lane_runs_memoized live in
      let page =
        Retained_lane_runs.select_page ~limit ~before ~lane ~run_kind ~status
          ~exact_runs:snapshot.Graphql_request_context.mlr_exact_runs
          ~verification_runs:snapshot.Graphql_request_context.mlr_verification_runs
          ~goal_verification_runs:snapshot.Graphql_request_context.mlr_goal_verification_runs
      in
      let runs = List.map Retained_lane_runs.row page.runs in
      let next_cursor =
        if not page.has_more then None
        else
          match List.rev runs with
          | last :: _ ->
              Some
                (Graphql_relay_connection.encode_key_cursor lane_run_key_codec
                   (last.started_at, last.run_id))
          | [] -> None
      in
      Ok
        { lrp_runs = runs
        ; lrp_total = page.total
        ; lrp_has_more = page.has_more
        ; lrp_next_cursor = next_cursor
        ; lrp_generated_at = snapshot.Graphql_request_context.mlr_generated_at
        }
