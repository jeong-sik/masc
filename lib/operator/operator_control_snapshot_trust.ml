(** Compact runtime-trust JSON + degraded snapshot row helpers,
    extracted from operator_control_snapshot.ml. *)

(* Local copies of trivial helpers to avoid sibling -> parent cycle. *)
let compact_runtime_trust_cache_ttl_sec = 10.0

(* Ordinary requests may reuse the compact projection. Source-triggered
   Current reads bypass it, including when no meta timestamp changed. *)
let compact_runtime_trust_cache_key
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
  =
  "operator:keeper-runtime-trust:compact:v2:"
  ^ Keeper_runtime_trust_snapshot.cache_identity ~config ~meta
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

(* Compact keys currently track metadata, so even a completely read
   invalid verdict needs revalidation on the next request. *)
exception Uncached_observation of Dashboard_projection_read.observation

let read_compact ~read_policy ~config ~meta observe =
  let read () = compact_observation (observe ~meta) in
  match read_policy with
  | Dashboard_projection_read.Current -> Ok (read ())
  | Reuse ->
    let fill () =
      let observation = read () in
      match observation.completeness, Json_util.assoc_member_opt "turn_issue" observation.json with
      | Complete, (None | Some `Null) -> observation.json
      | Complete, Some _ | Partial _, _ -> raise_notrace (Uncached_observation observation)
    in
    match Dashboard_cache.get_or_compute_fresh (compact_runtime_trust_cache_key ~config ~meta)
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
    | _ when not (Keeper_status_bridge.current_trace config meta) ->
      (* The cache is keyed by the requested meta. Registration may have
         moved to another trace during or after this fill. *)
      Ok (read ())
    | json ->
      Ok { Dashboard_projection_read.json; next_deadline_unix = None; completeness = Complete }
;;

let read_compact_keeper_runtime_trust ~read_policy ~config ~meta =
  match read_compact ~read_policy ~config ~meta (Keeper_runtime_trust_snapshot.summary_observation ~config) with
  | Ok observation -> Read observation.json
  | Error detail -> Timed_out detail
;;

let observe_row ~observe ~read_policy ~config ~meta =
  try
    match read_compact ~read_policy ~config ~meta observe with
    | Ok observation -> observation
    | Error detail ->
      { Dashboard_projection_read.json = `Null
      ; next_deadline_unix = None
      ; completeness = Partial detail
      }
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    let detail = Printexc.to_string exn in
    Log.Dashboard.warn
      "operator snapshot trust compact failed for keeper %s: %s"
      meta.Keeper_meta_contract.name
      detail;
    { Dashboard_projection_read.json = `Null
    ; next_deadline_unix = None
    ; completeness = Partial detail
    }
;;

let keeper_runtime_trust_observation ~read_policy ~config ~meta =
  observe_row ~observe:(Keeper_runtime_trust_snapshot.summary_observation ~config)
    ~read_policy ~config ~meta
;;

let fleet_readers ~keeper_names ~profile_snapshot ~read_policy ~config =
  let observe, attention = Keeper_runtime_trust_snapshot.fleet_readers
      ~keeper_names ~read_policy ~profile_snapshot ~config in
  observe_row ~observe ~read_policy ~config, attention
;;
