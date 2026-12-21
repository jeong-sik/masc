(** Current Keeper context-observation projection.

    Context occupancy is projected from the newest TurnRecord:
    [input_tokens] is the provider-reported prompt total for the last
    completed turn with explicit [Measured_request] provenance, or the
    context an ACP agent counted its session holding after that turn
    ([Agent_held_context]). Estimates and
    unknown provenance retain their raw count as diagnostics only.
    Prefer its [provider_context_window] when reported; otherwise
    use the configured [context_window] for that same request. The pair describes
    that completed request; it does not predict the next input. This module is the single wire projection for that
    measurement, for its typed absence, and for the separate,
    provider-reported last-turn usage.

    Display-only: nothing here may feed request admission decisions. Fleet
    observation reads only the dated-JSONL tail, never
    checkpoints. *)

let turn_record_source = "turn_record"

type context_provenance =
  | Provenance_measured
  | Provenance_estimated
  | Provenance_unavailable

let context_provenance_to_string = function
  | Provenance_measured -> "measured"
  | Provenance_estimated -> "estimated"
  | Provenance_unavailable -> "unavailable"
;;

(* Closed reason set. Every non-observed outcome names which stage failed;
   an unknown string here is a bug, not a new category. *)
let reason_measurement_missing = "context_measurement_missing"
let reason_undecodable = "turn_record_undecodable"
let reason_read_failed = "turn_record_read_failed"
let reason_without_usage = "turn_record_without_usage"
let reason_trace_mismatch = "turn_record_trace_mismatch"
let reason_cumulative_usage = "conversation_cumulative_usage"
let reason_turn_total_usage = "turn_total_usage"
let reason_usage_scope_unavailable = "usage_scope_unavailable"
let reason_tokens_exceed_window = "context_tokens_exceed_window"
let reason_input_estimate = "context_input_estimate"
let reason_input_provenance_unavailable = "input_provenance_unavailable"

let opt_assoc name to_json = function
  | Some value -> [ name, to_json value ]
  | None -> []
;;

let not_observed_json ?usage_scope ?raw_input_tokens ?context_window ~reason () =
  `Assoc
    ([ "kind", `String "not_observed"; "reason", `String reason ]
     @ opt_assoc "usage_scope" (fun value -> `String value) usage_scope
     @ opt_assoc "raw_input_tokens" (fun value -> `Int value) raw_input_tokens
     @ opt_assoc "context_window" (fun value -> `Int value) context_window)
;;

let missing_measurement_json () =
  not_observed_json ~reason:reason_measurement_missing ()
;;

let context_fields_unavailable
      ?(provenance = Provenance_unavailable)
      ?estimated_ratio
      ~reason
      unavailable
  =
  let provenance_wire = `String (context_provenance_to_string provenance) in
  let estimated_json =
    Json_util.float_opt_to_json
      (Option.map (fun (ratio : Finite_float.t) -> (ratio :> float)) estimated_ratio)
  in
  let context =
    `Assoc
      [ "source", `Null
      ; "context_ratio", `Null
      ; "context_tokens", `Null
      ; "context_max", `Null
      ; "provenance", provenance_wire
      ; "estimated_context_ratio", estimated_json
      ; "metrics_unavailable", unavailable
      ; "metrics_unavailable_reason", `String reason
      ]
  in
  [ "context_ratio", `Null
  ; "context_tokens", `Null
  ; "context_max", `Null
  ; "context_source", `Null
  ; "context_provenance", provenance_wire
  ; "estimated_context_ratio", estimated_json
  ; "context_metrics_unavailable", unavailable
  ; "context_metrics_unavailable_reason", `String reason
  ; "context", context
  ]
;;

let missing_context_fields () =
  context_fields_unavailable
    ~reason:reason_measurement_missing
    (missing_measurement_json ())
;;

type latest_turn_observation =
  | No_turn_record
  | Undecodable_turn_record
  | Turn_record_read_failed of string
  | Observed of Turn_record.t

(* The newest TurnRecord row is a fact the store keeps in memory
   ([Dated_jsonl.last_row]): the append of a row moves it, and the files are
   opened here only when the store does not hold it. The value is the strict
   tail read's. That read keeps failure classes apart: [read_recent] would
   silently skip a malformed newest line and serve the previous row as "the
   measurement", and it flattens listing failures into an empty result.

   A malformed newest row is logged when the files were read. A held one was
   logged by the read that found it. *)
let latest_turn_observation ~config ~keeper_name =
  let of_row ~read_from_files = function
    | None -> No_turn_record
    | Some (Dated_jsonl.Parsed json) ->
      (match Turn_record.of_json json with
       | Ok record -> Observed record
       | Error _ -> Undecodable_turn_record)
    | Some (Dated_jsonl.Malformed_json { path; line_number; detail }) ->
      if read_from_files
      then
        Log.Keeper.warn
          "context observation newest turn-record row is malformed keeper=%s path=%s line=%s: %s"
          keeper_name
          path
          (match line_number with
           | Some line -> string_of_int line
           | None -> "?")
          detail;
      Undecodable_turn_record
  in
  match
    let store = Keeper_types_support.keeper_turn_record_store config keeper_name in
    Dated_jsonl.read_fact store Dated_jsonl.last_row
  with
  | Fact_cell.Held row -> of_row ~read_from_files:false row
  | Fact_cell.Read_and_kept row | Fact_cell.Read_not_kept row ->
    of_row ~read_from_files:true row
  | Fact_cell.Read_failed read_error ->
    let detail = Dated_jsonl.read_error_to_string read_error in
    Log.Keeper.warn
      "context observation turn-record read failed keeper=%s: %s"
      keeper_name
      detail;
    Turn_record_read_failed detail
  | exception (Eio.Cancel.Cancelled _ as error) -> raise error
  | exception exn ->
    let detail = Printexc.to_string exn in
    Log.Keeper.warn
      "context observation turn-record read failed keeper=%s: %s"
      keeper_name
      detail;
    Turn_record_read_failed detail
;;

(* The provider's same-turn report is the actual usable window. The configured
   window remains a fallback for runtimes that do not report one. Never infer
   the provider window from a vendor-specific percentage. *)
let context_window_of_record (record : Turn_record.t) =
  match record.provider_context_window with
  | Some window -> Some window
  | None -> record.context_window
;;

let observed_context_fields (record : Turn_record.t) =
  let opt_int = function
    | Some v -> `Int v
    | None -> `Null
  in
  let tokens = record.usage.input_tokens in
  let window = context_window_of_record record in
  let ratio =
    match tokens, window with
    | Some tokens, Some window when window > 0 ->
      `Float (float_of_int tokens /. float_of_int window)
    | Some _, (Some _ | None) | None, _ -> `Null
  in
  let request_body_bytes =
    match record.request_wire_observation with
    | Some { body_bytes; _ } -> `Int body_bytes
    | None -> `Null
  in
  let provenance_wire = `String (context_provenance_to_string Provenance_measured) in
  let context =
    `Assoc
      [ "source", `String turn_record_source
      ; "context_ratio", ratio
      ; "context_tokens", opt_int tokens
      ; "context_max", opt_int window
      ; "provenance", provenance_wire
      ; "estimated_context_ratio", `Null
      ; "observed_at", `String (Masc_domain.iso8601_of_unix_seconds record.ts)
      ; "turn_ref", Ids.Turn_ref.to_yojson record.turn_ref
      ; "absolute_turn", `Int record.absolute_turn
      ; "request_body_bytes", request_body_bytes
      ; "metrics_unavailable", `Null
      ; "metrics_unavailable_reason", `Null
      ; "usage_scope", `String (Runtime_usage_scope.to_string record.usage.scope)
      ]
  in
  [ "context_ratio", ratio
  ; "context_tokens", opt_int tokens
  ; "context_max", opt_int window
  ; "context_source", `String turn_record_source
  ; "context_provenance", provenance_wire
  ; "estimated_context_ratio", `Null
  ; "context_metrics_unavailable", `Null
  ; "context_metrics_unavailable_reason", `Null
  ; "context", context
  ]
;;

(* The newest TurnRecord read as a measurement or as its typed absence. A
   [Context_unobserved] keeps the evidence its diagnostic writes; a
   [Context_observed] record passed every check above. *)
type unobserved = {
  provenance : context_provenance;
  estimated_ratio : Finite_float.t option;
  reason : string;
  usage_scope : string option;
  raw_input_tokens : int option;
  context_window : int option;
}

type reading =
  | Context_unobserved of unobserved
  | Context_observed of Turn_record.t

let unobserved
      ?(provenance = Provenance_unavailable)
      ?estimated_ratio
      ?usage_scope
      ?raw_input_tokens
      ?context_window
      reason
  =
  Context_unobserved
    { provenance; estimated_ratio; reason; usage_scope; raw_input_tokens; context_window }
;;

let fields_of_reading = function
  | Context_unobserved u ->
    context_fields_unavailable
      ~provenance:u.provenance
      ?estimated_ratio:u.estimated_ratio
      ~reason:u.reason
      (not_observed_json
         ?usage_scope:u.usage_scope
         ?raw_input_tokens:u.raw_input_tokens
         ?context_window:u.context_window
         ~reason:u.reason
         ())
  | Context_observed record -> observed_context_fields record
;;

type view = {
  ratio : float option;
  tokens : int option;
  maximum : int option;
  source : string option;
  view_provenance : context_provenance;
  view_estimated_ratio : float option;
  unavailable_reason : string option;
  observed_at : string option;
  absolute_turn : int option;
}

let view = function
  | Context_unobserved u ->
    { ratio = None
    ; tokens = None
    ; maximum = None
    ; source = None
    ; view_provenance = u.provenance
    ; view_estimated_ratio =
        Option.map (fun (ratio : Finite_float.t) -> (ratio :> float)) u.estimated_ratio
    ; unavailable_reason = Some u.reason
    ; observed_at = None
    ; absolute_turn = None
    }
  | Context_observed record ->
    let tokens = record.usage.input_tokens in
    let maximum = context_window_of_record record in
    { ratio =
        (match tokens, maximum with
         | Some tokens, Some window when window > 0 ->
           Some (float_of_int tokens /. float_of_int window)
         | Some _, (Some _ | None) | None, _ -> None)
    ; tokens
    ; maximum
    ; source = Some turn_record_source
    ; view_provenance = Provenance_measured
    ; view_estimated_ratio = None
    ; unavailable_reason = None
    ; observed_at = Some (Masc_domain.iso8601_of_unix_seconds record.ts)
    ; absolute_turn = Some record.absolute_turn
    }
;;

type context_observation = {
  reading : reading;
  completeness : Dashboard_projection_read.completeness;
}

let context_observation ~config ~keeper_name ~current_trace_id =
  let observation = latest_turn_observation ~config ~keeper_name in
  let completeness = match observation with
    | Turn_record_read_failed detail ->
        Dashboard_projection_read.Partial
          (Printf.sprintf "Keeper %s context TurnRecord read: %s" keeper_name detail)
    | No_turn_record | Undecodable_turn_record | Observed _ -> Complete in
  let reading = match observation with
  | No_turn_record -> unobserved reason_measurement_missing
  | Undecodable_turn_record -> unobserved reason_undecodable
  | Turn_record_read_failed _ -> unobserved reason_read_failed
  | Observed record ->
    (* A reseeded identity starts a new trace while the per-name store keeps
       the previous trace's rows: projecting those would show the prior
       generation's occupancy on a keeper whose context is empty. *)
    if not (String.equal record.trace_id current_trace_id)
    then unobserved reason_trace_mismatch
    else (
      let usage_scope = Runtime_usage_scope.to_string record.usage.scope in
      match record.usage.scope, record.usage.input_tokens, context_window_of_record record with
      | Runtime_usage_scope.Per_request, None, _ -> unobserved reason_without_usage
      | Runtime_usage_scope.Per_request, Some tokens, window ->
        let unmeasured ?provenance ?estimated_ratio reason =
          unobserved ?provenance ?estimated_ratio ~usage_scope ~raw_input_tokens:tokens
            ?context_window:window reason
        in
        (match record.usage.input_provenance with
         | Some Turn_input_provenance.Context_estimate ->
           let estimated_ratio =
             match window with
             | Some maximum when tokens >= 0 && tokens <= maximum ->
               Finite_float.ratio ~numerator:tokens ~denominator:maximum
             | Some _ | None -> None
           in
           unmeasured ~provenance:Provenance_estimated ?estimated_ratio reason_input_estimate
         | None -> unmeasured reason_input_provenance_unavailable
         | Some
             ( Turn_input_provenance.Measured_request
             | Turn_input_provenance.Agent_held_context ) ->
           (match window with
            | Some maximum when maximum > 0 && tokens > maximum ->
              unmeasured reason_tokens_exceed_window
            | Some _ | None -> Context_observed record))
      | Runtime_usage_scope.Turn_total, tokens, window ->
        unobserved ~usage_scope ?raw_input_tokens:tokens ?context_window:window
          reason_turn_total_usage
      | Runtime_usage_scope.Conversation_cumulative, tokens, window ->
        unobserved ~usage_scope ?raw_input_tokens:tokens ?context_window:window
          reason_cumulative_usage
      | Runtime_usage_scope.Usage_scope_unavailable, tokens, window ->
        unobserved ~usage_scope ?raw_input_tokens:tokens ?context_window:window
          reason_usage_scope_unavailable) in
  {reading; completeness}
;;

let context_fields ~config ~keeper_name ~current_trace_id =
  fields_of_reading (context_observation ~config ~keeper_name ~current_trace_id).reading
;;

let last_turn_usage_json_of_meta
      (meta : Keeper_meta_contract.keeper_meta)
  =
  let public_usage_json ~input_tokens ~output_tokens ~observed_at ?resolution () =
    `Assoc
      [ "input_tokens", `Int input_tokens
      ; "output_tokens", `Int output_tokens
      ; "total_tokens", `Int (input_tokens + output_tokens)
      ; ( "observed_at"
        , `String (Masc_domain.iso8601_of_unix_seconds observed_at) )
      ; "source", `String "keeper_runtime_usage"
      ; ( "usage_resolution"
        , match resolution with
          | Some value -> Keeper_usage_resolution.to_json value
          | None -> `Null )
      ]
  in
  match meta.runtime.last_usage_resolution with
  | Some ({ delta = Some delta; observed_at; _ } as resolution) ->
    public_usage_json
      ~input_tokens:delta.input_tokens
      ~output_tokens:delta.output_tokens
      ~observed_at
      ~resolution
      ()
  | Some { delta = None; _ } -> `Null
  | None ->
    let usage = meta.runtime.usage in
    (match usage.last_usage_reported_at with
     | None -> `Null
     | Some observed_at ->
       public_usage_json
         ~input_tokens:usage.last_input_tokens
         ~output_tokens:usage.last_output_tokens
         ~observed_at
         ())
;;

let last_turn_usage_json ~base_path
      (persisted_meta : Keeper_meta_contract.keeper_meta)
  =
  let observation_meta =
    match Keeper_registry.get ~base_path persisted_meta.name with
    | Some entry
      when Keeper_id.Trace_id.equal
             entry.meta.runtime.trace_id
             persisted_meta.runtime.trace_id ->
      entry.meta
    | Some _ | None -> persisted_meta
  in
  last_turn_usage_json_of_meta observation_meta
;;
