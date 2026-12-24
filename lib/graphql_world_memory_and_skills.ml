module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

type authorized =
  { config : Workspace.config
  ; reads_keeper : (string -> bool) option
  }

type 'ctx fields =
  { verification_requests_field : ('ctx, unit) Schema.field
  ; skills_field : ('ctx, unit) Schema.field
  ; world_memory_field : ('ctx, unit) Schema.field
  }

let make_fields (type ctx)
    ~(authorize :
       ctx ->
       parent:string ->
       field:string ->
       (authorized, Gql_field_error.t) result)
  : ctx fields =
  let module M : sig
    val verification_requests_field : (ctx, unit) Schema.field
    val skills_field : (ctx, unit) Schema.field
    val world_memory_field : (ctx, unit) Schema.field
  end = struct
    (* ------------------------------------------------------------------------- *)
    (* Verification requests                                                      *)
    (* ------------------------------------------------------------------------- *)

    (* The two questions the request store answers: what waits on an operator, and
       what was ever submitted. *)
    let verification_requests_view_name = function
      | Verification_requests_page.Ask_awaiting -> "AWAITING"
      | Verification_requests_page.Ask_all -> "ALL"

    let verification_requests_view_arg_typ =
      Arg.enum "VerificationRequestsView"
        ~values:
          (List.map
             (fun v ->
               Schema.enum_value (verification_requests_view_name v) ~value:v)
             Verification_requests_page.all_of_requested_view)

    let verification_review_state_name = function
      | Verification_requests_page.Review_unobserved -> "UNOBSERVED"
      | Verification_requests_page.Review_running -> "RUNNING"
      | Verification_requests_page.Review_approved -> "APPROVED"
      | Verification_requests_page.Review_rejected -> "REJECTED"
      | Verification_requests_page.Review_unavailable -> "UNAVAILABLE"
      | Verification_requests_page.Review_not_reviewed -> "NOT_REVIEWED"
      | Verification_requests_page.Review_commit_failed -> "COMMIT_FAILED"
      | Verification_requests_page.Review_execution_pending -> "EXECUTION_PENDING"
      | Verification_requests_page.Review_execution_repair_required ->
          "EXECUTION_REPAIR_REQUIRED"
      | Verification_requests_page.Review_failed -> "FAILED"
      | Verification_requests_page.Review_cancelled -> "CANCELLED"
      | Verification_requests_page.Review_superseded -> "SUPERSEDED"

    let verification_review_state_typ =
      Schema.enum "VerificationReviewState"
        ~values:
          (List.map
             (fun v ->
               Schema.enum_value (verification_review_state_name v) ~value:v)
             Verification_requests_page.all_of_review_state)

    let verification_review_typ =
      Schema.obj "VerificationReview"
        ~fields:
          [ Schema.field "state"
              ~typ:(Schema.non_null verification_review_state_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (r : Verification_requests_page.review) -> r.state)
          ; Schema.field "detail"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (r : Verification_requests_page.review) -> r.detail)
          ; Schema.field "actor"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (r : Verification_requests_page.review) -> r.actor)
          ]

    let verification_request_typ =
      Schema.obj "VerificationRequest"
        ~fields:
          [ Schema.field "requestId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) ->
                o.request.request_id)
          ; Schema.field "taskId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) ->
                o.request.task_id)
          ; Schema.field "taskTitle"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) ->
                o.request.task_title)
          ; Schema.field "createdAt"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) ->
                (* The scan kept only requests whose time this can show. *)
                Masc_domain.iso8601_of_unix_seconds o.request.created_at)
          ; Schema.field "submittedBy"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) ->
                o.request.submitted_by)
          ; Schema.field "completionContract"
              ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) ->
                o.request.completion_contract)
          ; Schema.field "requiredArtifacts"
              ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) ->
                o.request.required_artifacts)
          ; Schema.field "submittedEvidence"
              ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) ->
                o.request.submitted_evidence)
          ; Schema.field "requiredArtifactsError"
              ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) ->
                o.request.required_artifacts_error)
          ; Schema.field "submittedEvidenceError"
              ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) ->
                o.request.submitted_evidence_error)
          ; Schema.field "evidenceProjectionError"
              ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) ->
                o.request.evidence_projection_error)
          ; Schema.field "review"
              ~typ:(Schema.non_null verification_review_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (o : Verification_requests_page.observed) -> o.review)
          ]

    let verification_requests_typ =
      Schema.obj "VerificationRequestsResult"
        ~fields:
          [ Schema.field "total"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (p : Verification_requests_page.page) -> p.total)
          ; Schema.field "truncated"
              ~typ:(Schema.non_null Schema.bool)
              ~args:Arg.[]
              ~resolve:(fun _ (p : Verification_requests_page.page) -> p.truncated)
          ; Schema.field "requests"
              ~typ:
                (Schema.non_null
                   (Schema.list (Schema.non_null verification_request_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ (p : Verification_requests_page.page) -> p.requests)
          ; Schema.field "backlogError"
              ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun _ (p : Verification_requests_page.page) ->
                Option.bind p.awaiting (fun a -> a.backlog_error))
          ; Schema.field "backlogRecovery"
              ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun _ (p : Verification_requests_page.page) ->
                Option.bind p.awaiting (fun a -> a.backlog_recovery))
          ; Schema.field "awaitingUnresolvedTotal"
              ~typ:Schema.int
              ~args:Arg.[]
              ~resolve:(fun _ (p : Verification_requests_page.page) ->
                Option.map
                  (fun (a : Verification_requests_page.awaiting_report) ->
                    List.length a.unresolved)
                  p.awaiting)
          ; Schema.field "unreadableTotal"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (p : Verification_requests_page.page) ->
                List.length p.unreadable)
          ]

    (* ------------------------------------------------------------------------- *)
    (* World Memory, read from World_memory_view. Only what a screen draws: the shared active claims,    *)
    (* their edges and contradictions, the digest, and each Librarian writer.    *)
    (* ------------------------------------------------------------------------- *)

    type world_memory_state =
      | World_memory_missing
      | World_memory_available
    [@@deriving enumerate]

    let world_memory_state_name = function
      | World_memory_missing -> "MISSING"
      | World_memory_available -> "AVAILABLE"

    let world_memory_state_typ =
      Schema.enum "WorldMemoryState"
        ~values:
          (List.map
             (fun v -> Schema.enum_value (world_memory_state_name v) ~value:v)
             all_of_world_memory_state)

    type world_memory_stage =
      | World_memory_stage_working
      | World_memory_stage_consolidated
      | World_memory_stage_canonical
      | World_memory_stage_superseded
      | World_memory_stage_molted
    [@@deriving enumerate]

    let world_memory_stage = function
      | World_memory_types.Working -> World_memory_stage_working
      | World_memory_types.Consolidated -> World_memory_stage_consolidated
      | World_memory_types.Canonical -> World_memory_stage_canonical
      | World_memory_types.Superseded -> World_memory_stage_superseded
      | World_memory_types.Molted -> World_memory_stage_molted

    let world_memory_stage_name = function
      | World_memory_stage_working -> "WORKING"
      | World_memory_stage_consolidated -> "CONSOLIDATED"
      | World_memory_stage_canonical -> "CANONICAL"
      | World_memory_stage_superseded -> "SUPERSEDED"
      | World_memory_stage_molted -> "MOLTED"

    let world_memory_stage_typ =
      Schema.enum "WorldMemoryStage"
        ~values:
          (List.map
             (fun v -> Schema.enum_value (world_memory_stage_name v) ~value:v)
             all_of_world_memory_stage)

    type world_memory_edge_kind =
      | World_memory_edge_supersedes
      | World_memory_edge_refines
      | World_memory_edge_contradicts
    [@@deriving enumerate]

    let world_memory_edge_kind = function
      | World_memory_types.Supersedes -> World_memory_edge_supersedes
      | World_memory_types.Refines -> World_memory_edge_refines
      | World_memory_types.Contradicts -> World_memory_edge_contradicts

    let world_memory_edge_kind_name = function
      | World_memory_edge_supersedes -> "SUPERSEDES"
      | World_memory_edge_refines -> "REFINES"
      | World_memory_edge_contradicts -> "CONTRADICTS"

    let world_memory_edge_kind_typ =
      Schema.enum "WorldMemoryEdgeKind"
        ~values:
          (List.map
             (fun v -> Schema.enum_value (world_memory_edge_kind_name v) ~value:v)
             all_of_world_memory_edge_kind)

    type world_memory_writer_state =
      | World_memory_writer_booting
      | World_memory_writer_retired
      | World_memory_writer_idle
      | World_memory_writer_asking
      | World_memory_writer_resting
      | World_memory_writer_refused_at_bottom
      | World_memory_writer_stopped
    [@@deriving enumerate]

    let world_memory_writer_state_name = function
      | World_memory_writer_booting -> "BOOTING"
      | World_memory_writer_retired -> "RETIRED"
      | World_memory_writer_idle -> "IDLE"
      | World_memory_writer_asking -> "ASKING"
      | World_memory_writer_resting -> "RESTING"
      | World_memory_writer_refused_at_bottom -> "REFUSED_AT_BOTTOM"
      | World_memory_writer_stopped -> "STOPPED"

    let world_memory_writer_state_typ =
      Schema.enum "WorldMemoryWriterState"
        ~values:
          (List.map
             (fun v -> Schema.enum_value (world_memory_writer_state_name v) ~value:v)
             all_of_world_memory_writer_state)

    (* The state and, for a stopped store, why it stopped. *)
    let world_memory_writer_state : Keeper_memory_writer_health.state ->
        world_memory_writer_state * string option = function
      | Keeper_memory_writer_health.State_booting -> World_memory_writer_booting, None
      | State_retired -> World_memory_writer_retired, None
      | State_idle -> World_memory_writer_idle, None
      | State_asking -> World_memory_writer_asking, None
      | State_resting -> World_memory_writer_resting, None
      | State_refused_at_bottom -> World_memory_writer_refused_at_bottom, None
      | State_stopped reason -> World_memory_writer_stopped, Some reason

    type world_memory_act =
      | World_memory_act_resume
      | World_memory_act_adopt
      | World_memory_act_restart_reading
      | World_memory_act_skip_item
      | World_memory_act_skip_line
    [@@deriving enumerate]

    let world_memory_act = function
      | Keeper_memory_writer_health.Act_resume -> World_memory_act_resume
      | Act_adopt -> World_memory_act_adopt
      | Act_restart_reading -> World_memory_act_restart_reading
      | Act_skip_item -> World_memory_act_skip_item
      | Act_skip_line -> World_memory_act_skip_line

    let world_memory_act_name = function
      | World_memory_act_resume -> "RESUME"
      | World_memory_act_adopt -> "ADOPT"
      | World_memory_act_restart_reading -> "RESTART_READING"
      | World_memory_act_skip_item -> "SKIP_ITEM"
      | World_memory_act_skip_line -> "SKIP_LINE"

    let world_memory_act_typ =
      Schema.enum "WorldMemoryAct"
        ~values:
          (List.map
             (fun v -> Schema.enum_value (world_memory_act_name v) ~value:v)
             all_of_world_memory_act)

    type world_memory_snapshot_kind =
      | World_memory_snapshot_present
      | World_memory_snapshot_absent
      | World_memory_snapshot_not_a_snapshot_file
      | World_memory_snapshot_not_read
    [@@deriving enumerate]

    let world_memory_snapshot_kind = function
      | Keeper_memory_writer_health.Snapshot_present _ -> World_memory_snapshot_present
      | Snapshot_fault Librarian_snapshot_fault.Absent -> World_memory_snapshot_absent
      | Snapshot_fault Not_a_snapshot_file -> World_memory_snapshot_not_a_snapshot_file
      | Snapshot_fault Not_read -> World_memory_snapshot_not_read

    let world_memory_snapshot_kind_name = function
      | World_memory_snapshot_present -> "PRESENT"
      | World_memory_snapshot_absent -> "ABSENT"
      | World_memory_snapshot_not_a_snapshot_file -> "NOT_A_SNAPSHOT_FILE"
      | World_memory_snapshot_not_read -> "NOT_READ"

    let world_memory_snapshot_kind_typ =
      Schema.enum "WorldMemorySnapshotKind"
        ~values:
          (List.map
             (fun v ->
                Schema.enum_value (world_memory_snapshot_kind_name v) ~value:v)
             all_of_world_memory_snapshot_kind)

    let world_memory_snapshot_file_typ =
      Schema.obj "WorldMemorySnapshotFile"
        ~fields:
          [ Schema.field "kind"
              ~typ:(Schema.non_null world_memory_snapshot_kind_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (f : Keeper_memory_writer_health.snapshot_file) ->
                world_memory_snapshot_kind f)
          ; Schema.field "sha"
              ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun _ (f : Keeper_memory_writer_health.snapshot_file) ->
                match f with
                | Snapshot_present { sha; bytes = _ } -> Some sha
                | Snapshot_fault _ -> None)
          ; Schema.field "bytes"
              ~typ:Schema.int
              ~args:Arg.[]
              ~resolve:(fun _ (f : Keeper_memory_writer_health.snapshot_file) ->
                match f with
                | Snapshot_present { sha = _; bytes } -> Some bytes
                | Snapshot_fault _ -> None)
          ]

    let world_memory_writer_typ =
      Schema.obj "WorldMemoryWriter"
        ~fields:
          [ Schema.field "keeper"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ ((keeper, _) : string * Keeper_memory_writer_health.row) ->
                keeper)
          ; Schema.field "state"
              ~typ:(Schema.non_null world_memory_writer_state_typ)
              ~args:Arg.[]
              ~resolve:(fun _ ((_, row) : string * Keeper_memory_writer_health.row) ->
                fst (world_memory_writer_state row.state))
          ; Schema.field "stopReason"
              ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun _ ((_, row) : string * Keeper_memory_writer_health.row) ->
                snd (world_memory_writer_state row.state))
          ; Schema.field "availableActs"
              ~typ:
                (Schema.non_null
                   (Schema.list (Schema.non_null world_memory_act_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ ((_, row) : string * Keeper_memory_writer_health.row) ->
                List.map world_memory_act row.available_acts)
          ; Schema.field "snapshotFile"
              ~typ:world_memory_snapshot_file_typ
              ~args:Arg.[]
              ~resolve:(fun _ ((_, row) : string * Keeper_memory_writer_health.row) ->
                row.snapshot_file)
          ]

    type world_memory_writers =
      { wm_error_count : int
      ; wm_warn_count : int
      ; wm_keepers : (string * Keeper_memory_writer_health.row) list
      }

    let world_memory_writers_typ =
      Schema.obj "WorldMemoryWriters"
        ~fields:
          [ Schema.field "errorCount"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (w : world_memory_writers) -> w.wm_error_count)
          ; Schema.field "warnCount"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (w : world_memory_writers) -> w.wm_warn_count)
          ; Schema.field "keepers"
              ~typ:
                (Schema.non_null
                   (Schema.list (Schema.non_null world_memory_writer_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ (w : world_memory_writers) -> w.wm_keepers)
          ]

    let world_memory_proposal_typ =
      Schema.obj "WorldMemoryProposal"
        ~fields:
          [ Schema.field "keeperId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (p : World_memory_types.proposal) -> p.keeper_id)
          ; Schema.field "sourceFactIds"
              ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
              ~args:Arg.[]
              ~resolve:(fun _ (p : World_memory_types.proposal) ->
                p.source_fact_ids)
          ]

    let world_memory_claim_typ =
      Schema.obj "WorldMemoryClaim"
        ~fields:
          [ Schema.field "claimId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.fact_id)
          ; Schema.field "claim"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.claim)
          ; Schema.field "stage"
              ~typ:(Schema.non_null world_memory_stage_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) ->
                world_memory_stage f.lifecycle)
          ; Schema.field "supportingKeepers"
              ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) ->
                World_memory_view.supporting_keepers f)
          ; Schema.field "supportCount"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) ->
                World_memory_view.support_count f)
          ; Schema.field "category"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) ->
                Keeper_memory_os_types.category_to_string f.category)
          ; Schema.field "scope"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) ->
                World_memory_types.scope_to_string f.scope)
          ; Schema.field "facets"
              ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.facets)
          ; Schema.field "revision"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.revision)
          ; Schema.field "createdSeq"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.created_seq)
          ; Schema.field "updatedSeq"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) -> f.updated_seq)
          ; Schema.field "proposals"
              ~typ:
                (Schema.non_null
                   (Schema.list (Schema.non_null world_memory_proposal_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ (f : World_memory_types.world_fact) ->
                let scrubbed =
                  World_memory_types.scrub_fact ~reader:Workspace_reader f
                in
                World_memory_types.proposals_of_provenance scrubbed.provenance)
          ]

    let world_memory_edge_typ =
      Schema.obj "WorldMemoryEdge"
        ~fields:
          [ Schema.field "fromFactId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (e : World_memory_types.world_edge) -> e.from_fact_id)
          ; Schema.field "toFactId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (e : World_memory_types.world_edge) -> e.to_fact_id)
          ; Schema.field "kind"
              ~typ:(Schema.non_null world_memory_edge_kind_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (e : World_memory_types.world_edge) ->
                world_memory_edge_kind e.kind)
          ; Schema.field "reason"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (e : World_memory_types.world_edge) -> e.reason)
          ; Schema.field "createdSeq"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (e : World_memory_types.world_edge) -> e.created_seq)
          ]

    let world_memory_conflict_typ =
      Schema.obj "WorldMemoryConflict"
        ~fields:
          [ Schema.field "fromFactId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (c : World_memory_view.conflict) -> c.from_fact_id)
          ; Schema.field "toFactId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (c : World_memory_view.conflict) -> c.to_fact_id)
          ; Schema.field "reason"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (c : World_memory_view.conflict) -> c.reason)
          ; Schema.field "members"
              ~typ:
                (Schema.non_null
                   (Schema.list (Schema.non_null world_memory_claim_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ (c : World_memory_view.conflict) -> c.members)
          ]

    let world_memory_digest_typ =
      Schema.obj "WorldMemoryDigest"
        ~fields:
          [ Schema.field "sha256"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (d : World_memory_types.world_digest) -> d.digest_sha256)
          ; Schema.field "text"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (d : World_memory_types.world_digest) -> d.rendered)
          ; Schema.field "factCount"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (d : World_memory_types.world_digest) -> d.fact_count)
          ; Schema.field "digestRevision"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (d : World_memory_types.world_digest) ->
                d.digest_revision)
          ; Schema.field "canonicalCount"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (d : World_memory_types.world_digest) ->
                d.canonical_count)
          ; Schema.field "wikiCount"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (d : World_memory_types.world_digest) ->
                d.wiki_count)
          ; Schema.field "artifactCount"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (d : World_memory_types.world_digest) ->
                d.artifact_count)
          ; Schema.field "resourceCount"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (d : World_memory_types.world_digest) ->
                d.resource_count)
          ]

    type world_memory_change_kind =
      | World_memory_change_fact_upserted
      | World_memory_change_fact_lifecycle_changed
      | World_memory_change_edge_added
      | World_memory_change_index_upserted
      | World_memory_change_digest_committed
    [@@deriving enumerate]

    let world_memory_change_kind = function
      | World_memory_types.Fact_upserted -> World_memory_change_fact_upserted
      | World_memory_types.Fact_lifecycle_changed ->
          World_memory_change_fact_lifecycle_changed
      | World_memory_types.Edge_added -> World_memory_change_edge_added
      | World_memory_types.Index_upserted -> World_memory_change_index_upserted
      | World_memory_types.Digest_committed -> World_memory_change_digest_committed

    let world_memory_change_kind_name = function
      | World_memory_change_fact_upserted -> "FACT_UPSERTED"
      | World_memory_change_fact_lifecycle_changed -> "FACT_LIFECYCLE_CHANGED"
      | World_memory_change_edge_added -> "EDGE_ADDED"
      | World_memory_change_index_upserted -> "INDEX_UPSERTED"
      | World_memory_change_digest_committed -> "DIGEST_COMMITTED"

    let world_memory_change_kind_typ =
      Schema.enum "WorldMemoryChangeKind"
        ~values:
          (List.map
             (fun v -> Schema.enum_value (world_memory_change_kind_name v) ~value:v)
             all_of_world_memory_change_kind)

    let world_memory_change_typ =
      Schema.obj "WorldMemoryChange"
        ~fields:
          [ Schema.field "seq"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (c : World_memory_view.change) -> c.seq)
          ; Schema.field "kind"
              ~typ:(Schema.non_null world_memory_change_kind_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (c : World_memory_view.change) ->
                world_memory_change_kind c.kind)
          ; Schema.field "factId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (c : World_memory_view.change) -> c.fact_id)
          ; Schema.field "summary"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (c : World_memory_view.change) -> c.summary)
          ; Schema.field "recordedAt"
              ~typ:(Schema.non_null Schema.float)
              ~args:Arg.[]
              ~resolve:(fun _ (c : World_memory_view.change) -> c.recorded_at)
          ]

    type world_memory_log_available =
      { wml_last_committed_seq : int
      ; wml_committed_changes_count : int
      ; wml_recent : World_memory_view.change list
      }

    let world_memory_log_available_typ =
      Schema.obj "WorldMemoryLogAvailable"
        ~fields:
          [ Schema.field "lastCommittedSeq"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (l : world_memory_log_available) ->
                l.wml_last_committed_seq)
          ; Schema.field "committedChangesCount"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (l : world_memory_log_available) ->
                l.wml_committed_changes_count)
          ; Schema.field "recent"
              ~typ:
                (Schema.non_null
                   (Schema.list (Schema.non_null world_memory_change_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ (l : world_memory_log_available) -> l.wml_recent)
          ]

    let world_memory_log_unavailable_typ =
      Schema.obj "WorldMemoryLogUnavailable"
        ~fields:
          [ Schema.field "error"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (err : World_memory_store.store_error) ->
                World_memory_store.error_to_string err)
          ]

    let world_memory_log_typ :
        (ctx, [ `WorldMemoryLog ]) Schema.abstract_typ =
      Schema.union "WorldMemoryLog"

    let world_memory_log_as_available =
      Schema.add_type world_memory_log_typ world_memory_log_available_typ

    let world_memory_log_as_unavailable =
      Schema.add_type world_memory_log_typ world_memory_log_unavailable_typ

    let wrap_world_memory_log = function
      | World_memory_view.Log_available
          { last_committed_seq; committed_changes_count; recent } ->
          world_memory_log_as_available
            { wml_last_committed_seq = last_committed_seq
            ; wml_committed_changes_count = committed_changes_count
            ; wml_recent = recent
            }
      | World_memory_view.Log_unavailable err ->
          world_memory_log_as_unavailable err

    type world_memory_read =
      { wm_view : World_memory_view.t
      ; wm_writers : Keeper_memory_writer_health.section
      }

    let world_memory_available (r : world_memory_read) =
      match r.wm_view with
      | World_memory_view.Missing -> None
      | World_memory_view.Available a -> Some a

    let world_memory_typ =
      Schema.obj "WorldMemory"
        ~fields:
          [ Schema.field "state"
              ~typ:(Schema.non_null world_memory_state_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (r : world_memory_read) ->
                match r.wm_view with
                | World_memory_view.Missing -> World_memory_missing
                | World_memory_view.Available _ -> World_memory_available)
          ; Schema.field "digest"
              ~typ:world_memory_digest_typ
              ~args:Arg.[]
              ~resolve:(fun _ (r : world_memory_read) ->
                Option.bind (world_memory_available r)
                  (fun (a : World_memory_view.available) -> a.digest))
          ; Schema.field "claims"
              ~typ:
                (Schema.non_null
                   (Schema.list (Schema.non_null world_memory_claim_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ (r : world_memory_read) ->
                match world_memory_available r with
                | None -> []
                | Some a -> a.facts)
          ; Schema.field "edges"
              ~typ:
                (Schema.non_null
                   (Schema.list (Schema.non_null world_memory_edge_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ (r : world_memory_read) ->
                match world_memory_available r with
                | None -> []
                | Some a -> a.edges)
          ; Schema.field "conflicts"
              ~typ:
                (Schema.non_null
                   (Schema.list (Schema.non_null world_memory_conflict_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ (r : world_memory_read) ->
                match world_memory_available r with
                | None -> []
                | Some a -> a.conflicts)
          ; Schema.field "writers"
              ~typ:world_memory_writers_typ
              ~args:Arg.[]
              ~resolve:(fun _ (r : world_memory_read) ->
                match r.wm_writers with
                | Keeper_memory_writer_health.Section_none_in_process -> None
                | Section_running { error_count; warn_count; keepers } ->
                    Some
                      { wm_error_count = error_count
                      ; wm_warn_count = warn_count
                      ; wm_keepers = keepers
                    })
          ; Schema.field "indexCount"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (r : world_memory_read) ->
                match world_memory_available r with
                | None -> 0
                | Some a -> a.index_count)
          ; Schema.field "log"
              ~typ:world_memory_log_typ
              ~args:Arg.[]
              ~resolve:(fun _ (r : world_memory_read) ->
                Option.map
                  (fun (a : World_memory_view.available) ->
                    wrap_world_memory_log a.log)
                  (world_memory_available r))
          ]

    (* ------------------------------------------------------------------------- *)
    (* Skill catalog, as typed fields.                                           *)
    (* ------------------------------------------------------------------------- *)

    let skill_identity_typ =
      Schema.obj "SkillIdentity"
        ~fields:
          [ Schema.field "sourceId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (identity : Skill_reference.identity) ->
                Skill_reference.identity_source_id_to_string identity)
          ; Schema.field "packageId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (identity : Skill_reference.identity) ->
                Skill_reference.identity_package_id_to_string identity)
          ; Schema.field "name"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (identity : Skill_reference.identity) -> identity.name)
          ]

    let skill_reference_typ =
      Schema.obj "SkillReference"
        ~fields:
          [ Schema.field "identity"
              ~typ:(Schema.non_null skill_identity_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (reference : Skill_reference.t) -> reference.identity)
          ; Schema.field "contentRevision"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (reference : Skill_reference.t) ->
                Skill_reference.content_revision_to_string reference.content_revision)
          ]

    let skill_instruction_surface_typ =
      Schema.obj "SkillInstructionSurface"
        ~fields:
          [ Schema.field "reference"
              ~typ:(Schema.non_null skill_reference_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (reference, _profile, _diagnostics) -> reference)
          ; Schema.field "activationTool"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (_reference, (profile : Keeper_skill_observability.profile), _diagnostics) ->
                profile.activation_tool)
          ; Schema.field "execution"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (_reference, (profile : Keeper_skill_observability.profile), _diagnostics) ->
                Keeper_skill_observability.execution_label profile.surface)
          ; Schema.field "bodyBytes"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (_reference, (profile : Keeper_skill_observability.profile), _diagnostics) ->
                profile.body_bytes)
          ; Schema.field "diagnostics"
              ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
              ~args:Arg.[]
              ~resolve:(fun _ (_reference, _profile, diagnostics) -> diagnostics)
          ]

    let skill_unavailable_surface_typ =
      Schema.obj "SkillUnavailableSurface"
        ~fields:
          [ Schema.field "reference"
              ~typ:(Schema.non_null skill_reference_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (reference, _error) -> reference)
          ; Schema.field "error"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (_reference, error) -> error)
          ]

    let skill_surface_typ : (ctx, [ `SkillSurface ]) Schema.abstract_typ =
      Schema.union "SkillSurface"

    let skill_surface_as_instruction =
      Schema.add_type skill_surface_typ skill_instruction_surface_typ

    let skill_surface_as_unavailable =
      Schema.add_type skill_surface_typ skill_unavailable_surface_typ

    let wrap_skill_surface = function
      | Skill_catalog_view.Instruction { reference; profile; diagnostics } ->
          skill_surface_as_instruction (reference, profile, diagnostics)
      | Skill_catalog_view.Unavailable { reference; error } ->
          skill_surface_as_unavailable (reference, error)

    let skill_shadow_typ =
      Schema.obj "SkillShadow"
        ~fields:
          [ Schema.field "winner"
              ~typ:(Schema.non_null skill_identity_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (shadow : Skill_catalog_snapshot.shadow) -> shadow.winner)
          ; Schema.field "shadowed"
              ~typ:(Schema.non_null skill_identity_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (shadow : Skill_catalog_snapshot.shadow) -> shadow.shadowed)
          ]

    type skill_rejection_kind =
      | Skill_document_rejected
      | Skill_document_unreadable
      | Skill_exact_identity_duplicate
      | Skill_invalid_package_id

    let skill_rejection_kind_of = function
      | Skill_catalog_snapshot.Document_rejected _ -> Skill_document_rejected
      | Skill_catalog_snapshot.Document_unreadable _ -> Skill_document_unreadable
      | Skill_catalog_snapshot.Exact_identity_duplicate _ ->
          Skill_exact_identity_duplicate
      | Skill_catalog_snapshot.Invalid_package_id _ -> Skill_invalid_package_id

    let skill_rejection_kind_typ =
      Schema.enum "SkillRejectionKind"
        ~values:
          [ Schema.enum_value "DOCUMENT_REJECTED" ~value:Skill_document_rejected
          ; Schema.enum_value "DOCUMENT_UNREADABLE" ~value:Skill_document_unreadable
          ; Schema.enum_value "EXACT_IDENTITY_DUPLICATE"
              ~value:Skill_exact_identity_duplicate
          ; Schema.enum_value "INVALID_PACKAGE_ID" ~value:Skill_invalid_package_id
          ]

    let skill_rejection_typ =
      Schema.obj "SkillRejection"
        ~fields:
          [ Schema.field "sourceId"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (rejection : Skill_catalog_snapshot.rejection) ->
                Skill_source_config.source_id_to_string rejection.source_id)
          ; Schema.field "packageId"
              ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun _ (rejection : Skill_catalog_snapshot.rejection) ->
                Option.map Skill_catalog_snapshot.package_id_to_string
                  rejection.package_id)
          ; Schema.field "kind"
              ~typ:(Schema.non_null skill_rejection_kind_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (rejection : Skill_catalog_snapshot.rejection) ->
                skill_rejection_kind_of rejection.reason)
          ; Schema.field "diagnostics"
              ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
              ~args:Arg.[]
              ~doc:
                "What is wrong with a DOCUMENT_REJECTED SKILL.md, one sentence \
                 each. Empty for the other kinds."
              ~resolve:(fun _ (rejection : Skill_catalog_snapshot.rejection) ->
                match rejection.reason with
                | Skill_catalog_snapshot.Document_rejected diagnostics ->
                    List.map Agent_core.Skill_document.diagnostic_to_string
                      diagnostics
                | Skill_catalog_snapshot.Document_unreadable _
                | Skill_catalog_snapshot.Exact_identity_duplicate _
                | Skill_catalog_snapshot.Invalid_package_id _ -> [])
          ]

    let skill_catalog_ready_typ =
      Schema.obj "SkillCatalogReady"
        ~fields:
          [ Schema.field "snapshotRevision"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (ready : Skill_catalog_view.ready) ->
                Skill_catalog_snapshot.snapshot_revision_to_string
                  (Skill_catalog_snapshot.snapshot_revision ready.snapshot))
          ; Schema.field "surfaces"
              ~typ:(Schema.non_null (Schema.list (Schema.non_null skill_surface_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ (ready : Skill_catalog_view.ready) ->
                List.map wrap_skill_surface ready.surfaces)
          ; Schema.field "shadows"
              ~typ:(Schema.non_null (Schema.list (Schema.non_null skill_shadow_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ (ready : Skill_catalog_view.ready) ->
                Skill_catalog_snapshot.shadows ready.snapshot)
          ; Schema.field "rejections"
              ~typ:(Schema.non_null (Schema.list (Schema.non_null skill_rejection_typ)))
              ~args:Arg.[]
              ~resolve:(fun _ (ready : Skill_catalog_view.ready) ->
                Skill_catalog_snapshot.rejections ready.snapshot)
          ]

    let skill_catalog_unready_state_typ =
      Schema.enum "SkillCatalogUnreadyState"
        ~values:
          [ Schema.enum_value "INVALID_WORKSPACE"
              ~value:Skill_catalog_view.Invalid_workspace
          ; Schema.enum_value "NOT_REGISTERED" ~value:Skill_catalog_view.Not_registered
          ; Schema.enum_value "UNINITIALIZED" ~value:Skill_catalog_view.Uninitialized
          ]

    let skill_catalog_unready_typ =
      Schema.obj "SkillCatalogUnready"
        ~fields:
          [ Schema.field "state"
              ~typ:(Schema.non_null skill_catalog_unready_state_typ)
              ~args:Arg.[]
              ~resolve:(fun _ (state : Skill_catalog_view.unready) -> state)
          ]

    let skill_catalog_typ : (ctx, [ `SkillCatalog ]) Schema.abstract_typ =
      Schema.union "SkillCatalog"

    let skill_catalog_as_ready =
      Schema.add_type skill_catalog_typ skill_catalog_ready_typ

    let skill_catalog_as_unready =
      Schema.add_type skill_catalog_typ skill_catalog_unready_typ

    let wrap_skill_catalog = function
      | Skill_catalog_view.Ready ready -> skill_catalog_as_ready ready
      | Skill_catalog_view.Unready state -> skill_catalog_as_unready state

    let verification_requests_field =
      Schema.io_field "verificationRequests"
          ~typ:(Schema.non_null verification_requests_typ)
          ~args:
            Arg.
              [ Arg.arg "view" ~typ:(Arg.non_null verification_requests_view_arg_typ)
              ; Arg.arg "limit" ~typ:Arg.int
              ; Arg.arg "offset" ~typ:Arg.int
              ; Arg.arg "taskId" ~typ:Arg.string
              ]
          ~resolve:(fun info () view limit offset task_id ->
            match
              authorize info.ctx ~parent:"Query" ~field:"verificationRequests"
            with
            | Error msg -> Error msg
            | Ok auth -> (
                (* A negative offset is refused, not rounded to the first page:
                   a reader paging forward would otherwise re-read page one and
                   conclude it had reached the end. *)
                match offset with
                | Some n when n < 0 ->
                    Error
                      (Gql_field_error.Failed
                         (Printf.sprintf "offset %d must be a non-negative integer" n))
                | Some _ | None ->
                    let config = auth.config in
                    let task_id =
                      match Option.map String.trim task_id with
                      | None | Some "" -> None
                      | Some id -> Some id
                    in
                    (* Only [Ask_awaiting] reads the backlog; [Ask_all] coalesces
                       via [Verification.list_projected] before entering the pool. *)
                    let resolved_view =
                      match view with
                      | Verification_requests_page.Ask_all ->
                          Verification_requests_page.All_requests
                      | Verification_requests_page.Ask_awaiting ->
                          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                            (fun () ->
                              Verification_requests_page.queue_view ~config view)
                    in
                    Result.map_error
                      (fun detail ->
                        Gql_field_error.Failed
                          ("verification requests unavailable: " ^ detail))
                      (Verification_requests_page.read_page
                         ~base_path:config.base_path ?task_id ?limit ?offset
                         ~view:resolved_view ())))

    let skills_field =
      Schema.io_field "skills"
          ~typ:(Schema.non_null skill_catalog_typ)
          ~args:Arg.[]
          ~resolve:(fun info () ->
            match authorize info.ctx ~parent:"Query" ~field:"skills" with
            | Error msg -> Error msg
            | Ok auth ->
                (* Reads the published snapshot; no file is scanned. *)
                Ok
                  (wrap_skill_catalog
                     (Skill_catalog_view.read
                        ~base_path:auth.config.base_path)))

    (* Executes on a pool domain ([Graphql_execution.create]'s [pool_fields]):
       the root reads the store and the writers' logs there, and every field
       below it takes its value from what the root read. A field added below it
       that reaches state of the main domain breaks that. *)
    let world_memory_field =
      Schema.io_field "worldMemory"
        ~typ:(Schema.non_null world_memory_typ)
        ~args:Arg.[]
        ~resolve:(fun info () ->
          match authorize info.ctx ~parent:"Query" ~field:"worldMemory" with
          | Error msg -> Error msg
          | Ok auth -> (
              (* The writer rows name Keepers, so each is judged by the
                 caller's per-Keeper read right; an entry point without a
                 judge fails the read rather than listing every Keeper. *)
              match auth.reads_keeper with
              | None ->
                  Error (Gql_field_error.Failed "Keeper read judge is not configured")
              | Some visible ->
                  let config = auth.config in
                  (* Reads world_memory.db, and each writer's turn log. *)
                  (match
                     Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                       (fun () ->
                          Result.map
                            (fun wm_view ->
                               { wm_view
                               ; wm_writers =
                                   Keeper_memory_writer_health.section
                                     ~visible ~config
                               })
                            (World_memory_view.read ~base_path:config.base_path))
                   with
                   | Ok read -> Ok read
                   | Error err ->
                       Error
                         (Gql_field_error.Failed
                            ("world memory db unavailable: "
                             ^ World_memory_store.error_to_string err)))))
  end in
  { verification_requests_field = M.verification_requests_field
  ; skills_field = M.skills_field
  ; world_memory_field = M.world_memory_field
  }
