(** Compact runtime-trust JSON + degraded snapshot row helpers,
    extracted from operator_control_snapshot.ml. *)

module Trust = Keeper_runtime_trust_snapshot

let compact_runtime_trust_cache_ttl_sec = 10.0

(* Ordinary requests may reuse the compact projection. Source-triggered
   Current reads bypass it, including when no meta timestamp changed. *)
let compact_key id = "operator:keeper-runtime-trust:compact:v3:" ^ id

let compact_runtime_trust_cache_key ~config ~meta =
  compact_key (Trust.cache_identity ~config ~meta)
;;

let project_compact_runtime_trust runtime_trust =
  let member key =
    match Json_util.assoc_member_opt key runtime_trust with
    | Some v -> v
    | None -> `Null
  in
  `Assoc
    [ "disposition", member "disposition"
    ; "disposition_reason", member "disposition_reason"
    ; "operator_disposition", member "operator_disposition"
    ; "operator_disposition_reason", member "operator_disposition_reason"
    ; "needs_attention", member "needs_attention"
    ; "attention_reason", member "attention_reason"
    ; "next_human_action", member "next_human_action"
    ; "execution", member "execution"
    ; "latest_terminal_reason", member "latest_terminal_reason"
    ; "latest_next_action", member "latest_next_action"
    ; "latest_causal_event", member "latest_causal_event"
    ; "recent_tool_calls_unavailable", member "recent_tool_calls_unavailable"
    ; "turn_issue", member "turn_issue"
    ]
;;

type read =
  | Read of Yojson.Safe.t
  | Timed_out of string

let compact_observation (observation : Dashboard_projection_read.observation) =
  {observation with json = project_compact_runtime_trust observation.json}
;;

(* Revalidate invalid rows until the key includes the turn evidence.
   A partial projection must never become a complete cache hit. *)
exception Uncached_observation of Dashboard_projection_read.observation

let load_compact read_policy (source : Trust.summary_source) =
  let read () = compact_observation (source.read_summary ()) in
  match read_policy with
  | Dashboard_projection_read.Current -> Ok (read ())
  | Reuse when Keeper_status_bridge.trace_changed (source.read_runtime ()) -> Ok (read ())
  | Reuse ->
    (* Even on a hit, pair the lookup key with the registration this very
       row observed. A name lookup before forcing the runtime can race it. *)
    let key = compact_key (source.observed_identity ()) in
    let fill () =
      let observation = read () in
      match observation.completeness, Json_util.assoc_member_opt "turn_issue" observation.json with
      | Complete, (None | Some `Null) -> observation.json
      | Complete, Some _ | Partial _, _ -> raise_notrace (Uncached_observation observation)
    in
    match Dashboard_cache.get_or_compute_fresh key
            ~ttl:compact_runtime_trust_cache_ttl_sec
            (Pool_work.cpu
               ~name:"Operator_control_snapshot_trust.read_compact_keeper_runtime_trust" fill)
    with
    | exception Uncached_observation observation -> Ok observation
    | json when Dashboard_cache.is_timeout_envelope json ->
      let detail =
        match Json_util.assoc_member_opt "message" json with
        | Some (`String msg) when String.length (String.trim msg) > 0 -> msg
        | Some _ | None -> "runtime trust cache timed out"
      in
      Error detail
    | json ->
      Ok { Dashboard_projection_read.json; next_deadline_unix = None; completeness = Complete }
;;

let unavailable detail =
  { Dashboard_projection_read.json = `Null
  ; next_deadline_unix = None
  ; completeness = Partial detail }
;;

let read_row ~source ~read_policy ~config ~meta =
  let sample policy =
    let capture : Trust.summary_source = source ~meta in
    let result = load_compact policy capture in
    result, capture.read_runtime ()
  in
  let current = Keeper_status_bridge.registration_matches config meta in
  let ((_, reading) as first) = sample read_policy in
  if Keeper_status_bridge.trace_changed reading || current reading then first
  else
    (* A forced lazy value belongs to the previous lane. Give the new
       registration its own capture and never publish a mixed row. *)
    let ((_, reading) as second) = sample Current in
    if Keeper_status_bridge.trace_changed reading || current reading then second
    else Ok (unavailable Keeper_status_bridge.trace_changed_reason), reading
;;

let read_compact_keeper_runtime_trust ~read_policy ~config ~meta =
  match read_row ~source:(Trust.summary_source ~config) ~read_policy ~config ~meta with
  | Ok observation, _ -> Read observation.json
  | Error detail, _ -> Timed_out detail
;;

let observe_row ~source ~read_policy ~config ~meta =
  try
    match read_row ~source ~read_policy ~config ~meta with
    | Ok observation, reading -> observation, reading
    | Error detail, reading -> unavailable detail, reading
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    let detail = Printexc.to_string exn in
    Log.Dashboard.warn
      "operator snapshot trust compact failed for keeper %s: %s"
      meta.Keeper_meta_contract.name
      detail;
    unavailable detail, Keeper_status_bridge.observe_runtime config meta
;;

let keeper_runtime_trust_observation ~read_policy ~config ~meta =
  fst (observe_row ~source:(Trust.summary_source ~config) ~read_policy ~config ~meta)
;;

let fleet_rows ~keeper_names ~profile_snapshot ~read_policy ~config =
  let source, attention = Trust.fleet_sources ~keeper_names ~read_policy ~profile_snapshot ~config in
  observe_row ~source ~read_policy ~config, attention
;;

let fleet_readers ~keeper_names ~profile_snapshot ~read_policy ~config =
  let sample, attention = fleet_rows ~keeper_names ~profile_snapshot ~read_policy ~config in
  (fun ~meta -> fst (sample ~meta)), attention
;;
