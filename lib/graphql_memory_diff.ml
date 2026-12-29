module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Mdp = Memory_diff_projection
module History_diff = Librarian_history_diff
module Writer_health = Keeper_memory_writer_health

type authorized =
  { config : Workspace.config
  ; reads_keeper : string -> bool
  }

(* ------------------------------------------------------------------------- *)
(* The names of closed values                                                *)
(* ------------------------------------------------------------------------- *)

let window_name = function
  | Mdp.Window_24h -> "WINDOW_24H"
  | Mdp.Window_7d -> "WINDOW_7D"
  | Mdp.Window_30d -> "WINDOW_30D"
;;

let heat_tier_name = function
  | Mdp.Heat_hot -> "HOT"
  | Mdp.Heat_warm -> "WARM"
  | Mdp.Heat_cold -> "COLD"
  | Mdp.Heat_never -> "NEVER_RETRIEVED"
;;

let claim_change_kind_name kind = String.uppercase_ascii (Mdp.claim_change_kind_name kind)

let limit_cause_name = function
  | Mdp.Live_rows -> "LIVE_ROWS"
  | Mdp.Live_bytes -> "LIVE_BYTES"
  | Mdp.Archive_rows -> "ARCHIVE_ROWS"
  | Mdp.Archive_bytes -> "ARCHIVE_BYTES"
  | Mdp.Result_rows -> "RESULT_ROWS"
  | Mdp.Result_bytes -> "RESULT_BYTES"
;;

let relation_name = function
  | History_diff.Revision -> "REVISION"
  | History_diff.Program_revision -> "PROGRAM_REVISION"
  | History_diff.Program_absorption -> "PROGRAM_ABSORPTION"
;;

let body_source_name = function
  | History_diff.Same_commit -> "SAME_COMMIT"
  | History_diff.Held_before -> "HELD_BEFORE"
  | History_diff.Current_snapshot -> "CURRENT_SNAPSHOT"
  | History_diff.Archived_fact -> "ARCHIVED_FACT"
;;

type writer_absence =
  | None_in_process
  | Keeper_not_registered
[@@deriving enumerate]

let writer_absence_name = function
  | None_in_process -> "NONE_IN_PROCESS"
  | Keeper_not_registered -> "KEEPER_NOT_REGISTERED"
;;

(* ------------------------------------------------------------------------- *)
(* The question                                                              *)
(* ------------------------------------------------------------------------- *)

let parse_range ~window ~from_rev ~to_rev =
  let refuse message = Error (Gql_field_error.Failed message) in
  match window, from_rev, to_rev with
  | None, None, None -> Ok (Mdp.Range_window Mdp.Window_24h)
  | Some window, None, None -> Ok (Mdp.Range_window window)
  | Some _, Some _, (None | Some _) | Some _, None, Some _ ->
    refuse "cannot combine window with fromRev/toRev"
  | None, None, Some _ -> refuse "fromRev is required when toRev is specified"
  | None, Some from_rev, _ when from_rev < 0 ->
    refuse "fromRev must be a non-negative integer"
  | None, Some _, Some to_rev when to_rev < 0 ->
    refuse "toRev must be a non-negative integer"
  | None, Some from_rev, Some to_rev when to_rev < from_rev ->
    refuse "toRev must be greater than or equal to fromRev"
  | None, Some from_rev, to_rev -> Ok (Mdp.Range_revs { from_rev; to_rev })
;;

(* ------------------------------------------------------------------------- *)
(* GraphQL types and fields                                                  *)
(* ------------------------------------------------------------------------- *)

let field name typ read =
  Schema.field name ~typ ~args:Arg.[] ~resolve:(fun _ value -> read value)
;;

let required name typ read = field name (Schema.non_null typ) read
let list_of typ = Schema.list (Schema.non_null typ)

let enum_values name values =
  List.map (fun value -> Schema.enum_value (name value) ~value) values
;;

let window_arg_typ =
  Arg.enum "MemoryDiffWindow" ~values:(enum_values window_name Mdp.all_of_diff_window)
;;

(* A new list for each field: its type holds the type of that field's answer. *)
let range_args () =
  Arg.
    [ arg "window" ~typ:window_arg_typ; arg "fromRev" ~typ:int; arg "toRev" ~typ:int ]
;;

let range_typ () =
  let field name typ (read : Mdp.diff_range_view -> _) = field name typ read in
  Schema.obj "MemoryDiffRange"
    ~fields:
      [ field "endTotal" Schema.int (fun range -> range.end_total)
      ; field "fromRev" Schema.int (fun range -> range.from_rev)
      ; field "toRev" Schema.int (fun range -> range.to_rev)
      ; field "fromUnix" Schema.float (fun range -> range.from_unix)
      ; field "toUnix" Schema.float (fun range -> range.to_unix)
      ]
;;

let retrieval_heat_typ () =
  let required name (read : Mdp.heat_counts -> int) = required name Schema.int read in
  Schema.obj "MemoryRetrievalHeat"
    ~fields:
      [ required "hot" (fun heat -> heat.hot)
      ; required "warm" (fun heat -> heat.warm)
      ; required "cold" (fun heat -> heat.cold)
      ; required "neverRetrieved" (fun heat -> heat.never_retrieved)
      ; required "totalEvents" (fun heat -> heat.total_events)
      ]
;;

let unavailable_typ () =
  Schema.obj "MemoryDiffUnavailable"
    ~fields:[ required "detail" Schema.string Fun.id ]
;;

(* ---- World Memory ---- *)

let world_change_typ ~edge_kind_typ =
  let current_ref =
    let required name typ (read : Mdp.world_current_ref -> _) = required name typ read in
    Schema.obj "WorldMemoryDiffCurrentRef"
      ~fields:
        [ required "claimId" Schema.string (fun ref -> ref.current_id)
        ; required "revision" Schema.int (fun ref -> ref.current_revision)
        ; required "category" Schema.string (fun ref -> ref.current_category)
        ]
  in
  let change = Schema.union "WorldMemoryDiffChange" in
  let claim_change =
    let kind =
      Schema.enum "WorldMemoryDiffClaimChangeKind"
        ~values:(enum_values claim_change_kind_name Mdp.all_of_claim_change_kind)
    in
    let field name typ (read : Mdp.world_claim_change -> _) = field name typ read in
    let required name typ read = field name (Schema.non_null typ) read in
    Schema.obj "WorldMemoryDiffClaimChange"
      ~fields:
        [ required "seq" Schema.int (fun change -> change.seq)
        ; field "recordedAt" Schema.float (fun change -> change.recorded_at)
        ; required "kind" kind (fun change -> change.kind)
        ; required "claimId" Schema.string (fun change -> change.fact_id)
        ; required "revision" Schema.int (fun change -> change.revision)
        ; required "actor" Schema.string (fun change -> change.actor)
        ; required "summary" Schema.string (fun change -> change.summary)
        ; required "claim" Schema.string (fun change -> change.claim)
        ; field "previousClaim" Schema.string (fun change -> change.previous_claim)
        ; field "currentRef" current_ref (fun change -> change.current_ref)
        ]
  in
  let added_edge =
    let endpoints =
      let required name (read : World_memory_changes.relation -> string) =
        required name Schema.string read
      in
      Schema.obj "WorldMemoryDiffEndpoints"
        ~fields:
          [ required "toFactId" (fun r -> r.edge.to_fact_id)
          ; required "fromClaim" (fun r -> r.from_claim)
          ; required "toClaim" (fun r -> r.to_claim)
          ; field "kind" (Schema.non_null edge_kind_typ) (fun (r : World_memory_changes.relation) -> r.edge.kind)
          ; required "reason" (fun r -> r.edge.reason)
          ]
    in
    let replacement =
      let required name (read : World_memory_changes.public_replacement -> string) =
        required name Schema.string read
      in
      Schema.obj "WorldMemoryDiffReplacement"
        ~fields:
          [ required "predecessorFactId" (fun replacement ->
              replacement.predecessor_fact_id)
          ; required "predecessorClaim" (fun replacement -> replacement.predecessor_claim)
          ; required "successorClaim" (fun replacement -> replacement.successor_claim)
          ]
    in
    let field name typ (read : Mdp.world_added_edge -> _) = field name typ read in
    let required name typ read = field name (Schema.non_null typ) read in
    Schema.obj "WorldMemoryDiffAddedEdge"
      ~fields:
        [ required "seq" Schema.int (fun edge -> edge.seq)
        ; field "recordedAt" Schema.float (fun edge -> edge.recorded_at)
        ; required "fromFactId" Schema.string (fun edge -> edge.from_fact_id)
        ; field "currentRef" current_ref (fun edge -> edge.current_ref)
        ; field "replacement" replacement (fun edge ->
            Option.bind edge.relation World_memory_changes.replacement)
        ; field "endpoints" endpoints (fun edge ->
            match edge.relation with
            | Some relation when not relation.replaces_retired -> Some relation
            | Some _ | None -> None)
        ]
  in
  let updated_index =
    let field name typ (read : Mdp.world_updated_index -> _) = field name typ read in
    let required name typ read = field name (Schema.non_null typ) read in
    Schema.obj "WorldMemoryDiffUpdatedIndex"
      ~fields:
        [ required "seq" Schema.int (fun index -> index.seq)
        ; field "recordedAt" Schema.float (fun index -> index.recorded_at)
        ; required "targetId" Schema.string (fun index -> index.target_id)
        ]
  in
  let as_claim_change = Schema.add_type change claim_change in
  let as_added_edge = Schema.add_type change added_edge in
  let as_updated_index = Schema.add_type change updated_index in
  let as_change = function
    | Mdp.World_claim claim -> as_claim_change claim
    | Mdp.World_edge edge -> as_added_edge edge
    | Mdp.World_index index -> as_updated_index index
  in
  change, as_change
;;

let world_diff_typ ~reviews ~range ~retrieval_heat ~(world : _ Graphql_world_memory_and_skills.fields) =
  let change, as_change = world_change_typ ~edge_kind_typ:world.edge_kind_typ in
  let field name typ (read : Mdp.world_diff -> _) = field name typ read in
  let required name typ read = field name (Schema.non_null typ) read in
  Schema.obj "WorldMemoryDiff"
    ~fields:
      [ required "storeState" world.store_state_typ (fun diff -> diff.store_state)
      ; required "observerLimits" world.observer_limits_typ (fun _ -> ())
      ; Graphql_world_memory_review.history_field reviews
      ; required "observedRev" Schema.int (fun diff -> diff.observed_rev)
      ; required "range" range (fun diff -> diff.range)
      ; required "totalClaimsNow" Schema.int (fun diff -> diff.total_claims_now)
      ; Schema.io_field "retrievalHeat" ~typ:retrieval_heat ~args:Arg.[]
          ~resolve:(fun _ (diff : Mdp.world_diff) ->
            Ok
              (Domain_pool_ref.submit_io_or_inline
                 ~name:"Graphql_memory_diff.retrievalHeat" diff.retrieval_heat))
      ; required "missingEvidence" Schema.int (fun diff -> diff.missing_evidence)
      ; field "retainedFromSeq" Schema.int (fun diff -> diff.retained_from_seq)
      ; required "changes" (list_of change) (fun diff -> List.map as_change diff.changes)
      ]
;;

(* ---- One Keeper's Memory ---- *)

let partial_history_typ () =
  let limit_cause =
    Schema.enum "KeeperMemoryDiffLimitCause"
      ~values:(enum_values limit_cause_name Mdp.all_of_limit_cause)
  in
  let sequence_gap =
    let required name (read : History_diff.gap -> int) = required name Schema.int read in
    Schema.obj "KeeperMemorySequenceGap"
      ~fields:
        [ required "first" (fun gap -> gap.first_seq)
        ; required "last" (fun gap -> gap.last_seq)
        ]
  in
  let field name typ (read : Mdp.partial_history -> _) = field name typ read in
  let required name typ read = field name (Schema.non_null typ) read in
  Schema.obj "KeeperMemoryDiffPartialHistory"
    ~fields:
      [ field "foldedThroughSeq" Schema.int (fun history -> history.folded_through_seq)
      ; required "limitCauses" (list_of limit_cause) (fun history -> history.limit_causes)
      ; required "archiveInconsistent" Schema.bool (fun history ->
          history.archive_inconsistent)
      ; required "conflictingSequences" Schema.int (fun history ->
          history.conflicting_sequences)
      ; required "missingSequences" (list_of sequence_gap) (fun history ->
          history.missing_sequences)
      ; required "unreadableLines" Schema.int (fun history -> history.unreadable_lines)
      ; required "unplacedChanges" Schema.int (fun history -> history.unplaced_changes)
      ; required "unresolvedSuccessors" Schema.int (fun history ->
          history.unresolved_successors)
      ; required "snapshotAhead" Schema.bool (fun history -> history.snapshot_ahead)
      ; required "snapshotBehind" Schema.bool (fun history -> history.snapshot_behind)
      ]
;;

let keeper_change_typ () =
  let change = Schema.union "KeeperMemoryDiffChange" in
  let fact =
    let heat_tier =
      Schema.enum "MemoryRetrievalHeatTier"
        ~values:(enum_values heat_tier_name Mdp.all_of_retrieval_heat)
    in
    let retrieval =
      Schema.obj "KeeperMemoryDiffRetrieval"
        ~fields:
          [ required "count" Schema.int (fun (retrieval : Mdp.fact_retrieval) ->
              retrieval.count)
          ; required "heat" heat_tier (fun (retrieval : Mdp.fact_retrieval) ->
              retrieval.heat)
          ]
    in
    let field name typ (read : Mdp.keeper_fact -> _) = field name typ read in
    let required name typ read = field name (Schema.non_null typ) read in
    Schema.obj "KeeperMemoryDiffFact"
      ~fields:
        [ required "memoryId" Schema.string (fun fact -> fact.memory_id)
        ; required "category" Schema.string (fun fact -> fact.category)
        ; required "origin" (Graphql_logs_and_keeper_memory.fact_origin_typ ()) (fun fact ->
            fact.origin)
        ; required "claim" Schema.string (fun fact -> fact.claim)
        ; required "firstSeen" Schema.float (fun fact -> fact.first_seen)
        ; field "retrieval" retrieval (fun fact -> fact.retrieval)
        ]
  in
  let added_fact =
    Schema.obj "KeeperMemoryDiffAddedFact" ~fields:[ required "fact" fact Fun.id ]
  in
  let updated_fact =
    let relation =
      Schema.enum "KeeperMemoryDiffRelation"
        ~values:(enum_values relation_name History_diff.all_of_relation)
    in
    let body_source =
      Schema.enum "KeeperMemoryDiffBodySource"
        ~values:(enum_values body_source_name History_diff.all_of_body_source)
    in
    let field name typ (read : Mdp.keeper_updated_fact -> _) = field name typ read in
    let required name typ read = field name (Schema.non_null typ) read in
    Schema.obj "KeeperMemoryDiffUpdatedFact"
      ~fields:
        [ required "relation" relation (fun update -> update.relation)
        ; field "atRev" Schema.int (fun update -> update.at_rev)
        ; required "recordedAt" Schema.float (fun update -> update.recorded_at)
        ; required "before" fact (fun update -> update.before)
        ; required "after" fact (fun update -> update.after)
        ; required "afterSource" body_source (fun update -> update.after_source)
        ]
  in
  let retracted_fact =
    let field name typ (read : Mdp.keeper_retracted_fact -> _) = field name typ read in
    let required name typ read = field name (Schema.non_null typ) read in
    Schema.obj "KeeperMemoryDiffRetractedFact"
      ~fields:
        [ required "memoryId" Schema.string (fun retraction -> retraction.memory_id)
        ; required "category" Schema.string (fun retraction -> retraction.category)
        ; required "claim" Schema.string (fun retraction -> retraction.claim)
        ; field "atRev" Schema.int (fun retraction -> retraction.at_rev)
        ; required "recordedAt" Schema.float (fun retraction -> retraction.recorded_at)
        ; field "removedBy" (Graphql_logs_and_keeper_memory.source_kind_typ ())
            (fun retraction -> retraction.removed_by)
        ; field "reason" Schema.string (fun retraction -> retraction.reason)
        ; field "missingPremiseIds" (list_of Schema.string) (fun retraction ->
            retraction.missing_premise_ids)
        ]
  in
  let as_added_fact = Schema.add_type change added_fact in
  let as_updated_fact = Schema.add_type change updated_fact in
  let as_retracted_fact = Schema.add_type change retracted_fact in
  let as_change = function
    | Mdp.Fact_added fact -> as_added_fact fact
    | Mdp.Fact_updated update -> as_updated_fact update
    | Mdp.Fact_retracted retraction -> as_retracted_fact retraction
  in
  change, as_change
;;

let revision_typ () =
  let required name typ (read : Mdp.keeper_revision -> _) = required name typ read in
  Schema.obj "KeeperMemoryDiffRevision"
    ~fields:
      [ required "rev" Schema.int (fun revision -> revision.rev)
      ; required "recordedAt" Schema.float (fun revision -> revision.recorded_at)
      ; required "added" Schema.int (fun revision -> revision.added)
      ; required "removed" Schema.int (fun revision -> revision.removed)
      ]
;;

let writer_status_typ ~writer_typ =
  let status = Schema.union "KeeperMemoryWriterStatus" in
  let absence =
    let reason =
      Schema.enum "KeeperMemoryWriterAbsenceReason"
        ~values:(enum_values writer_absence_name all_of_writer_absence)
    in
    Schema.obj "KeeperMemoryWriterAbsence" ~fields:[ required "reason" reason Fun.id ]
  in
  let as_absence = Schema.add_type status absence in
  let as_writer = Schema.add_type status writer_typ in
  let as_status keeper = function
    | Writer_health.Keeper_writer_none_in_process -> as_absence None_in_process
    | Writer_health.Keeper_writer_none -> as_absence Keeper_not_registered
    | Writer_health.Keeper_writer_active row -> as_writer (keeper, row)
  in
  status, as_status
;;

let keeper_diff_typ ~range ~retrieval_heat ~writer_typ =
  let change, as_change = keeper_change_typ () in
  let writer_status, as_writer_status = writer_status_typ ~writer_typ in
  let field name typ (read : Mdp.keeper_diff -> _) = field name typ read in
  let required name typ read = field name (Schema.non_null typ) read in
  Schema.obj "KeeperMemoryDiff"
    ~fields:
      [ required "range" range (fun diff -> diff.range)
      ; required "totalFactsNow" Schema.int (fun diff -> diff.total_facts_now)
      ; field "retrievalHeat" retrieval_heat (fun diff -> diff.retrieval_heat)
      ; field "partialHistory" (partial_history_typ ()) (fun diff -> diff.partial_history)
      ; required "revisions" (list_of (revision_typ ())) (fun diff -> diff.revisions)
      ; required "changes" (list_of change) (fun diff -> List.map as_change diff.changes)
      ; required "writerStatus" writer_status (fun diff ->
          as_writer_status diff.keeper diff.writer_status)
      ]
;;

let make_fields ~reviews
    ~(authorize :
       _ -> parent:string -> field:string -> (authorized, Gql_field_error.t) result)
    ~(world : _ Graphql_world_memory_and_skills.fields) =
  let range = range_typ () in
  let retrieval_heat = retrieval_heat_typ () in
  let unavailable = unavailable_typ () in
  let keeper_result = Schema.union "KeeperMemoryDiffResult" in
  let keeper_as_diff =
    Schema.add_type keeper_result (keeper_diff_typ ~range ~retrieval_heat ~writer_typ:world.writer_typ)
  in
  let keeper_as_unavailable = Schema.add_type keeper_result unavailable in
  let world_result = Schema.union "WorldMemoryDiffResult" in
  let world_as_diff = Schema.add_type world_result (world_diff_typ ~reviews ~range ~retrieval_heat ~world) in
  let world_as_unavailable = Schema.add_type world_result unavailable in
  let open Result.Syntax in
  [ Schema.io_field "keeperMemoryDiff"
      ~typ:(Schema.non_null keeper_result)
      ~args:Arg.(arg "keeper" ~typ:(non_null string) :: range_args ())
      ~resolve:(fun info () keeper window from_rev to_rev ->
        let* auth = authorize info.ctx ~parent:"Query" ~field:"keeperMemoryDiff" in
        let* () = Graphql_keeper_access.readable ~reads_keeper:auth.reads_keeper keeper in
        let+ range = parse_range ~window ~from_rev ~to_rev in
        Domain_pool_ref.submit_io_or_inline ~name:"Graphql_memory_diff.keeperMemoryDiff"
          (fun () -> Mdp.read_keeper ~config:auth.config ~keeper_id:keeper ~range ())
        |> Result.fold ~ok:keeper_as_diff ~error:keeper_as_unavailable)
  ; Schema.io_field "worldMemoryDiff"
      ~typ:(Schema.non_null world_result)
      ~args:(range_args ())
      ~resolve:(fun info () window from_rev to_rev ->
        let* auth = authorize info.ctx ~parent:"Query" ~field:"worldMemoryDiff" in
        let+ range = parse_range ~window ~from_rev ~to_rev in
        Domain_pool_ref.submit_io_or_inline ~name:"Graphql_memory_diff.worldMemoryDiff"
          (fun () ->
            Mdp.read_world ~reads_keeper:auth.reads_keeper ~config:auth.config ~range ())
        |> Result.fold ~ok:world_as_diff ~error:world_as_unavailable)
  ]
;;
