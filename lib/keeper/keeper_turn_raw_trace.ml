open Result.Syntax

type t =
  { config : Workspace.config
  ; keeper_name : string
  ; session_id : string
  ; sink : Agent_core.Raw_trace.t option
  }

let open_sink ~config ~keeper_name ~session_id =
  let* path =
    match Keeper_types_support.keeper_raw_trace_turn_path config keeper_name with
    | path -> Ok path
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> Error (Agent_core.Error.Internal (Printexc.to_string exn))
  in
  Agent_core.Raw_trace.create
    ~session_id
    ~offload:
      { Agent_core.Offload.offload =
          (fun work -> Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ work)
      }
    ~path
    ()

let create ~config ~keeper_name ~trace_id =
  let session_id = Keeper_id.Trace_id.to_string trace_id in
  let sink =
    match open_sink ~config ~keeper_name ~session_id with
    | Ok sink -> Some sink
    | Error error ->
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string RawTraceSinkDegraded)
        ~labels:[ "keeper", keeper_name ]
        ();
      Log.Keeper.warn ~keeper_name
        "raw-trace sink degraded; dispatching turn untraced: %s"
        (Agent_core.Error.to_string error);
      None
  in
  { config; keeper_name; session_id; sink }

let sink t = t.sink

let reference ~session_id (run : Agent_core.Raw_trace.run_ref)
  : (Turn_record.raw_trace_run_ref, string) result
  =
  match run.session_id with
  | None -> Error "missing session identity"
  | Some run_session when not (String.equal run_session session_id) ->
    Error "session identity does not match the keeper trace"
  | Some session_id ->
    Ok
      { worker_run_id = run.worker_run_id
      ; path = run.path
      ; start_seq = run.start_seq
      ; end_seq = run.end_seq
      ; agent_name = run.agent_name
      ; session_id
      }

let recorded_run t ~reported =
  let last_closed () = Option.bind t.sink Agent_core.Raw_trace.last_run in
  let run = match reported with Some _ -> reported | None -> last_closed () in
  Option.bind run (fun (run : Agent_core.Raw_trace.run_ref) ->
    match reference ~session_id:t.session_id run with
    | Ok reference -> Some reference
    | Error detail ->
      Log.Keeper.warn ~keeper_name:t.keeper_name
        "raw-trace run reference omitted from turn record: worker_run_id=%s: %s"
        run.worker_run_id detail;
      None)

let count t ?(labels = []) (metric : Keeper_metrics.t) delta =
  Otel_metric_store.inc_counter
    (Keeper_metrics.to_string metric)
    ~labels:(("keeper", t.keeper_name) :: labels)
    ~delta:(float_of_int delta)
    ()

let prune_unnamed t =
  match Keeper_raw_trace_retention.prune ~config:t.config ~keeper_name:t.keeper_name () with
  | Error error ->
    count t RawTraceRetentionSkipped 1
      ~labels:[ "reason", Keeper_raw_trace_retention.error_kind error ];
    Log.Keeper.warn ~keeper_name:t.keeper_name
      "raw-trace retention skipped after TurnRecord commit without gating the turn: %s"
      (Keeper_raw_trace_retention.error_to_string error)
  | Ok { removed; deletion_failures; _ } ->
    if removed > 0 then count t RawTraceRetentionDeleted removed;
    (match deletion_failures with
     | [] -> ()
     | first :: _ ->
       let failed = List.length deletion_failures in
       count t RawTraceRetentionUnlinkFailed failed;
       Log.Keeper.warn ~keeper_name:t.keeper_name
         "raw-trace retention completed with %d unlink failure(s); first=%s: %s"
         failed first.path first.detail)

let prune t = if Option.is_some t.sink then prune_unnamed t
