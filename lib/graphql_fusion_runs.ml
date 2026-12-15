module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Projection = Fusion_run_projection
open Result.Syntax

type registry_snapshot =
  { generated_at : string
  ; replay : Run_registry_core.replay_status
  ; all_runs : Fusion_run_registry.run list
  ; runs_by_id : (string, Fusion_run_registry.run) Hashtbl.t
  }

type origin_posts_snapshot =
  { posts : Board.post list
  ; by_run_id : (string, Board.post) Hashtbl.t
  }

type request =
  { registry : Fusion_run_registry.t
  ; mutable registry_snapshot : registry_snapshot option
  ; mutable origin_posts_snapshot : origin_posts_snapshot option
  }

let create_request ?(registry = Fusion_run_registry.global ()) () =
  { registry; registry_snapshot = None; origin_posts_snapshot = None }

type authorized =
  { request : request
  ; reader : Masc_board_handlers.Board_access.reader
  ; reads_keeper : string -> bool
  }

(* ------------------------------------------------------------------------- *)
(* Per-request observation capture                                           *)
(* ------------------------------------------------------------------------- *)

let capture_registry_snapshot (req : request) : registry_snapshot =
  match req.registry_snapshot with
  | Some snap -> snap
  | None ->
      let all_runs = Fusion_run_registry.list_runs req.registry in
      let replay = Fusion_run_registry.replay_status req.registry in
      let generated_at = Masc_domain.now_iso () in
      let runs_by_id = Hashtbl.create (max 16 (List.length all_runs)) in
      List.iter
        (fun (run : Fusion_run_registry.run) ->
          Hashtbl.replace runs_by_id run.run_id run)
        all_runs;
      let snap = { generated_at; replay; all_runs; runs_by_id } in
      req.registry_snapshot <- Some snap;
      snap

let capture_origin_posts_snapshot (req : request)
    ~(reader : Masc_board_handlers.Board_access.reader) : origin_posts_snapshot =
  match req.origin_posts_snapshot with
  | Some snap -> snap
  | None ->
      let posts = Board_dispatch.list_posts_by_run_origin ~reader () in
      let by_run_id = Hashtbl.create (max 16 (List.length posts)) in
      List.iter
        (fun (post : Board.post) ->
          match post.origin with
          | Some { source = Some "fusion"; fusion_run_id = Some run_id; _ }
            when not (Hashtbl.mem by_run_id run_id) ->
              Hashtbl.add by_run_id run_id post
          | Some _ | None -> ())
        posts;
      let snap = { posts; by_run_id } in
      req.origin_posts_snapshot <- Some snap;
      snap

(* ------------------------------------------------------------------------- *)
(* Closed enums & view records                                               *)
(* ------------------------------------------------------------------------- *)

let topology_name = function
  | Fusion_types.Simple -> "SIMPLE"
  | Fusion_types.Refine -> "REFINE"
  | Fusion_types.Conditional -> "CONDITIONAL"
  | Fusion_types.Judge_of_judges -> "JUDGE_OF_JUDGES"
  | Fusion_types.Staged_judge_of_judges -> "STAGED_JUDGE_OF_JUDGES"

type run_status_enum =
  | Frs_running
  | Frs_completed
  | Frs_failed
[@@deriving enumerate]

let run_status_name = function
  | Frs_running -> "RUNNING"
  | Frs_completed -> "COMPLETED"
  | Frs_failed -> "FAILED"

let run_status_of_registry = function
  | Fusion_run_registry.Running -> Frs_running
  | Fusion_run_registry.Completed
      (Fusion_run_registry.Succeeded
      | Fusion_run_registry.Succeeded_with_summary _) ->
      Frs_completed
  | Fusion_run_registry.Completed (Fusion_run_registry.Failed _) -> Frs_failed

type run_stage_enum =
  | Frst_accepted
  | Frst_panel
  | Frst_judge
  | Frst_computed
  | Frst_recording_evidence
  | Frst_completed
  | Frst_failed
[@@deriving enumerate]

let run_stage_name = function
  | Frst_accepted -> "ACCEPTED"
  | Frst_panel -> "PANEL"
  | Frst_judge -> "JUDGE"
  | Frst_computed -> "COMPUTED"
  | Frst_recording_evidence -> "RECORDING_EVIDENCE"
  | Frst_completed -> "COMPLETED"
  | Frst_failed -> "FAILED"

let run_stage_of_progress = function
  | Fusion_run_registry.Progress_accepted -> Frst_accepted
  | Fusion_run_registry.Progress_panel_running _ -> Frst_panel
  | Fusion_run_registry.Progress_judge_running _ -> Frst_judge
  | Fusion_run_registry.Progress_computed _ -> Frst_computed
  | Fusion_run_registry.Progress_recording_evidence _ -> Frst_recording_evidence

type progress_view =
  { pv_panel_expected : int option
  ; pv_panel_answered : int option
  ; pv_panel_failed : int option
  }

let progress_view_of_progress = function
  | Fusion_run_registry.Progress_accepted ->
      { pv_panel_expected = None
      ; pv_panel_answered = None
      ; pv_panel_failed = None
      }
  | Fusion_run_registry.Progress_panel_running { expected } ->
      { pv_panel_expected = Some expected
      ; pv_panel_answered = None
      ; pv_panel_failed = None
      }
  | Fusion_run_registry.Progress_judge_running { expected; answered; failed }
  | Fusion_run_registry.Progress_computed { expected; answered; failed }
  | Fusion_run_registry.Progress_recording_evidence
      { expected; answered; failed } ->
      { pv_panel_expected = Some expected
      ; pv_panel_answered = Some answered
      ; pv_panel_failed = Some failed
      }

let stage_and_progress_of_run (run : Fusion_run_registry.run) =
  match run.status, run.progress with
  | Fusion_run_registry.Running, Some progress ->
      (run_stage_of_progress progress, Some (progress_view_of_progress progress))
  | Fusion_run_registry.Running, None ->
      ( Frst_accepted
      , Some
          { pv_panel_expected = None
          ; pv_panel_answered = None
          ; pv_panel_failed = None
          } )
  | ( Fusion_run_registry.Completed
        (Fusion_run_registry.Succeeded
        | Fusion_run_registry.Succeeded_with_summary _)
    , None ) ->
      (Frst_completed, None)
  | Fusion_run_registry.Completed (Fusion_run_registry.Failed _), None ->
      (Frst_failed, None)
  | Fusion_run_registry.Completed _, Some _ -> (Frst_completed, None)

type replay_status_enum =
  | Frrs_not_replayed
  | Frrs_absent
  | Frrs_complete
  | Frrs_incomplete
[@@deriving enumerate]

let replay_status_name = function
  | Frrs_not_replayed -> "NOT_REPLAYED"
  | Frrs_absent -> "ABSENT"
  | Frrs_complete -> "COMPLETE"
  | Frrs_incomplete -> "INCOMPLETE"

type replay_view =
  { rv_status : replay_status_enum
  ; rv_lines_read : int option
  ; rv_malformed_lines : int option
  ; rv_dropped_running : int option
  }

let replay_view_of_status = function
  | Run_registry_core.Not_replayed ->
      { rv_status = Frrs_not_replayed
      ; rv_lines_read = None
      ; rv_malformed_lines = None
      ; rv_dropped_running = None
      }
  | Run_registry_core.Log_absent ->
      { rv_status = Frrs_absent
      ; rv_lines_read = None
      ; rv_malformed_lines = None
      ; rv_dropped_running = None
      }
  | Run_registry_core.Replayed report ->
      { rv_status = (if report.reached_end then Frrs_complete else Frrs_incomplete)
      ; rv_lines_read = Some report.lines_read
      ; rv_malformed_lines = Some report.malformed_lines
      ; rv_dropped_running = Some report.dropped_running
      }

type evidence_status_enum =
  | Fres_recorded
  | Fres_pending
  | Fres_absent
[@@deriving enumerate]

let evidence_status_name = function
  | Fres_recorded -> "RECORDED"
  | Fres_pending -> "PENDING"
  | Fres_absent -> "ABSENT"

let evidence_status_of_projection = function
  | Projection.Recorded -> Fres_recorded
  | Projection.Pending -> Fres_pending
  | Projection.Absent -> Fres_absent

type post_kind_enum =
  | Fepk_human
  | Fepk_automation
  | Fepk_system
[@@deriving enumerate]

let post_kind_name = function
  | Fepk_human -> "HUMAN"
  | Fepk_automation -> "AUTOMATION"
  | Fepk_system -> "SYSTEM"

let post_kind_of_board = function
  | Board.Human_post -> Fepk_human
  | Board.Automation_post -> Fepk_automation
  | Board.System_post -> Fepk_system

type post_visibility_enum =
  | Fepv_public
  | Fepv_unlisted
  | Fepv_internal
  | Fepv_direct
[@@deriving enumerate]

let post_visibility_name = function
  | Fepv_public -> "PUBLIC"
  | Fepv_unlisted -> "UNLISTED"
  | Fepv_internal -> "INTERNAL"
  | Fepv_direct -> "DIRECT"

let post_visibility_of_board = function
  | Board.Public -> Fepv_public
  | Board.Unlisted -> Fepv_unlisted
  | Board.Internal -> Fepv_internal
  | Board.Direct -> Fepv_direct

type audience_kind_enum =
  | Feak_targets
  | Feak_broadcast
  | Feak_thread_participants
  | Feak_discoverable
[@@deriving enumerate]

let audience_kind_name = function
  | Feak_targets -> "TARGETS"
  | Feak_broadcast -> "BROADCAST"
  | Feak_thread_participants -> "THREAD_PARTICIPANTS"
  | Feak_discoverable -> "DISCOVERABLE"

type audience_view =
  { av_kind : audience_kind_enum
  ; av_targets : string list
  }

let audience_view_of_board = function
  | Board.Targets ids ->
      { av_kind = Feak_targets
      ; av_targets = List.map Board.Agent_id.to_string ids
      }
  | Board.Broadcast -> { av_kind = Feak_broadcast; av_targets = [] }
  | Board.Thread_participants ->
      { av_kind = Feak_thread_participants; av_targets = [] }
  | Board.Discoverable -> { av_kind = Feak_discoverable; av_targets = [] }

type snapshot_view =
  { sv_generated_at : string
  ; sv_replay : replay_view
  ; sv_historical_evidence : Projection.historical_reference list
  ; sv_runs : Fusion_run_registry.run list
  }

type detail_found_view =
  { df_generated_at : string
  ; df_detail : Projection.detail
  }

type detail_not_found_view =
  { dnf_run_id : string
  ; dnf_message : string
  ; dnf_historical_evidence : Projection.historical_reference option
  }

type detail_outcome =
  | Detail_found of detail_found_view
  | Detail_not_found of detail_not_found_view
  | Detail_invalid_id of string

(* ------------------------------------------------------------------------- *)
(* Read execution                                                            *)
(* ------------------------------------------------------------------------- *)

let read_snapshot (auth : authorized) : snapshot_view =
  let snap = capture_registry_snapshot auth.request in
  let origin_snap =
    capture_origin_posts_snapshot auth.request ~reader:auth.reader
  in
  let readable =
    Projection.readable_runs ~reads_keeper:auth.reads_keeper snap.all_runs
  in
  let historical_evidence =
    Projection.historical_evidence_from_posts ~runs:snap.all_runs
      ~posts:origin_snap.posts
  in
  { sv_generated_at = snap.generated_at
  ; sv_replay = replay_view_of_status snap.replay
  ; sv_historical_evidence = historical_evidence
  ; sv_runs = readable
  }

let read_detail (auth : authorized) ~(run_id : string) : detail_outcome =
  if String.equal (String.trim run_id) "" then
    Detail_invalid_id "run_id is required"
  else
    let snap = capture_registry_snapshot auth.request in
    let find_run ~run_id = Hashtbl.find_opt snap.runs_by_id run_id in
    let find_post ~run_id =
      let origin_snap =
        capture_origin_posts_snapshot auth.request ~reader:auth.reader
      in
      Hashtbl.find_opt origin_snap.by_run_id run_id
    in
    match
      Projection.lookup_run ~reads_keeper:auth.reads_keeper ~find_run ~find_post
        ~run_id
    with
    | Projection.Found detail ->
        Detail_found { df_generated_at = snap.generated_at; df_detail = detail }
    | Projection.Run_absent ->
        let historical_evidence =
          Projection.find_historical_reference ~find_post ~run_id
        in
        Detail_not_found
          { dnf_run_id = run_id
          ; dnf_message = "no retained fusion run named " ^ run_id
          ; dnf_historical_evidence = historical_evidence
          }
    | Projection.Run_hidden ->
        (* RFC keeper-events-reach-their-readers D6: answer identically to an
           absent run without consulting or exposing a Board reference. *)
        Detail_not_found
          { dnf_run_id = run_id
          ; dnf_message = "no retained fusion run named " ^ run_id
          ; dnf_historical_evidence = None
          }

(* ------------------------------------------------------------------------- *)
(* GraphQL schema builders                                                   *)
(* ------------------------------------------------------------------------- *)

let make_fields (type ctx)
    ~(authorize :
       ctx ->
       parent:string ->
       field:string ->
       (authorized, Gql_field_error.t) result) :
    (ctx, unit) Schema.field list =
  let topology_typ =
    Schema.enum "FusionRunTopology"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (topology_name v) ~value:v)
           Fusion_types.all_fusion_topologies)
  in
  let status_typ =
    Schema.enum "FusionRunStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (run_status_name v) ~value:v)
           all_of_run_status_enum)
  in
  let stage_typ =
    Schema.enum "FusionRunStage"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (run_stage_name v) ~value:v)
           all_of_run_stage_enum)
  in
  let replay_status_typ =
    Schema.enum "FusionRunReplayStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (replay_status_name v) ~value:v)
           all_of_replay_status_enum)
  in
  let evidence_status_typ =
    Schema.enum "FusionRunEvidenceStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (evidence_status_name v) ~value:v)
           all_of_evidence_status_enum)
  in
  let evidence_post_kind_typ =
    Schema.enum "FusionRunEvidencePostKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (post_kind_name v) ~value:v)
           all_of_post_kind_enum)
  in
  let evidence_visibility_typ =
    Schema.enum "FusionRunEvidenceVisibility"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (post_visibility_name v) ~value:v)
           all_of_post_visibility_enum)
  in
  let evidence_audience_kind_typ =
    Schema.enum "FusionRunEvidenceAudienceKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (audience_kind_name v) ~value:v)
           all_of_audience_kind_enum)
  in
  let roster_typ =
    Schema.obj "FusionRunRoster"
      ~fields:
        [ Schema.field "judgeRoute"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_types.roster) -> r.judge_route)
        ; Schema.field "panelRoutes"
            ~typ:(Schema.list (Schema.non_null Schema.string))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_types.roster) -> r.panel_routes)
        ]
  in
  let progress_typ =
    Schema.obj "FusionRunProgress"
      ~fields:
        [ Schema.field "panelExpected"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (p : progress_view) -> p.pv_panel_expected)
        ; Schema.field "panelAnswered"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (p : progress_view) -> p.pv_panel_answered)
        ; Schema.field "panelFailed"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (p : progress_view) -> p.pv_panel_failed)
        ]
  in
  let run_typ =
    Schema.obj "FusionRun"
      ~fields:
        [ Schema.field "runId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) -> r.run_id)
        ; Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) -> r.keeper)
        ; Schema.field "preset"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) -> r.preset)
        ; Schema.field "roster"
            ~typ:(Schema.non_null roster_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) -> r.roster)
        ; Schema.field "topology"
            ~typ:(Schema.non_null topology_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) -> r.topology)
        ; Schema.field "startedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) -> r.started_at)
        ; Schema.field "finishedAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) -> r.finished_at)
        ; Schema.field "status"
            ~typ:(Schema.non_null status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) ->
              run_status_of_registry r.status)
        ; Schema.field "stage"
            ~typ:(Schema.non_null stage_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) ->
              fst (stage_and_progress_of_run r))
        ; Schema.field "progress"
            ~typ:progress_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) ->
              snd (stage_and_progress_of_run r))
        ; Schema.field "decision"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) ->
              match r.status with
              | Fusion_run_registry.Completed
                  (Fusion_run_registry.Succeeded_with_summary { decision; _ }) ->
                  Some (Fusion_run_registry.decision_preview_to_string decision)
              | Fusion_run_registry.Running
              | Fusion_run_registry.Completed Fusion_run_registry.Succeeded
              | Fusion_run_registry.Completed (Fusion_run_registry.Failed _) ->
                  None)
        ; Schema.field "summary"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) ->
              match r.status with
              | Fusion_run_registry.Completed
                  (Fusion_run_registry.Succeeded_with_summary { summary; _ }) ->
                  Some summary
              | Fusion_run_registry.Running
              | Fusion_run_registry.Completed Fusion_run_registry.Succeeded
              | Fusion_run_registry.Completed (Fusion_run_registry.Failed _) ->
                  None)
        ; Schema.field "error"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) ->
              match r.status with
              | Fusion_run_registry.Completed
                  (Fusion_run_registry.Failed { reason; _ }) ->
                  Some reason
              | Fusion_run_registry.Running
              | Fusion_run_registry.Completed Fusion_run_registry.Succeeded
              | Fusion_run_registry.Completed
                  (Fusion_run_registry.Succeeded_with_summary _) ->
                  None)
        ; Schema.field "failureCode"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Fusion_run_registry.run) ->
              match r.status with
              | Fusion_run_registry.Completed
                  (Fusion_run_registry.Failed { code; _ }) ->
                  Some code
              | Fusion_run_registry.Running
              | Fusion_run_registry.Completed Fusion_run_registry.Succeeded
              | Fusion_run_registry.Completed
                  (Fusion_run_registry.Succeeded_with_summary _) ->
                  None)
        ]
  in
  let replay_typ =
    Schema.obj "FusionRunReplay"
      ~fields:
        [ Schema.field "status"
            ~typ:(Schema.non_null replay_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : replay_view) -> r.rv_status)
        ; Schema.field "linesRead"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (r : replay_view) -> r.rv_lines_read)
        ; Schema.field "malformedLines"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (r : replay_view) -> r.rv_malformed_lines)
        ; Schema.field "droppedRunning"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (r : replay_view) -> r.rv_dropped_running)
        ]
  in
  let historical_evidence_typ =
    Schema.obj "FusionRunHistoricalEvidence"
      ~fields:
        [ Schema.field "runId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Projection.historical_reference) -> h.run_id)
        ; Schema.field "postId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Projection.historical_reference) -> h.post_id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Projection.historical_reference) -> h.title)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Projection.historical_reference) ->
              h.created_at)
        ]
  in
  let snapshot_typ =
    Schema.obj "FusionRunsSnapshot"
      ~fields:
        [ Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.sv_generated_at)
        ; Schema.field "replay"
            ~typ:(Schema.non_null replay_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.sv_replay)
        ; Schema.field "historicalEvidence"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null historical_evidence_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.sv_historical_evidence)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> List.length s.sv_runs)
        ; Schema.field "runs"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null run_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot_view) -> s.sv_runs)
        ]
  in
  let evidence_audience_typ =
    Schema.obj "FusionRunEvidenceAudience"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null evidence_audience_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (a : audience_view) -> a.av_kind)
        ; Schema.field "targets"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : audience_view) -> a.av_targets)
        ]
  in
  let evidence_post_origin_typ =
    Schema.obj "FusionRunEvidencePostOrigin"
      ~fields:
        [ Schema.field "turnRef"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (o : Board.post_origin) ->
              Option.map Ids.Turn_ref.to_string o.turn_ref)
        ; Schema.field "source"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (o : Board.post_origin) -> o.source)
        ; Schema.field "fusionRunId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (o : Board.post_origin) -> o.fusion_run_id)
        ; Schema.field "fusionProducer"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (o : Board.post_origin) ->
              Option.map Board.Agent_id.to_string o.fusion_producer)
        ]
  in
  let evidence_post_close_state_typ =
    Schema.obj "FusionRunEvidencePostCloseState"
      ~fields:
        [ Schema.field "closedBy"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Board.post_close_state) ->
              Board.Agent_id.to_string c.closed_by)
        ; Schema.field "closedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Board.post_close_state) -> c.closed_at)
        ; Schema.field "successorId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Board.post_close_state) ->
              Option.map Board.Post_id.to_string c.successor_id)
        ; Schema.field "summary"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Board.post_close_state) -> c.summary)
        ]
  in
  let evidence_post_typ =
    Schema.obj "FusionRunEvidencePost"
      ~fields:
        [ Schema.field "postId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> Board.Post_id.to_string p.id)
        ; Schema.field "author"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> Board.Agent_id.to_string p.author)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.title)
        ; Schema.field "body"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.body)
        ; Schema.field "postKind"
            ~typ:(Schema.non_null evidence_post_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> post_kind_of_board p.post_kind)
        ; Schema.field "visibility"
            ~typ:(Schema.non_null evidence_visibility_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) ->
              post_visibility_of_board p.visibility)
        ; Schema.field "audience"
            ~typ:evidence_audience_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) ->
              Option.map audience_view_of_board p.audience)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.created_at)
        ; Schema.field "contentUpdatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.content_updated_at)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.updated_at)
        ; Schema.field "expiresAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.expires_at)
        ; Schema.field "votesUp"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.votes_up)
        ; Schema.field "votesDown"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.votes_down)
        ; Schema.field "replyCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.reply_count)
        ; Schema.field "pinned"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.pinned)
        ; Schema.field "hearth"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.hearth)
        ; Schema.field "threadId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.thread_id)
        ; Schema.field "classificationReason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) ->
              Board.post_classification_reason p)
        ; Schema.field "attachmentIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.attachment_ids)
        ; Schema.field "origin"
            ~typ:evidence_post_origin_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.origin)
        ; Schema.field "closed"
            ~typ:evidence_post_close_state_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) -> p.closed)
        ; Schema.field "metaJson"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.post) ->
              Option.map Yojson.Safe.to_string p.meta_json)
        ]
  in
  let evidence_typ =
    Schema.obj "FusionRunEvidence"
      ~fields:
        [ Schema.field "status"
            ~typ:(Schema.non_null evidence_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : Projection.evidence) ->
              evidence_status_of_projection e.status)
        ; Schema.field "post"
            ~typ:evidence_post_typ
            ~args:Arg.[]
            ~resolve:(fun _ (e : Projection.evidence) -> e.post)
        ]
  in
  let detail_found_typ =
    Schema.obj "FusionRunDetailFound"
      ~fields:
        [ Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_found_view) -> d.df_generated_at)
        ; Schema.field "run"
            ~typ:(Schema.non_null run_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_found_view) -> d.df_detail.run)
        ; Schema.field "evidence"
            ~typ:(Schema.non_null evidence_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_found_view) -> d.df_detail.evidence)
        ]
  in
  let detail_not_found_typ =
    Schema.obj "FusionRunDetailNotFound"
      ~fields:
        [ Schema.field "runId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_not_found_view) -> d.dnf_run_id)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_not_found_view) -> d.dnf_message)
        ; Schema.field "historicalEvidence"
            ~typ:historical_evidence_typ
            ~args:Arg.[]
            ~resolve:(fun _ (d : detail_not_found_view) ->
              d.dnf_historical_evidence)
        ]
  in
  let detail_invalid_id_typ =
    Schema.obj "FusionRunDetailInvalidId"
      ~fields:
        [ Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (msg : string) -> msg)
        ]
  in
  let detail_result_typ :
      (ctx, [ `FusionRunDetailResult ]) Schema.abstract_typ =
    Schema.union "FusionRunDetailResult"
  in
  let detail_as_found = Schema.add_type detail_result_typ detail_found_typ in
  let detail_as_not_found =
    Schema.add_type detail_result_typ detail_not_found_typ
  in
  let detail_as_invalid_id =
    Schema.add_type detail_result_typ detail_invalid_id_typ
  in
  [ Schema.io_field "fusionRuns"
      ~typ:(Schema.non_null snapshot_typ)
      ~args:Arg.[]
      ~resolve:(fun info () ->
        let* auth = authorize info.ctx ~parent:"Query" ~field:"fusionRuns" in
        let snap =
          Domain_pool_ref.submit_io_or_inline ~name:"Graphql_fusion_runs.fusionRuns"
            (fun () -> read_snapshot auth)
        in
        Ok snap)
  ; Schema.io_field "fusionRun"
      ~typ:(Schema.non_null detail_result_typ)
      ~args:Arg.[ Arg.arg "runId" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () run_id ->
        let* auth = authorize info.ctx ~parent:"Query" ~field:"fusionRun" in
        if String.equal (String.trim run_id) "" then
          Ok (detail_as_invalid_id "run_id is required")
        else
          let outcome =
            Domain_pool_ref.submit_io_or_inline ~name:"Graphql_fusion_runs.fusionRun"
              (fun () -> read_detail auth ~run_id)
          in
          match outcome with
          | Detail_found view -> Ok (detail_as_found view)
          | Detail_not_found view -> Ok (detail_as_not_found view)
          | Detail_invalid_id msg -> Ok (detail_as_invalid_id msg))
  ]
