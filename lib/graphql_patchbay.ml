module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Patch_store = Patchbay_patch_store
module Offered_jacks = Patchbay_offered_jacks

let template_category_name : Patchbay_template_card.category -> string =
  function
  | Starter -> "STARTER"
  | Tools_addons -> "TOOLS_ADDONS"
  | Operations -> "OPERATIONS"
  | Pipeline -> "PIPELINE"

let template_output_binding_name :
    Patchbay_template_card.output_binding -> string = function
  | Chosen_installation -> "CHOSEN_INSTALLATION"

let tool_category_name : Offered_jacks.tool_category -> string = function
  | Toolcat_plan -> "PLAN"
  | Toolcat_operator -> "OPERATOR"
  | Toolcat_run -> "RUN"
  | Toolcat_agent -> "AGENT"
  | Toolcat_task -> "TASK"
  | Toolcat_state -> "STATE"
  | Toolcat_control -> "CONTROL"
  | Toolcat_timeline -> "TIMELINE"
  | Toolcat_schedule -> "SCHEDULE"
  | Toolcat_code -> "CODE"
  | Toolcat_misc -> "MISC"
  | Toolcat_wiki -> "WIKI"
  | Toolcat_external -> "EXTERNAL"
  | Toolcat_inline -> "INLINE"
  | Toolcat_keeper_task -> "KEEPER_TASK"
  | Toolcat_goal -> "GOAL"
  | Toolcat_board -> "BOARD"
  | Toolcat_keeper -> "KEEPER"
  | Toolcat_mcp -> "MCP"
  | Toolcat_tool -> "TOOL"

(* ------------------------------------------------------------------------- *)
(* GraphQL schema wiring (invoked once at top level by Graphql_api)          *)
(* ------------------------------------------------------------------------- *)

(* A mutation stored or removed a patch or a Keeper group, so the open
   racks read the patchbay again. A group seat needs no call here: its write
   invalidates the Keeper declaration snapshots, which announces it. This
   runs on the resolver's fiber, after the write and outside the patches
   lock. A group that was published still invalidates the inventory if
   the subsequent directory sync fails. Refusals publish nothing. *)
let announce_stored () =
  Workspace_dataset_event.announce Workspace_dataset_event.Patchbay

type patch_change = {
  config : Workspace_utils.config;
  caller : Patchbay_toml.caller;
  reader : Lane_addon_visibility.reader;
  actor : string;
}

let make_turn_history_typ (type ctx)
    ~(outcome_typ : (ctx, Keeper_turn_log.outcome option) Schema.typ) =
  let module Turns = Keeper_patchbay_turns in
  let attempt_typ =
    Schema.obj "PatchbayCableTurnAttempt"
      ~fields:
        [ Schema.field "turnRef" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (a : Turns.attempt) -> Ids.Turn_ref.to_string a.turn_ref)
        ; Schema.field "openedAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (a : Turns.attempt) -> a.opened_at)
        ; Schema.field "closedAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (a : Turns.attempt) -> a.closed_at)
        ; Schema.field "callsUntil" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (a : Turns.attempt) ->
              Keeper_turn_log_finished.calls_until ~opened_at:a.opened_at ~closed_at:a.closed_at)
        ; Schema.field "outcome" ~typ:(Schema.non_null outcome_typ) ~args:Arg.[]
            ~resolve:(fun _ (a : Turns.attempt) -> a.outcome)
        ]
  in
  let activity_typ =
    Schema.enum "PatchbayCableTurnActivity"
      ~values:
        [ Schema.enum_value "SCHEDULED" ~value:Turns.Scheduled
        ; Schema.enum_value "TOOL_RESULT" ~value:Turns.Tool_result
        ; Schema.enum_value "APPROVAL" ~value:Turns.Approval
        ; Schema.enum_value "CONNECTOR" ~value:Turns.Connector
        ; Schema.enum_value "PATCHBAY" ~value:Turns.Patchbay
        ; Schema.enum_value "COLLABORATION" ~value:Turns.Collaboration
        ; Schema.enum_value "BOARD" ~value:Turns.Board
        ; Schema.enum_value "TASK" ~value:Turns.Task
        ; Schema.enum_value "OTHER" ~value:Turns.Other
        ; Schema.enum_value "NO_STIMULUS" ~value:Turns.No_stimulus
        ; Schema.enum_value "MIXED" ~value:Turns.Mixed
        ]
  in
  let overlap_typ =
    Schema.obj "PatchbayCableTurnOverlap"
      ~fields:
        [ Schema.field "turn" ~typ:(Schema.non_null attempt_typ) ~args:Arg.[]
            ~resolve:(fun _ (overlap : Turns.overlap) -> overlap.turn)
        ; Schema.field "activity" ~typ:(Schema.non_null activity_typ) ~args:Arg.[]
            ~resolve:(fun _ (overlap : Turns.overlap) -> overlap.activity)
        ]
  in
  let boundary_typ =
    Schema.enum "PatchbayCableTurnBoundary"
      ~values:
        [ Schema.enum_value "LOG_START" ~value:Turns.Log_start
        ; Schema.enum_value "WINDOW_LIMIT" ~value:Turns.Window_limit
        ; Schema.enum_value "READ_ERROR" ~value:Turns.Read_error
        ]
  in
  let coverage_typ =
    Schema.enum "PatchbayCableWaitCoverage"
      ~values:
        [ Schema.enum_value "REACHED_DELIVERY" ~value:Turns.Reached_delivery
        ; Schema.enum_value "EARLIER_NEEDED" ~value:Turns.Earlier_needed
        ; Schema.enum_value "CLOCK_CONFLICT" ~value:Turns.Clock_conflict
        ; Schema.enum_value "NOT_MEASURED" ~value:Turns.Not_measured
        ]
  in
  let wake_source_typ =
    Schema.enum "PatchbayCableWakeSource"
      ~values:
        [ Schema.enum_value "DIRECT_REQUEST" ~value:Turns.Direct_request
        ; Schema.enum_value "CADENCE" ~value:Turns.Cadence
        ; Schema.enum_value "QUEUED_INPUT" ~value:Turns.Queued_input
        ]
  in
  let observed_typ =
    Schema.obj "PatchbayCableObservedTurn"
      ~fields:
        [ Schema.field "turnRef" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (t : Turns.observed_turn) -> Ids.Turn_ref.to_string t.run.running_ref)
        ; Schema.field "startedAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (t : Turns.observed_turn) -> t.run.started_at)
        ; Schema.field "wakeSource" ~typ:(Schema.non_null wake_source_typ) ~args:Arg.[]
            ~resolve:(fun _ (t : Turns.observed_turn) -> t.wake_source)
        ; Schema.field "pendingTools" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
            ~doc:"Tools issued without completion at the read. Not an approval or an execution outcome."
            ~resolve:(fun _ (t : Turns.observed_turn) -> t.pending_tools)
        ]
  in
  let queue_sample_typ =
    Schema.obj "PatchbayCableQueueSample"
      ~fields:
        [ Schema.field "observedAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (s : Turns.queue_sample) -> s.observed_at)
        ; Schema.field "current" ~typ:observed_typ ~args:Arg.[]
            ~doc:"The recipient's observed turn. Only runningRef attributes a turn to the delivery."
            ~resolve:(fun _ s -> Turns.current s)
        ]
  in
  let history_typ =
    Schema.obj "PatchbayCableTurnHistory"
      ~fields:
        [ Schema.field "attempts"
            ~doc:"Closed turns for this recipient and event, oldest observed first in log order."
            ~typ:(Schema.non_null (Schema.list (Schema.non_null attempt_typ))) ~args:Arg.[]
            ~resolve:(fun _ (history : Turns.history) -> history.attempts)
        ; Schema.field "boundary"
            ~doc:"Where the reverse scan stopped. WINDOW_LIMIT means the scan read its full window, even if there are no older turns."
            ~typ:(Schema.non_null boundary_typ) ~args:Arg.[]
            ~resolve:(fun _ (history : Turns.history) -> history.boundary)
        ; Schema.field "waitCoverage"
            ~doc:"Whether the scanned turns reach delivery in clock order. Independent of the cursor for earlier attempts."
            ~typ:(Schema.non_null coverage_typ) ~args:Arg.[]
            ~resolve:(fun _ (history : Turns.history) -> history.wait_coverage)
        ; Schema.field "before" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (history : Turns.history) -> history.before)
        ; Schema.field "overlaps"
            ~doc:"Other closed turns in this window intersecting the wait. Overlap does not prove causation."
            ~typ:(Schema.non_null (Schema.list (Schema.non_null overlap_typ))) ~args:Arg.[]
            ~resolve:(fun _ (history : Turns.history) -> history.overlaps)
        ; Schema.field "queueSample" ~typ:queue_sample_typ ~args:Arg.[]
            ~doc:"Recipient queue at this read. Only on the first history page for a selected queued event."
            ~resolve:(fun _ (history : Turns.history) -> history.sample)
        ; Schema.field "runningSince" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (history : Turns.history) ->
              Option.map (fun (turn : Turns.running) -> turn.started_at) history.active)
        ; Schema.field "runningRef" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (history : Turns.history) ->
              Option.map (fun (turn : Turns.running) ->
                Ids.Turn_ref.to_string turn.running_ref) history.active)
        ]
  in
  history_typ

let make_fields (type ctx)
    ~(outcome_typ : (ctx, Keeper_turn_log.outcome option) Schema.typ)
    ~(history_typ : (ctx, Keeper_patchbay_turns.history option) Schema.typ)
    ~(authorize_read :
       ctx ->
       ( Workspace_utils.config * Lane_addon_visibility.reader * string list,
         Gql_field_error.t )
       result)
    ~(authorize_patch_write : ctx -> (patch_change, Gql_field_error.t) result)
    ~(patch_writer : ctx -> Patchbay_toml.caller option)
    ~(authorize_patch_delete : ctx -> (patch_change, Gql_field_error.t) result)
    ~(patch_deleter : ctx -> Patchbay_toml.caller option)
    ~(authorize_group_write : ctx -> (Workspace_utils.config, Gql_field_error.t) result)
    ~(authorize_group_delete : ctx -> (Workspace_utils.config, Gql_field_error.t) result)
    ~(authorize_check_harness_upload :
       ctx -> (Workspace_utils.config, Gql_field_error.t) result)
    ~(authorize_check_run_cancel : ctx -> (Workspace_utils.config, Gql_field_error.t) result)
    ~(authorize_keeper_group_assign :
       ctx -> (Workspace_utils.config, Gql_field_error.t) result)
    ~(authorize_cover_generate :
       ctx -> (Workspace_utils.config, Gql_field_error.t) result)
    ~(authorize_dock :
       ctx ->
       ( Workspace_utils.config * Lane_addon_visibility.reader * Patchbay_toml.caller,
         Gql_field_error.t )
       result)
    ~(authorize_dock_targets :
       ctx ->
       ( Workspace_utils.config * Lane_addon_visibility.reader * Patchbay_toml.caller,
         Gql_field_error.t )
       result)
    ~(authorize_draft :
       ctx -> (Workspace_utils.config * Lane_addon_visibility.reader, Gql_field_error.t) result)
    ~(authorize_reseat :
       ctx -> (Workspace_utils.config * Lane_addon_visibility.reader, Gql_field_error.t) result)
    ~(authorize_cable_passages :
       ctx -> (Workspace_utils.config * Lane_addon_sources.access, Gql_field_error.t) result)
    ~(reads_keeper : ctx -> string -> bool)
    :
    (ctx, unit) Schema.field list * (ctx, unit) Schema.field list =
  let member_status_typ =
    Schema.enum "PatchbayMemberStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Graphql_patchbay_groups.member_status_name v) ~value:v)
           Graphql_patchbay_groups.all_of_member_status)
  in
  let unresolved_status_typ =
    Schema.enum "PatchbayUnresolvedStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Graphql_patchbay_snapshot.unresolved_status_name v) ~value:v)
           Graphql_patchbay_snapshot.all_of_unresolved_status)
  in
  let utility_kind_typ =
    Schema.enum "PatchbayUtilityKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Graphql_patch_view.utility_kind_name v) ~value:v)
           Graphql_patch_view.all_of_utility_kind)
  in
  let wake_mode_typ =
    let module FC = Patchbay_first_class in
    Schema.enum "PatchbayWakeMode"
      ~values:
        (List.map
           (fun mode ->
             let name = String.uppercase_ascii (FC.wake_mode_to_string mode) in
             Schema.enum_value name ~value:mode)
           FC.all_of_wake_mode)
  in
  let lane_archetype_typ =
    Schema.enum "PatchbayLaneArchetype"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Graphql_patch_view.lane_archetype_name v) ~value:v)
           Graphql_patch_view.all_of_lane_archetype)
  in
  let lane_archetype_arg_typ =
    Arg.enum "PatchbayLaneArchetype"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Graphql_patch_view.lane_archetype_name v) ~value:v)
           Graphql_patch_view.all_of_lane_archetype)
  in
  let group_member_typ =
    Schema.obj "PatchbayGroupMember"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Graphql_patchbay_groups.group_member_view) -> m.Graphql_patchbay_groups.member_name)
        ; Schema.field "status"
            ~typ:(Schema.non_null member_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Graphql_patchbay_groups.group_member_view) -> m.Graphql_patchbay_groups.member_status)
        ]
  in
  let signal_cases, example_input, local_signals = Graphql_patchbay_signals.fields () in
  let out_jack_typ =
    Schema.obj "PatchbayOutJack"
      ~fields:
        [ Schema.field "jack"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (j : Offered_jacks.out_jack_view) ->
              Patchbay_first_class.out_jack_to_string j.jack)
        ; Schema.field "produced"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (j : Offered_jacks.out_jack_view) -> j.produced)
        ; signal_cases
        ; example_input
        ]
  in
  let out_jack_list_typ =
    Schema.non_null (Schema.list (Schema.non_null out_jack_typ))
  in
  let group_check_list_typ =
    let texts name ~doc get =
      Schema.field name ~doc
        ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
        ~args:Arg.[]
        ~resolve:(fun _ (c : Keeper_group_check.t) -> get c)
    in
    let check_typ =
      Schema.obj "PatchbayGroupCheck"
        ~doc:"One named check a group defines, from its group file's [check.<name>] table."
        ~fields:
          [ Schema.field "name"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (c : Keeper_group_check.t) ->
                Patchbay_first_class.slug_to_string c.name)
          ; Schema.field "runner"
              ~doc:"The checker box: an SSH endpoint name from runtime.toml. Null when the file names none, and then the check cannot run."
              ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun _ (c : Keeper_group_check.t) -> c.runner)
          ; Schema.field "harnessSha256"
              ~doc:"The SHA-256 of a harness bundle in the config folder's check-harnesses. Null when the file names none, and then the check cannot run."
              ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun _ (c : Keeper_group_check.t) -> c.harness_sha256)
          ; Schema.field "timeoutSec"
              ~doc:"Seconds after which masc cuts the run. Null when the file names none, and then the check cannot run."
              ~typ:Schema.int
              ~args:Arg.[]
              ~resolve:(fun _ (c : Keeper_group_check.t) -> c.timeout_sec)
          ; texts "argv" ~doc:"The command." (fun c -> c.argv)
          ; texts "steps" ~doc:"The failure steps the check may report." (fun c -> c.steps)
          ]
    in
    Schema.non_null (Schema.list (Schema.non_null check_typ))
  in
  (* A group's check runs as the check run record holds them, with the stop
     request this server holds for a run still going. *)
  let check_runs_typ =
    let module Record = Keeper_check_run_record in
    let canceller_typ =
      Schema.enum "PatchbayCheckRunCanceller"
        ~values:
          [ Schema.enum_value "KEEPER" ~value:Record.By_keeper
              ~doc:"The Keeper that started the run."
          ; Schema.enum_value "OPERATOR" ~value:Record.By_operator
          ]
    in
    let ending_typ =
      Schema.enum "PatchbayCheckRunEnding"
        ~values:
          [ Schema.enum_value "PASSED" ~value:`Passed
          ; Schema.enum_value "FAILED" ~value:`Failed
              ~doc:"The verdict named failed steps; fixing the work may mend them."
          ; Schema.enum_value "STOPPED" ~value:`Stopped
              ~doc:"Fixing the work goes no further: the verdict gave a reason fixing will not mend, or the failed steps did not shrink (progress NOT_SHRINKING)."
          ; Schema.enum_value "NO_VERDICT" ~value:`No_verdict
              ~doc:"The command ended, and its last line was not a verdict."
          ; Schema.enum_value "TIMED_OUT" ~value:`Timed_out
          ; Schema.enum_value "BOX_FAILED" ~value:`Box_failed
          ; Schema.enum_value "COMMAND_UNREACHED" ~value:`Command_unreached
              ~doc:"The command's result did not come back from the box."
          ; Schema.enum_value "CANCELLED_BY_KEEPER" ~value:`Cancelled_by_keeper
          ; Schema.enum_value "CANCELLED_BY_OPERATOR" ~value:`Cancelled_by_operator
          ; Schema.enum_value "INTERRUPTED" ~value:`Interrupted
              ~doc:"The record has no end for the run: the server stopped while it ran, or its end was lost."
          ; Schema.enum_value "RUN_RAISED" ~value:`Run_raised
              ~doc:"masc failed while running it, so the command's result is unknown."
          ]
    in
    let ending_of : Record.outcome -> _ = function
      | Judged { verdict; status = (_ : Unix.process_status) } ->
          (match verdict with
           | Passed -> `Passed
           | Failed
               { steps = (_ : Keeper_check_ending.failed_steps);
                 progress = (_ : Keeper_check_ending.progress) } -> `Failed
           | Stopped (_ : Keeper_check_ending.stop) -> `Stopped)
      | Not_judged { reason = (_ : string); status = (_ : Unix.process_status) } ->
          `No_verdict
      | Timed_out -> `Timed_out
      | Box_failed { step = (_ : Keeper_check_box_run.step); reason = (_ : string) } ->
          `Box_failed
      | Command_unreached (_ : string) -> `Command_unreached
      | Cancelled By_keeper -> `Cancelled_by_keeper
      | Cancelled By_operator -> `Cancelled_by_operator
      | Interrupted -> `Interrupted
      | Run_raised (_ : string) -> `Run_raised
    in
    (* The steps a run failed at, with what they are beside its chain's
       earlier failures. *)
    let failure_of : Record.outcome -> (Keeper_check_ending.failed_steps * _) option = function
      | Judged { verdict; status = (_ : Unix.process_status) } ->
          (match verdict with
           | Failed { steps; progress = First } -> Some (steps, `First)
           | Failed { steps; progress = Shrunk } -> Some (steps, `Shrunk)
           | Failed { steps; progress = Unread } -> Some (steps, `Unread)
           | Stopped
               (Not_shrinking { current; previous = (_ : Keeper_check_ending.failed_steps) }) ->
               Some (current, `Not_shrinking)
           | Passed | Stopped (By_check (_ : string)) -> None)
      | Not_judged { reason = (_ : string); status = (_ : Unix.process_status) }
      | Timed_out
      | Box_failed { step = (_ : Keeper_check_box_run.step); reason = (_ : string) }
      | Command_unreached (_ : string)
      | Cancelled (By_keeper | By_operator)
      | Interrupted
      | Run_raised (_ : string) -> None
    in
    let progress_typ =
      Schema.enum "PatchbayCheckRunProgress"
        ~doc:"A failure's steps beside the earlier failures of its chain: the runs of the same Task, definition and paths since they last passed."
        ~values:
          [ Schema.enum_value "FIRST" ~value:`First ~doc:"No earlier failure counts."
          ; Schema.enum_value "SHRUNK" ~value:`Shrunk
              ~doc:"A proper subset of the steps of the last failure that counts."
          ; Schema.enum_value "NOT_SHRINKING" ~value:`Not_shrinking
              ~doc:"No proper subset of them. The run ended STOPPED."
          ; Schema.enum_value "UNREAD" ~value:`Unread
              ~doc:"The check run record did not read whole, so masc compared them with nothing."
          ]
    in
    let running_typ =
      Schema.obj "PatchbayCheckRunRunning"
        ~fields:
          [ Schema.field "stopRequestedBy"
              ~doc:"Who asked the run to stop. Null when no one has. A run asked to stop runs until its box stops it."
              ~typ:canceller_typ
              ~args:Arg.[]
              ~resolve:(fun _ (stop : Record.canceller option) -> stop)
          ]
    in
    let ended_typ =
      Schema.obj "PatchbayCheckRunEnded"
        ~fields:
          [ Schema.field "endedAt"
              ~typ:(Schema.non_null Schema.float)
              ~args:Arg.[]
              ~resolve:(fun _ ((_ : Record.run), (completion : Record.completion)) ->
                completion.ended_at)
          ; Schema.field "ending"
              ~typ:(Schema.non_null ending_typ)
              ~args:Arg.[]
              ~resolve:(fun _ ((_ : Record.run), (completion : Record.completion)) ->
                ending_of completion.outcome)
          ; Schema.field "failedSteps"
              ~doc:"The steps the command failed at. Empty unless the ending is FAILED, or STOPPED because they did not shrink."
              ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
              ~args:Arg.[]
              ~resolve:(fun _ ((_ : Record.run), (completion : Record.completion)) ->
                match failure_of completion.outcome with
                | Some (steps, _) -> Keeper_check_ending.step_names steps
                | None -> [])
          ; Schema.field "progress"
              ~doc:"What the failed steps are beside the chain's earlier failures. Null when failedSteps is empty."
              ~typ:progress_typ
              ~args:Arg.[]
              ~resolve:(fun _ ((_ : Record.run), (completion : Record.completion)) ->
                Option.map snd (failure_of completion.outcome))
          ; Schema.field "sentence"
              ~doc:"The sentence the Keeper that started the run reads when it ends. It quotes the check's output: null when the caller may not read that Keeper."
              ~typ:Schema.string
              ~args:Arg.[]
              ~resolve:(fun info ((run : Record.run), (completion : Record.completion)) ->
                if reads_keeper info.ctx run.registration.keeper then
                  Some (Keeper_check_run_wake.sentence run completion)
                else None)
          ]
    in
    let status_typ : (ctx, [ `PatchbayCheckRunStatus ]) Schema.abstract_typ =
      Schema.union "PatchbayCheckRunStatus"
    in
    let as_running = Schema.add_type status_typ running_typ in
    let as_ended = Schema.add_type status_typ ended_typ in
    let text name ~doc get =
      Schema.field name ~doc
        ~typ:(Schema.non_null Schema.string)
        ~args:Arg.[]
        ~resolve:(fun _ (((run : Record.run), (_ : Record.canceller option))) -> get run)
    in
    let run_typ =
      Schema.obj "PatchbayCheckRun"
        ~doc:"One run of a group check, as the check run record holds it."
        ~fields:
          [ text "id" ~doc:"The run id the check tools and cancelCheckRun take." (fun run ->
                run.run_id)
          ; text "check" ~doc:"The definition's name in the group." (fun run ->
                Patchbay_first_class.slug_to_string run.registration.check)
          ; text "keeper" ~doc:"The Keeper that started the run." (fun run ->
                run.registration.keeper)
          ; text "task" ~doc:"The Task the run checks work for." (fun run ->
                run.registration.task)
          ; text "runner" ~doc:"The checker box the run went to." (fun run ->
                run.registration.runner)
          ; Schema.field "artifacts"
              ~doc:"The submitted paths, sorted. Null when the caller may not read the Keeper that started the run."
              ~typ:(Schema.list (Schema.non_null Schema.string))
              ~args:Arg.[]
              ~resolve:(fun info ((run : Record.run), (_ : Record.canceller option)) ->
                if reads_keeper info.ctx run.registration.keeper then
                  Some run.registration.artifacts
                else None)
          ; Schema.field "startedAt"
              ~typ:(Schema.non_null Schema.float)
              ~args:Arg.[]
              ~resolve:(fun _ ((run : Record.run), (_ : Record.canceller option)) ->
                run.started_at)
          ; Schema.field "timeoutSec"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ ((run : Record.run), (_ : Record.canceller option)) ->
                run.registration.timeout_sec)
          ; Schema.field "status"
              ~typ:(Schema.non_null status_typ)
              ~args:Arg.[]
              ~resolve:(fun _ ((run : Record.run), (stop : Record.canceller option)) ->
                match run.status with
                | Running -> as_running stop
                | Ended completion -> as_ended (run, completion))
          ]
    in
    let runs_typ : (ctx, [ `PatchbayCheckRuns ]) Schema.abstract_typ =
      Schema.union "PatchbayCheckRuns"
    in
    let as_listing =
      Schema.add_type runs_typ
        (Schema.obj "PatchbayCheckRunsListing"
           ~fields:
             [ Schema.field "runs"
                 ~typ:(Schema.non_null (Schema.list (Schema.non_null run_typ)))
                 ~args:Arg.[]
                 ~resolve:(fun _ ((runs : (Record.run * Record.canceller option) list), (_ : int), (_ : bool)) ->
                   runs)
             ; Schema.field "unreadableRows"
                 ~doc:"Rows of the check run record that did not read when the server started. A run among them is missing from runs."
                 ~typ:(Schema.non_null Schema.int)
                 ~args:Arg.[]
                 ~resolve:(fun _ ((_ : (Record.run * Record.canceller option) list), (rows : int), (_ : bool)) ->
                   rows)
             ; Schema.field "endVerified"
                 ~doc:"False when the server could not verify the end of the record when it started, as with a last row cut short. A run in that row is missing from runs."
                 ~typ:(Schema.non_null Schema.bool)
                 ~args:Arg.[]
                 ~resolve:(fun _ ((_ : (Record.run * Record.canceller option) list), (_ : int), (verified : bool)) ->
                   verified)
             ])
    in
    let as_unavailable =
      Schema.add_type runs_typ
        (Schema.obj "PatchbayCheckRunsUnavailable"
           ~fields:
             [ Schema.field "reason"
                 ~typ:(Schema.non_null Schema.string)
                 ~args:Arg.[]
                 ~resolve:(fun _ (reason : string) -> reason)
             ])
    in
    let of_group (g : Graphql_patchbay_groups.group_view) =
      match Keeper_check_run_service.global () with
      | None -> as_unavailable Keeper_check_run_service.not_installed
      | Some service ->
          let checks =
            List.map (fun (check : Keeper_group_check.t) -> check.name) g.Graphql_patchbay_groups.group_checks
          in
          let runs =
            List.map
              (fun (run : Record.run) ->
                (run, Keeper_check_run_service.stop_requested service ~run_id:run.run_id))
              (Keeper_check_run_service.group_runs service ~group:g.Graphql_patchbay_groups.group_id ~checks)
          in
          let record = Keeper_check_run_service.record service in
          as_listing (runs, Record.unreadable_rows record, Record.replay_reached_end record)
    in
    (Schema.non_null runs_typ, of_group)
  in
  let group_typ =
    Schema.obj "PatchbayGroup"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : Graphql_patchbay_groups.group_view) ->
              Patchbay_first_class.slug_to_string g.Graphql_patchbay_groups.group_id)
        ; Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : Graphql_patchbay_groups.group_view) -> g.Graphql_patchbay_groups.group_name)
        ; Schema.field "description"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : Graphql_patchbay_groups.group_view) -> g.Graphql_patchbay_groups.group_description)
        ; Schema.field "instructions"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : Graphql_patchbay_groups.group_view) -> g.Graphql_patchbay_groups.group_instructions)
        ; Schema.field "goals"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (g : Graphql_patchbay_groups.group_view) -> g.Graphql_patchbay_groups.group_goals)
        ; Schema.field "requiredIdentities"
            ~doc:
              "Ids of the identity services a member of this group should be connected to, from the group file's [requires].identity. Shown, never enforced."
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (g : Graphql_patchbay_groups.group_view) -> g.Graphql_patchbay_groups.group_required_identities)
        ; Schema.field "checks"
            ~doc:"The checks this group defines, from the group file's [check.<name>] tables, in file order."
            ~typ:group_check_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (g : Graphql_patchbay_groups.group_view) -> g.Graphql_patchbay_groups.group_checks)
        ; Schema.field "checkRuns"
            ~doc:"The group's running check runs, and the last ended run of each check the group defines, newest first."
            ~typ:(fst check_runs_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (g : Graphql_patchbay_groups.group_view) -> snd check_runs_typ g)
        ; Schema.field "members"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null group_member_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (g : Graphql_patchbay_groups.group_view) -> g.Graphql_patchbay_groups.members)
        ; Schema.field "outJacks"
            ~typ:out_jack_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (g : Graphql_patchbay_groups.group_view) -> g.Graphql_patchbay_groups.group_out_jacks)
        ]
  in
  let refused_file_typ =
    Schema.obj "PatchbayRefusedFile"
      ~fields:
        [ Schema.field "idOrFile"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_refused_files.refused_file_view) -> r.Graphql_refused_files.id_or_file)
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_refused_files.refused_file_view) ->
              Patchbay_toml.refused_reason_to_string r.Graphql_refused_files.reason)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_refused_files.refused_file_view) -> r.Graphql_refused_files.detail)
        ]
  in
  let unresolved_keeper_typ =
    Schema.obj "PatchbayUnresolvedKeeper"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Graphql_patchbay_snapshot.unresolved_keeper_view) -> u.Graphql_patchbay_snapshot.keeper_name)
        ; Schema.field "rawGroup"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Graphql_patchbay_snapshot.unresolved_keeper_view) -> u.Graphql_patchbay_snapshot.raw_group)
        ; Schema.field "status"
            ~typ:(Schema.non_null unresolved_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Graphql_patchbay_snapshot.unresolved_keeper_view) -> u.Graphql_patchbay_snapshot.status)
        ; Schema.field "detail"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (u : Graphql_patchbay_snapshot.unresolved_keeper_view) -> u.Graphql_patchbay_snapshot.unresolved_detail)
        ]
  in
  let shut_guest_path_reason_typ =
    Schema.enum "PatchbayShutGuestPathReason"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Graphql_patchbay_snapshot.shut_guest_path_reason_name v) ~value:v)
           Graphql_patchbay_snapshot.all_of_shut_guest_path_reason)
  in
  let shut_guest_path_typ =
    Schema.obj "PatchbayShutGuestPath"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patchbay_snapshot.shut_guest_path_view) -> p.Graphql_patchbay_snapshot.shut_keeper_name)
        ; Schema.field "reason"
            ~typ:(Schema.non_null shut_guest_path_reason_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patchbay_snapshot.shut_guest_path_view) -> p.Graphql_patchbay_snapshot.shut_reason)
        ; Schema.field "patchId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patchbay_snapshot.shut_guest_path_view) -> p.Graphql_patchbay_snapshot.shut_patch_id)
        ]
  in
  let undelivered_reason_typ =
    Schema.enum "PatchbayUndeliveredReason"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Graphql_cable_passages.undelivered_reason_name v) ~value:v)
           Graphql_cable_passages.all_of_undelivered_reason)
  in
  let undelivered_typ =
    Schema.obj "PatchbayUndelivered"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null undelivered_reason_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Patchbay_passage.undelivered_count) ->
              Graphql_cable_passages.undelivered_reason_of u.reason)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Patchbay_passage.undelivered_count) ->
              u.lines)
        ; Schema.field "lastAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Patchbay_passage.undelivered_count) ->
              u.newest_at)
        ]
  in
  let switch_branch_typ =
    Schema.obj "PatchbaySwitchBranch"
      ~fields:
        [ Schema.field "branch"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Graphql_patch_view.switch_branch_view) -> b.Graphql_patch_view.branch)
        ; Schema.field "whenFilter"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Graphql_patch_view.switch_branch_view) -> b.Graphql_patch_view.branch_filter)
        ]
  in
  let model_seat_typ =
    Schema.obj "PatchbayModelSeat"
      ~fields:
        [ Schema.field "order" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (s : Patchbay_panel.model) -> s.order)
        ; Schema.field "instructions" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (s : Patchbay_panel.model) -> s.instructions)
        ; Schema.field "webTools" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (s : Patchbay_panel.model) -> s.web_tools)
        ; Schema.field "maxOutputTokens" ~typ:Schema.int ~args:Arg.[]
            ~resolve:(fun _ (s : Patchbay_panel.model) -> s.max_output_tokens)
        ; Schema.field "timeoutS" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (s : Patchbay_panel.model) -> s.timeout_s)
        ]
  in
  let utility_typ =
    Schema.obj "PatchbayUtility"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Graphql_patch_view.utility_view) -> u.Graphql_patch_view.utility_id)
        ; Schema.field "kind"
            ~typ:(Schema.non_null utility_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Graphql_patch_view.utility_view) -> u.Graphql_patch_view.utility_kind)
        ; Schema.field "panelPreset"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (u : Graphql_patch_view.utility_view) -> u.Graphql_patch_view.panel_preset)
        ; Schema.field "minAnswered"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (u : Graphql_patch_view.utility_view) -> u.min_answered)
        ; Schema.field "modelSeat" ~typ:model_seat_typ ~args:Arg.[]
            ~resolve:(fun _ (u : Graphql_patch_view.utility_view) -> u.model_seat)
        ; Schema.field "gate"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (u : Graphql_patch_view.utility_view) -> u.Graphql_patch_view.utility_gate)
        ; Schema.field "branches"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null switch_branch_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (u : Graphql_patch_view.utility_view) -> u.Graphql_patch_view.branches)
        ]
  in
  let cable_turn_typ =
    Schema.obj "PatchbayCableTurn"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Patchbay_passage.turn) -> t.worker)
        ; Schema.field "startedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Patchbay_passage.turn) -> t.started_at)
        ]
  in
  let cable_waiting_typ =
    Schema.obj "PatchbayCableWaiting"
      ~fields:
        [ Schema.field "rowCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (w : Graphql_cable_passages.cable_waiting_view) -> w.Graphql_cable_passages.waiting_rows)
        ; Schema.field "oldestAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (w : Graphql_cable_passages.cable_waiting_view) -> w.Graphql_cable_passages.waiting_oldest_at)
        ; Schema.field "turns"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null cable_turn_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (w : Graphql_cable_passages.cable_waiting_view) -> w.Graphql_cable_passages.waiting_turns)
        ]
  in
  let cable_delivery_slot_typ =
    Schema.obj "PatchbayCableDeliverySlot"
      ~fields:
        [ Schema.field "startsAt"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Patchbay_passage.delivery_slot) -> s.slot_starts_at)
        ; Schema.field "deliveredCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Patchbay_passage.delivery_slot) -> s.slot_delivered)
        ]
  in
  let cable_passage_typ =
    Schema.obj "PatchbayCablePassage"
      ~fields:
        [ Schema.field "undelivered"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null undelivered_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_cable_passages.cable_passage_view) -> p.Graphql_cable_passages.undelivered)
        ; Schema.field "waiting"
            ~typ:cable_waiting_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_cable_passages.cable_passage_view) -> p.Graphql_cable_passages.cable_waiting)
        ; Schema.field "recentDeliveries"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null cable_delivery_slot_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_cable_passages.cable_passage_view) -> p.Graphql_cable_passages.recent_deliveries)
        ]
  in
  let cable_typ =
    Schema.obj "PatchbayCable"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) -> c.Graphql_patch_view.cable_view_id)
        ; Schema.field "fromJack"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) ->
              Patchbay_first_class.out_jack_to_string c.Graphql_patch_view.from_jack)
        ; Schema.field "fromJackProduced"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) -> c.Graphql_patch_view.from_jack_produced)
        ; Schema.field "toJack"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) ->
              Patchbay_first_class.in_jack_to_string c.Graphql_patch_view.to_jack)
        ; Schema.field "wake"
            ~typ:(Schema.non_null wake_mode_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) -> c.Graphql_patch_view.cable_wake)
        ; Schema.field "whenFilter"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) -> c.Graphql_patch_view.when_filter)
        ; Schema.field "excludeActor"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) -> c.Graphql_patch_view.cable_exclude_actor)
          (* Null is every member of the group. *)
        ; Schema.field "members"
            ~typ:(Schema.list (Schema.non_null Schema.string))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) -> c.Graphql_patch_view.cable_members)
        ; Schema.field "gate"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) -> c.Graphql_patch_view.cable_gate)
          (* The editor writes the patch back from these fields, so an answer
             cable's reviewer and a tool cable's judge must reach it or a save
             would drop them. *)
        ; Schema.field "review"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) ->
              Option.map Patchbay_first_class.slug_to_string
                (Patchbay_first_class.connector_review c.Graphql_patch_view.from_jack))
        ; Schema.field "judge"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) ->
              Option.map Patchbay_first_class.slug_to_string
                (Patchbay_first_class.tool_judge c.Graphql_patch_view.from_jack))
        ; Schema.field "lastSubjectKey"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) -> c.Graphql_patch_view.last_subject_key)
        ; Schema.field "lastFiredAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) -> c.Graphql_patch_view.last_fired_at)
        ; Schema.field "passage"
            ~typ:cable_passage_typ
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.cable_view) -> c.Graphql_patch_view.cable_passage)
        ]
  in
  let string_list_typ =
    Schema.non_null (Schema.list (Schema.non_null Schema.string))
  in
  let bay_pin_typ =
    Schema.obj "PatchbayBayPin"
      ~fields:
        [ Schema.field "bayId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Graphql_patch_view.bay_pin_view) -> b.Graphql_patch_view.pin_id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Graphql_patch_view.bay_pin_view) -> b.Graphql_patch_view.pin_title)
        ; Schema.field "modules"
            ~typ:string_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (b : Graphql_patch_view.bay_pin_view) -> b.Graphql_patch_view.pin_modules)
        ]
  in
  let module_kind_typ =
    Schema.enum "PatchbayModuleKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Graphql_patch_view.module_kind_name v) ~value:v)
           Graphql_patch_view.all_of_module_kind)
  in
  let cable_geometry_typ =
    Schema.enum "PatchbayCableGeometry"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Graphql_patch_view.cable_geometry_name v) ~value:v)
           Graphql_patch_view.all_of_cable_geometry)
  in
  let placed_module_typ =
    Schema.obj "PatchbayPlacedModule"
      ~fields:
        [ Schema.field "address"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Graphql_patch_view.placed_module_view) -> m.Graphql_patch_view.address)
        ; Schema.field "kind"
            ~typ:(Schema.non_null module_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Graphql_patch_view.placed_module_view) -> m.Graphql_patch_view.module_kind)
        ; Schema.field "slotIndex"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Graphql_patch_view.placed_module_view) -> m.Graphql_patch_view.slot_index)
        ]
  in
  let stage_bay_typ =
    Schema.obj "PatchbayStageBay"
      ~fields:
        [ Schema.field "index"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Graphql_patch_view.stage_bay_view) -> b.Graphql_patch_view.bay_index)
        ; Schema.field "bayId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Graphql_patch_view.stage_bay_view) -> b.Graphql_patch_view.bay_id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Graphql_patch_view.stage_bay_view) -> b.Graphql_patch_view.bay_title)
        ; Schema.field "pinned"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Graphql_patch_view.stage_bay_view) -> b.Graphql_patch_view.pinned)
        ; Schema.field "modules"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null placed_module_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (b : Graphql_patch_view.stage_bay_view) -> b.Graphql_patch_view.bay_modules)
        ]
  in
  let routed_cable_typ =
    Schema.obj "PatchbayRoutedCable"
      ~fields:
        [ Schema.field "cableId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.routed_cable_view) -> c.Graphql_patch_view.routed_cable_id)
        ; Schema.field "geometry"
            ~typ:(Schema.non_null cable_geometry_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.routed_cable_view) -> c.Graphql_patch_view.geometry)
        ; Schema.field "fromBay"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.routed_cable_view) -> c.Graphql_patch_view.from_bay)
        ; Schema.field "fromSlot"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.routed_cable_view) -> c.Graphql_patch_view.from_slot)
        ; Schema.field "toBay"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.routed_cable_view) -> c.Graphql_patch_view.to_bay)
        ; Schema.field "toSlot"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patch_view.routed_cable_view) -> c.Graphql_patch_view.to_slot)
        ]
  in
  let rack_layout_typ =
    Schema.obj "PatchbayRackLayout"
      ~fields:
        [ Schema.field "bays"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null stage_bay_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : Graphql_patch_view.rack_layout_view) -> l.Graphql_patch_view.stage_bays)
        ; Schema.field "cables"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null routed_cable_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (l : Graphql_patch_view.rack_layout_view) -> l.Graphql_patch_view.routed_cables)
        ]
  in
  let loop_step_typ =
    Schema.obj "PatchbayLoopStep"
      ~fields:
        [ Schema.field "patchId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (step : Patchbay_loop.step) -> step.patch_id)
        ; Schema.field "cableId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (step : Patchbay_loop.step) -> step.cable_id)
        ; Schema.field "keeperName"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (step : Patchbay_loop.step) ->
              (* The Keeper whose turn the delivery opens. An action, a new
                 reading, a deliberation and a walk open no turn. *)
              match step.receiver with
              | Patchbay_loop.Turn keeper_name -> Some keeper_name
              | Patchbay_loop.Action
                  { run_id = _; installation_id = _; action_id = _ }
              | Patchbay_loop.Refresh { run_id = _; installation_id = _ }
              | Patchbay_loop.Deliberation _
              | Patchbay_loop.Walk { patch_id = _; walk_id = _ } ->
                  None)
        ]
  in
  let policy_typ =
    Schema.obj "PatchbayOutsideTextRule"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : string Outside_text_laws.rule) -> r.rule_keeper)
        ; Schema.field "writers"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : string Outside_text_laws.rule) ->
              List.map Outside_text_vocabulary.standing r.rule_writers)
        ; Schema.field "ask"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : string Outside_text_laws.rule) ->
              List.map Outside_text_vocabulary.effect_name r.rule_ask)
        ]
  in
  (* The walk declaration. The walk store holds the results of its runs. *)
  let walk_typ =
    Schema.obj "PatchbayWalk"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : Patchbay_walks.walk) ->
              Patchbay_first_class.slug_to_string w.id)
        ; Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : Patchbay_walks.walk) -> w.keeper)
        ; Schema.field "tools"
            ~typ:string_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (w : Patchbay_walks.walk) ->
              List.map Patchbay_walks.walk_tool_name w.tools)
        ; Schema.field "memory"
            ~doc:
              "The value of the walk's memory key: none or digest. A client \
               that writes the patch back writes it as read."
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : Patchbay_walks.walk) ->
              Patchbay_walks.memory_name w.memory)
        ; Schema.field "review"
            ~doc:
              "The id of the walk that reviews this walk's answers; null \
               when it names none. A client that writes the patch back \
               writes it as read: a walk saved without it is no longer \
               reviewed."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (w : Patchbay_walks.walk) ->
              Option.map Patchbay_first_class.slug_to_string w.review)
        ; Schema.field "sites"
            ~doc:
              "The hosts the walk may open in the browser; empty when it names \
               none. A client that writes the patch back writes them as read."
            ~typ:string_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (w : Patchbay_walks.walk) ->
              List.map Url_host.to_string w.sites)
        ; Schema.field "runtime"
            ~doc:
              "The model order the walk runs on, by the name a Keeper is \
               assigned one; null when it runs on its host's. A client that \
               writes the patch back writes it as read."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (w : Patchbay_walks.walk) -> w.runtime)
        ; Schema.field "instructions"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : Patchbay_walks.walk) -> w.instructions)
        ]
  in
  let judge_typ =
    Schema.obj "PatchbayJudge"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (j : Patchbay_judges.judge) ->
              Patchbay_first_class.slug_to_string j.id)
        ; Schema.field "order"
            ~doc:
              "The model order whose models are asked; null when the judge asks \
               the default order. A client that writes the patch back writes it \
               as read."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (j : Patchbay_judges.judge) -> j.order)
        ; Schema.field "instructions"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (j : Patchbay_judges.judge) -> j.instructions)
        ]
  in
  (* A patch is editable when savePatch would accept it back unchanged from
     its reader. *)
  let editable_field (doc_of : _ -> Patchbay_toml.patch_doc) =
    Schema.field "editable"
      ~typ:(Schema.non_null Schema.bool)
      ~args:Arg.[]
      ~resolve:(fun info source ->
        match patch_writer info.ctx with
        | None -> false
        | Some caller ->
            let doc = doc_of source in
            Result.is_ok
              (Patchbay_toml.authorize_write
                 ~receiver:Patchbay_keeper_delivery.keeper_receiver ~caller
                 ~existing:(Some doc) ~candidate:doc))
  in
  let deletable_field (doc_of : _ -> Patchbay_toml.patch_doc) =
    Schema.field "deletable"
      ~typ:(Schema.non_null Schema.bool)
      ~args:Arg.[]
      ~resolve:(fun info source ->
        match patch_deleter info.ctx with
        | None -> false
        | Some caller ->
            Result.is_ok (Patchbay_toml.authorize_delete ~caller ~existing:(doc_of source)))
  in
  let authority_typ : (ctx, [ `PatchbayPatchAuthority ]) Schema.abstract_typ =
    Schema.interface "PatchbayPatchAuthority" ~fields:(fun _ ->
        [ Schema.abstract_field "editable"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
        ; Schema.abstract_field "deletable"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
        ])
  in
  let as_operator_patch =
    Schema.add_type authority_typ
      (Schema.obj "PatchbayOperatorPatch" ~fields:[ editable_field Fun.id; deletable_field Fun.id ])
  in
  let as_shared_patch =
    Schema.add_type authority_typ
      (Schema.obj "PatchbaySharedPatch" ~fields:[ editable_field Fun.id; deletable_field Fun.id ])
  in
  let as_owned_patch =
    Schema.add_type authority_typ
      (Schema.obj "PatchbayOwnedPatch"
         ~fields:
           [ editable_field snd
           ; deletable_field snd
           ; Schema.field "owner"
               ~doc:"The account id of the person the patch belongs to."
               ~typ:(Schema.non_null Schema.string)
               ~args:Arg.[]
               ~resolve:(fun _ ((owner : Patchbay_toml.Owner.t), (_ : Patchbay_toml.patch_doc)) ->
                 Patchbay_toml.Owner.to_string owner)
           ; Schema.field "mine"
               ~doc:"The reader owns the patch. False for a reader who cannot save patches."
               ~typ:(Schema.non_null Schema.bool)
               ~args:Arg.[]
               ~resolve:(fun info ((owner : Patchbay_toml.Owner.t), (_ : Patchbay_toml.patch_doc)) ->
                 match patch_writer info.ctx with
                 | Some (Patchbay_toml.Operator me | Patchbay_toml.Person me) ->
                     Patchbay_toml.Owner.equal me owner
                 | Some Patchbay_toml.Service | None -> false)
           ])
  in
  let patch_typ =
    Schema.obj "PatchbayPatch"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.patch_id)
        ; Schema.field "revision"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) ->
              Agent_core_sha256.to_hex
                (Patch_store.revision_of_canonical_toml p.Graphql_patch_view.toml))
        ; Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.patch_name)
        ; Schema.field "description"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.patch_description)
        ; Schema.field "enabled"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.patch_enabled)
        ; Schema.field "authority"
            ~typ:(Schema.non_null authority_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) ->
              match p.Graphql_patch_view.patch_doc.authority with
              | Patchbay_toml.Operator_authority -> as_operator_patch p.Graphql_patch_view.patch_doc
              | Patchbay_toml.Owned owner -> as_owned_patch (owner, p.Graphql_patch_view.patch_doc)
              | Patchbay_toml.Shared -> as_shared_patch p.Graphql_patch_view.patch_doc)
        ; Schema.field "toml"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.toml)
        ; Schema.field "utilities"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null utility_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.utilities)
        ; Schema.field "walks"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null walk_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.walks)
        ; Schema.field "judges"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null judge_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) ->
              p.Graphql_patch_view.patch_doc.judges)
        ; Schema.field "outsideText"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null policy_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.patch_doc.outside_text)
        ; Schema.field "cables"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null cable_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.cables)
        ; Schema.field "archetype"
            ~typ:lane_archetype_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.archetype)
        ; Schema.field "cover"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.cover)
        ; Schema.field "mounted"
            ~typ:string_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.mounted)
        ; Schema.field "bays"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null bay_pin_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.bays)
        ; Schema.io_field "layout"
            ~typ:rack_layout_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) ->
              p.Graphql_patch_view.layout
              |> Result.map Option.some
              |> Result.map_error Gql_field_error.failed)
        ; Schema.field "selfRunningLoop"
            ~typ:(Schema.list (Schema.non_null loop_step_typ))
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p.Graphql_patch_view.self_running_loop)
        ]
  in
  let template_group_typ =
    let text name get =
      Schema.field name
        ~typ:(Schema.non_null Schema.string)
        ~args:Arg.[]
        ~resolve:(fun _ (g : Keeper_group_config.t) -> get g)
    in
    let texts name get =
      Schema.field name
        ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
        ~args:Arg.[]
        ~resolve:(fun _ (g : Keeper_group_config.t) -> get g)
    in
    Schema.obj "PatchbayTemplateGroup"
      ~doc:"A group file a patch template carries, as it would be saved."
      ~fields:
        [ text "id" (fun g -> Patchbay_first_class.slug_to_string g.id)
        ; text "name" (fun g -> g.name)
        ; text "description" (fun g -> g.description)
        ; text "instructions" (fun g -> g.instructions)
        ; texts "goals" (fun g -> g.goals)
        ; texts "requiredIdentities" (fun g -> g.required_identities)
        ; Schema.field "checks"
            ~doc:"The checks this group file defines, in file order. A template ships them without harnessSha256."
            ~typ:group_check_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (g : Keeper_group_config.t) -> g.checks)
        ]
  in
  let template_category_typ =
    Schema.enum "PatchbayTemplateCategory"
      ~doc:"The section of the template menu that lists a template."
      ~values:
        (List.map
           (fun v -> Schema.enum_value (template_category_name v) ~value:v)
           Patchbay_template_card.all_of_category)
  in
  let template_output_binding_typ =
    Schema.enum "PatchbayTemplateOutputBinding"
      ~doc:"Where a template's Lane Add-on outputs come from when it is applied."
      ~values:
        (List.map
           (fun v -> Schema.enum_value (template_output_binding_name v) ~value:v)
           Patchbay_template_card.all_of_output_binding)
  in
  let template_card_typ =
    Schema.obj "PatchbayTemplateCard"
      ~doc:"The card a folder template carries in card.toml for the dashboard's template menu."
      ~fields:
        [ Schema.field "order"
            ~doc:"The template's place in the menu, smaller first. Cards with the same order go by template id."
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Patchbay_template_card.t) -> c.order)
        ; Schema.field "category"
            ~typ:(Schema.non_null template_category_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Patchbay_template_card.t) -> c.category)
        ; Schema.field "shortLabel"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Patchbay_template_card.t) -> c.short_label)
        ; Schema.field "summary"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Patchbay_template_card.t) -> c.summary)
        ; Schema.field "outputBinding"
            ~typ:template_output_binding_typ
            ~args:Arg.[]
            ~resolve:(fun _ (c : Patchbay_template_card.t) -> c.output_binding)
        ]
  in
  let template_typ =
    Schema.obj "PatchbayTemplate"
      ~fields:
        [ Schema.field "templateId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Graphql_patch_view.template_view) -> t.Graphql_patch_view.template_id)
        ; Schema.field "patch"
            ~typ:(Schema.non_null patch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Graphql_patch_view.template_view) -> t.Graphql_patch_view.template_patch)
        ; Schema.field "groups"
            ~doc:
              "The groups a folder template carries in groups/<id>.toml, sorted by id. Empty for a template that is a patch alone. Applying the template creates a carried group the workspace does not have and uses one it has as it is."
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null template_group_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (t : Graphql_patch_view.template_view) -> t.Graphql_patch_view.template_groups)
        ; Schema.field "card"
            ~doc:
              "The folder's card.toml. Null for a template that is a patch alone."
            ~typ:template_card_typ
            ~args:Arg.[]
            ~resolve:(fun _ (t : Graphql_patch_view.template_view) -> t.Graphql_patch_view.template_card)
        ]
  in
  let tool_category_typ =
    Schema.enum "PatchbayToolCategory"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (tool_category_name v) ~value:v)
           Offered_jacks.all_of_tool_category)
  in
  let tool_port_typ =
    Schema.obj "PatchbayToolPort"
      ~fields:
        [ Schema.field "toolName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Offered_jacks.tool_port_view) -> t.tool_name)
        ; Schema.field "category"
            ~typ:(Schema.non_null tool_category_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (t : Offered_jacks.tool_port_view) -> t.category)
        ; Schema.field "outPorts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (t : Offered_jacks.tool_port_view) -> t.tool_out_ports)
        ]
  in
  let addon_port_typ =
    Schema.obj "PatchbayAddonPort"
      ~fields:
        [ Schema.field "runId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Offered_jacks.addon_port_view) -> a.run_id)
        ; Schema.field "installationId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Offered_jacks.addon_port_view) -> a.installation_id)
        ; Schema.field "enabled"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Offered_jacks.addon_port_view) -> a.addon_enabled)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (a : Offered_jacks.addon_port_view) -> a.addon_title)
        ; Schema.field "outputs"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : Offered_jacks.addon_port_view) -> a.outputs)
        ; Schema.field "actions"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : Offered_jacks.addon_port_view) -> a.actions)
        ; Schema.field "inPorts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : Offered_jacks.addon_port_view) -> a.addon_in_ports)
        ; Schema.field "outPorts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (a : Offered_jacks.addon_port_view) -> a.addon_out_ports)
        ; Schema.field "outJacks"
            ~typ:out_jack_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (a : Offered_jacks.addon_port_view) -> a.addon_out_jacks)
        ]
  in
  let goal_throughput_typ =
    Schema.obj "PatchbayGoalThroughput"
      ~fields:
        [ Schema.field "linkedGoalIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (t : Graphql_patchbay_snapshot.goal_throughput_view) -> t.Graphql_patchbay_snapshot.linked_goal_ids)
        ]
  in
  let passage_record_typ =
    Schema.obj "PatchbayPassageRecord"
      ~fields:
        [ Schema.field "readError"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_patchbay_snapshot.passage_record_view) -> r.Graphql_patchbay_snapshot.passage_read_error)
        ; Schema.field "oldestAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_patchbay_snapshot.passage_record_view) -> r.Graphql_patchbay_snapshot.passage_oldest_at)
        ; Schema.field "unreadableLineCount"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_patchbay_snapshot.passage_record_view) ->
              r.Graphql_patchbay_snapshot.passage_unreadable_lines)
        ; Schema.field "unreadQueues"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_patchbay_snapshot.passage_record_view) ->
              r.Graphql_patchbay_snapshot.passage_unread_queues)
        ]
  in
  let snapshot_typ =
    Schema.obj "PatchbaySnapshot"
      ~fields:
        [ Schema.field "groups"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null group_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.groups)
        ; Schema.field "refusedGroups"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null refused_file_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.refused_groups)
        ; Schema.field "unresolvedKeepers"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null unresolved_keeper_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.unresolved_keepers)
        ; Schema.field "patches"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null patch_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.patches)
        ; Schema.field "refusedPatches"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null refused_file_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.refused_patches)
        ; Schema.field "shutGuestPaths"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null shut_guest_path_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.shut_guest_paths)
        ; Schema.field "templates"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null template_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.templates)
        ; Schema.field "refusedTemplates"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null refused_file_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.refused_templates)
        ; Schema.field "availableTools"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null tool_port_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.available_tools)
        ; Schema.field "availableAddons"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null addon_port_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.available_addons)
        ; Schema.field "outJacks"
            ~typ:out_jack_list_typ
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.out_jacks)
        ; local_signals
        ; Schema.field "goalThroughput"
            ~typ:(Schema.non_null goal_throughput_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.goal_throughput)
        ; Schema.field "configuredKeeperNames"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.configured_keeper_names)
        ; Schema.field "outsideTextWriters"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Graphql_patchbay_snapshot.snapshot_view) ->
              List.map Outside_text_vocabulary.standing Outside_text_vocabulary.standings)
        ; Schema.field "outsideTextEffects"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Graphql_patchbay_snapshot.snapshot_view) ->
              List.map Outside_text_vocabulary.effect_name Outside_text_vocabulary.askable_effects)
        ; Schema.field "outsideTextReadable"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.outside_text_readable)
        ; Schema.field "outsideTextProblems"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.outside_text_problems)
        ; Schema.field "walkToolNames"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.walk_tool_names)
        ; Schema.field "walkSiteToolNames"
            ~doc:
              "Those of walkToolNames that open only the sites a walk names. A \
               walk that has one names at least one site."
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (_ : Graphql_patchbay_snapshot.snapshot_view) ->
              Patchbay_walks.site_tool_names)
        ; Schema.field "walkMemoryNames"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.walk_memory_names)
        ; Schema.field "walkHostKeeperNames"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.walk_host_keeper_names)
        ; Schema.field "aiCoverAvailable"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.ai_cover_available)
        ; Schema.field "passageRecord"
            ~typ:(Schema.non_null passage_record_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Graphql_patchbay_snapshot.snapshot_view) -> s.Graphql_patchbay_snapshot.passage_record)
        ]
  in
  (* Mutation union member object types *)
  let save_patch_success_typ =
    Schema.obj "SavePatchSuccess"
      ~fields:
        [ Schema.field "patch"
            ~typ:(Schema.non_null patch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Graphql_patch_view.patch_view) -> p)
        ]
  in
  let patch_revision_conflict_typ =
    Schema.obj "PatchRevisionConflict"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let patch_validation_failure_typ =
    Schema.obj "PatchValidationFailure"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let patch_authority_denied_typ =
    Schema.obj "PatchAuthorityDenied"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let save_patch_result_typ : (ctx, [ `SavePatchResult ]) Schema.abstract_typ =
    Schema.union "SavePatchResult"
  in
  let save_patch_as_success =
    Schema.add_type save_patch_result_typ save_patch_success_typ
  in
  let save_patch_as_revision_conflict =
    Schema.add_type save_patch_result_typ patch_revision_conflict_typ
  in
  let save_patch_as_validation_failure =
    Schema.add_type save_patch_result_typ patch_validation_failure_typ
  in
  let save_patch_as_authority_denied =
    Schema.add_type save_patch_result_typ patch_authority_denied_typ
  in
  let walk_law_typ =
    Schema.enum "PatchbayWalkLaw"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Graphql_patch_edits.walk_law_name v) ~value:v)
           Graphql_patch_edits.all_of_walk_law)
  in
  let walk_refusal_typ =
    Schema.obj "PatchbayWalkRefusal"
      ~doc:
        "One wiring law an enabled patch breaks. It is about a walk of the \
         patch (walk) or about the cables the patch plugs into the connector \
         or tool jacks of a Keeper (keeper): one of the two is set."
      ~fields:
        [ Schema.field "law"
            ~typ:(Schema.non_null walk_law_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_patch_edits.walk_refusal_view) -> r.Graphql_patch_edits.law)
        ; Schema.field "walk"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_patch_edits.walk_refusal_view) -> r.Graphql_patch_edits.refused_walk)
        ; Schema.field "keeper"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Graphql_patch_edits.walk_refusal_view) -> r.Graphql_patch_edits.refused_keeper)
        ]
  in
  let patch_walk_law_failure_typ =
    Schema.obj "PatchWalkLawFailure"
      ~doc:
        "The patch is enabled and breaks the wiring laws. Nothing was written. \
         A patch that is switched off is saved without this check."
      ~fields:
        [ Schema.field "refusals"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null walk_refusal_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (refusals : Patchbay_wiring.refusal list) ->
              List.map Graphql_patch_edits.walk_refusal_view refusals)
        ]
  in
  let save_patch_as_walk_law_failure =
    Schema.add_type save_patch_result_typ patch_walk_law_failure_typ
  in
  let patch_already_exists_typ =
    Schema.obj "PatchAlreadyExists"
      ~doc:
        "A save with createOnly found a patch file that already holds the id. \
         Nothing was written."
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let save_patch_as_already_exists =
    Schema.add_type save_patch_result_typ patch_already_exists_typ
  in
  let patch_storage_failure_typ =
    Schema.obj "PatchStorageFailure"
      ~doc:
        "The server's disk failed at one step: creating or reading its \
         configuration directory, locking or reading the patches directory, \
         reading the stored patch file, creating the patches directory, \
         writing the patch file or removing it. The patch file is as it was; \
         a patches directory created before a failed write stays. Steps \
         before the TOML is parsed fail before the request is checked. Only \
         the operator reads the system error; other writers read the step \
         and the patch id."
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let save_patch_as_storage_failure =
    Schema.add_type save_patch_result_typ patch_storage_failure_typ
  in
  let delete_patch_success_typ =
    Schema.obj "DeletePatchSuccess"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let patch_not_found_typ =
    Schema.obj "PatchNotFound"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let delete_patch_result_typ :
      (ctx, [ `DeletePatchResult ]) Schema.abstract_typ =
    Schema.union "DeletePatchResult"
  in
  let delete_patch_as_success =
    Schema.add_type delete_patch_result_typ delete_patch_success_typ
  in
  let delete_patch_as_not_found =
    Schema.add_type delete_patch_result_typ patch_not_found_typ
  in
  let delete_patch_as_authority_denied =
    Schema.add_type delete_patch_result_typ patch_authority_denied_typ
  in
  let delete_patch_as_revision_conflict =
    Schema.add_type delete_patch_result_typ patch_revision_conflict_typ
  in
  let delete_patch_as_validation_failure =
    Schema.add_type delete_patch_result_typ patch_validation_failure_typ
  in
  let delete_patch_as_storage_failure =
    Schema.add_type delete_patch_result_typ patch_storage_failure_typ
  in
  let save_keeper_group_success_typ =
    Schema.obj "SaveKeeperGroupSuccess"
      ~fields:
        [ Schema.field "group"
            ~typ:(Schema.non_null group_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (g : Graphql_patchbay_groups.group_view) -> g)
        ]
  in
  let keeper_group_validation_failure_typ =
    Schema.obj "KeeperGroupValidationFailure"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let save_keeper_group_result_typ :
      (ctx, [ `SaveKeeperGroupResult ]) Schema.abstract_typ =
    Schema.union "SaveKeeperGroupResult"
  in
  let save_group_as_success =
    Schema.add_type save_keeper_group_result_typ save_keeper_group_success_typ
  in
  let save_group_as_validation_failure =
    Schema.add_type save_keeper_group_result_typ
      keeper_group_validation_failure_typ
  in
  let delete_keeper_group_success_typ =
    Schema.obj "DeleteKeeperGroupSuccess"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let keeper_group_not_found_typ =
    Schema.obj "KeeperGroupNotFound"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let group_has_members_typ =
    Schema.obj "GroupHasMembers"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patchbay_groups.group_has_members_view) -> c.Graphql_patchbay_groups.conflict_group_id)
        ; Schema.field "members"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (c : Graphql_patchbay_groups.group_has_members_view) -> c.Graphql_patchbay_groups.conflict_members)
        ]
  in
  let delete_keeper_group_result_typ :
      (ctx, [ `DeleteKeeperGroupResult ]) Schema.abstract_typ =
    Schema.union "DeleteKeeperGroupResult"
  in
  let delete_group_as_success =
    Schema.add_type delete_keeper_group_result_typ
      delete_keeper_group_success_typ
  in
  let delete_group_as_not_found =
    Schema.add_type delete_keeper_group_result_typ keeper_group_not_found_typ
  in
  let delete_group_as_has_members =
    Schema.add_type delete_keeper_group_result_typ group_has_members_typ
  in
  let delete_group_as_validation_failure =
    Schema.add_type delete_keeper_group_result_typ
      keeper_group_validation_failure_typ
  in
  let check_harness_upload_typ =
    Schema.obj "CheckHarnessUpload"
      ~doc:"A harness bundle stored in the config folder, named by the SHA-256 of its bytes."
      ~fields:
        [ Schema.field "sha256"
            ~doc:"The digest a check's harnessSha256 names the bundle by."
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (sha256 : string) -> sha256)
        ]
  in
  let check_run_cancel_typ =
    Schema.enum "CheckRunCancel"
      ~values:
        [ Schema.enum_value "STOP_REQUESTED" ~value:`Stop_requested
            ~doc:"The run was going; masc asked its box to stop it."
        ; Schema.enum_value "ALREADY_ENDED" ~value:`Already_ended
        ; Schema.enum_value "UNKNOWN_RUN" ~value:`Unknown_run
            ~doc:"No check run has this id."
        ]
  in
  let set_keeper_group_success_typ =
    Schema.obj "SetKeeperGroupSuccess"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_patchbay_groups.set_group_success_view) ->
              v.Graphql_patchbay_groups.assigned_keeper_name)
        ; Schema.field "groupId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_patchbay_groups.set_group_success_view) ->
              v.Graphql_patchbay_groups.assigned_group_id)
        ]
  in
  let keeper_profile_not_found_typ =
    Schema.obj "KeeperProfileNotFound"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (keeper_name : string) -> keeper_name)
        ]
  in
  let set_keeper_group_result_typ :
      (ctx, [ `SetKeeperGroupResult ]) Schema.abstract_typ =
    Schema.union "SetKeeperGroupResult"
  in
  let set_group_as_success =
    Schema.add_type set_keeper_group_result_typ set_keeper_group_success_typ
  in
  let set_group_as_not_found =
    Schema.add_type set_keeper_group_result_typ keeper_group_not_found_typ
  in
  let set_group_as_profile_not_found =
    Schema.add_type set_keeper_group_result_typ keeper_profile_not_found_typ
  in
  let set_group_as_validation_failure =
    Schema.add_type set_keeper_group_result_typ
      keeper_group_validation_failure_typ
  in
  let generate_lane_cover_success_typ =
    Schema.obj "GenerateLaneCoverSuccess"
      ~fields:
        [ Schema.field "coverUrl"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_lane_covers.generate_cover_success_view) -> v.Graphql_lane_covers.cover_url)
        ; Schema.field "runtimeId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (v : Graphql_lane_covers.generate_cover_success_view) -> v.Graphql_lane_covers.runtime_id)
        ]
  in
  let lane_cover_generator_unavailable_typ =
    Schema.obj "LaneCoverGeneratorUnavailable"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let lane_cover_validation_failure_typ =
    Schema.obj "LaneCoverValidationFailure"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let generate_lane_cover_result_typ :
      (ctx, [ `GenerateLaneCoverResult ]) Schema.abstract_typ =
    Schema.union "GenerateLaneCoverResult"
  in
  let generate_cover_as_success =
    Schema.add_type generate_lane_cover_result_typ
      generate_lane_cover_success_typ
  in
  let generate_cover_as_unavailable =
    Schema.add_type generate_lane_cover_result_typ
      lane_cover_generator_unavailable_typ
  in
  let generate_cover_as_validation_failure =
    Schema.add_type generate_lane_cover_result_typ
      lane_cover_validation_failure_typ
  in
  let query_field =
    Schema.io_field "patchbay"
      ~typ:(Schema.non_null snapshot_typ)
      ~args:Arg.[]
      ~resolve:(fun info () ->
        match authorize_read info.ctx with
        | Error msg -> Error msg
        | Ok (config, reader, guest_keepers) ->
            Ok
              (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   Graphql_patchbay_snapshot.load_snapshot ~config ~reader ~guest_keepers)))
  in
  let dock_fields =
    Graphql_patchbay_dock.make_fields ~patch_typ
      ~invalid_draft_typ:patch_validation_failure_typ
      ~dock:(fun ctx drop ->
        match authorize_dock ctx with
        | Error msg -> Error msg
        | Ok (config, reader, caller) ->
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                Graphql_patch_edits.dock_patch ~config ~reader ~caller drop))
      ~check_targets:(fun ctx drag ->
        match authorize_dock_targets ctx with
        | Error msg -> Error msg
        | Ok (config, reader, caller) ->
            Ok
              (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   Graphql_patch_edits.dock_targets ~config ~reader ~caller drag)))
  in
  let draft_result_typ : (ctx, [ `PatchbayDraftResult ]) Schema.abstract_typ =
    Schema.union "PatchbayDraftResult"
  in
  let draft_view_typ : (ctx, Graphql_patch_view.patch_view option) Schema.typ =
    Schema.obj "PatchbayDraftView"
      ~doc:"The unsaved document as a patch. It is not stored."
      ~fields:
        [ Schema.field "patch"
            ~typ:(Schema.non_null patch_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (patch : Graphql_patch_view.patch_view) -> patch)
        ]
  in
  let draft_as_view = Schema.add_type draft_result_typ draft_view_typ in
  let draft_as_validation_failure =
    Schema.add_type draft_result_typ patch_validation_failure_typ
  in
  let passage_line_outcome_typ =
    Schema.enum "PatchbayPassageOutcome"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Graphql_cable_passages.passage_line_outcome_name v) ~value:v)
           Graphql_cable_passages.all_of_passage_line_outcome)
  in
  let module Turns = Keeper_patchbay_turns in
  let turn_of (view : Graphql_cable_passages.passage_line_view) = view.turn.latest in
  let passage_line_typ =
    Schema.obj "PatchbayCablePassageLine"
      ~fields:
        [ Schema.field "at"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) -> view.Graphql_cable_passages.passage_line.at)
        ; Schema.field "subjectKey"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) ->
              view.Graphql_cable_passages.passage_line.envelope.subject_key)
        ; Schema.field "patchRevision"
            ~doc:"The editable patch revision used to select this cable. Null if unrecorded."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) ->
              Option.map Agent_core_sha256.to_hex view.passage_line.patch_revision)
        ; Schema.field "verificationId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) ->
              Patchbay_signal.verification_id view.passage_line.envelope)
        ; Schema.field "channelId"
            ~doc:
              "The channel of the post, for a post that called the Keeper's \
               owner. Null for every other event."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) ->
              Graphql_cable_passages.passage_line_channel view.Graphql_cable_passages.passage_line)
        ; Schema.field "keeperName"
            ~doc:
              "The Keeper the line was for. Null when it was for an add-on, or \
               when the patchbay stopped before it chose a Keeper."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) ->
              Graphql_cable_passages.passage_line_keeper view.Graphql_cable_passages.passage_line)
        ; Schema.field "outcome"
            ~typ:(Schema.non_null passage_line_outcome_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) ->
              Graphql_cable_passages.passage_line_outcome_of view.Graphql_cable_passages.passage_line.outcome)
        ; Schema.field "undelivered"
            ~doc:"Why nothing was delivered. Set when outcome is UNDELIVERED."
            ~typ:undelivered_reason_typ
            ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) ->
              Option.map Graphql_cable_passages.undelivered_reason_of
                (Patchbay_passage.undelivered_of_outcome
                   view.Graphql_cable_passages.passage_line.outcome))
        ; Schema.field "refusalDetail"
            ~doc:"What the receiver said when it refused."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) ->
              Graphql_cable_passages.passage_line_refusal view.Graphql_cable_passages.passage_line)
        ; Schema.field "inQueue"
            ~doc:
              "Whether the row this line added is in the Keeper's queue at the \
               time of the call. A row leaves the queue when the turn that \
               took it ends. Null when the line added no row to a Keeper's \
               queue, or that queue was not read."
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) -> view.Graphql_cable_passages.in_queue)
        ; Schema.field "eventRef"
            ~doc:"Reference to the exact trigger event. A subject can have many events."
            ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) ->
              Agent_core_sha256.hex view.passage_line.envelope.event_id)
        ; Schema.field "turnOpenedAt"
            ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ view ->
              match turn_of view with
              | Running { started_at = at; _ } | Finished { opened_at = at; _ } -> Some at
              | Unreadable | Unobserved -> None)
        ; Schema.field "turnClosedAt"
            ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ view ->
              match turn_of view with
              | Finished { closed_at; _ } -> Some closed_at
              | Unreadable | Unobserved | Running _ -> None)
        ; Schema.field "turnCallsUntil"
            ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ view ->
              match turn_of view with
              | Finished { opened_at; closed_at; _ } ->
                  Some (Keeper_turn_log_finished.calls_until ~opened_at ~closed_at)
              | Unreadable | Unobserved | Running _ -> None)
        ; Schema.field "turnRef"
            ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ view ->
              match turn_of view with
              | Finished { turn_ref; _ } -> Some (Ids.Turn_ref.to_string turn_ref)
              | Unreadable | Unobserved | Running _ -> None)
        ; Schema.field "turnOutcome"
            ~typ:outcome_typ ~args:Arg.[]
            ~resolve:(fun _ view ->
              match turn_of view with
              | Finished { outcome; _ } -> Some outcome
              | Unreadable | Unobserved | Running _ -> None)
        ; Schema.field "turnLogUnreadable"
            ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ view ->
              match turn_of view with
              | Unreadable -> true
              | Unobserved | Running _ | Finished _ -> false)
        ; Schema.field "turnHistory" ~typ:history_typ ~args:Arg.[]
            ~resolve:(fun _ (view : Graphql_cable_passages.passage_line_view) -> view.turn.history)
        ]
  in
  let passage_lines_typ =
    Schema.obj "PatchbayCablePassageLines"
      ~fields:
        [ Schema.field "newest"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null passage_line_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (lines : Graphql_cable_passages.cable_lines_view) -> lines.Graphql_cable_passages.newest_lines)
        ; Schema.field "total"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (lines : Graphql_cable_passages.cable_lines_view) -> lines.Graphql_cable_passages.lines_total)
        ; Schema.field "currentCursor" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (lines : Graphql_cable_passages.cable_lines_view) -> lines.current_cursor)
        ; Schema.field "nextCursor" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ (lines : Graphql_cable_passages.cable_lines_view) -> lines.next_cursor)
        ; Schema.field "waiting"
            ~doc:
              "The rows the cable added that are in a Keeper's queue at the \
               time of the call, lines older than `newest` included. Null \
               when a queue or the day file that names a row was not read."
            ~typ:cable_waiting_typ
            ~args:Arg.[]
            ~resolve:(fun _ (lines : Graphql_cable_passages.cable_lines_view) -> lines.Graphql_cable_passages.lines_waiting)
        ; Schema.field "pinnedKeeperReadable"
            ~doc:"A pinned comparison still belongs to this cable and the viewer can read that Keeper's private turns."
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[arg "keeperName" ~typ:string]
            ~resolve:(fun info (lines : Graphql_cable_passages.cable_lines_view) -> function
              | None -> false
              | Some keeper ->
                  Keeper_config.validate_name keeper
                  && List.mem keeper lines.delivery_keepers
                  && reads_keeper info.ctx keeper)
        ; Schema.field "unreadQueues"
            ~doc:
              "The Keepers the cable added a row for whose queue was not read."
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (lines : Graphql_cable_passages.cable_lines_view) ->
              lines.Graphql_cable_passages.lines_unread_queues)
        ]
  in
  let passage_lines_unreadable_typ =
    Schema.obj "PatchbayCablePassageLinesUnreadable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let passage_lines_result_typ :
      (ctx, [ `PatchbayCablePassageLinesResult ]) Schema.abstract_typ =
    Schema.union "PatchbayCablePassageLinesResult"
  in
  let passage_lines_as_lines =
    Schema.add_type passage_lines_result_typ passage_lines_typ
  in
  let passage_lines_as_unreadable =
    Schema.add_type passage_lines_result_typ passage_lines_unreadable_typ
  in
  let page_input =
    let outcome =
      Arg.enum "PatchbayPassageOutcome"
        ~values:(List.map (fun v -> Schema.enum_value
            (Graphql_cable_passages.passage_line_outcome_name v) ~value:v)
            Graphql_cable_passages.all_of_passage_line_outcome)
    in
    Arg.obj "PatchbayPassagePageInput"
      ~fields:Arg.[ arg "cursor" ~typ:string; arg "outcome" ~typ:outcome
                  ; arg "search" ~typ:string; arg "since" ~typ:float; arg "until" ~typ:float ]
      ~coerce:(fun cursor outcome search since until ->
        { Graphql_cable_passages.cursor; outcome; search; since; until })
  in
  let earlier_input =
    Arg.obj "PatchbayEarlierTurnsInput"
      ~fields:Arg.[ arg "before" ~typ:(non_null string); arg "keeperName" ~typ:(non_null string) ]
      ~coerce:(fun before keeper -> before, keeper)
  in
  let cable_passages_field =
    Schema.io_field "patchbayCablePassages"
      ~doc:
        "The newest lines the passage record holds for one cable's two jacks. \
         Use readTurns for the latest turn on each line, or historyForEvent \
         for one event's receiving turns. Explicit readTurns=false disables both."
      ~typ:(Schema.non_null passage_lines_result_typ)
      ~args:
        Arg.
          [ arg "patchId" ~typ:(non_null string)
          ; arg "cableId" ~typ:(non_null string)
          ; arg "fromJack" ~typ:(non_null string)
          ; arg "toJack" ~typ:(non_null string)
          ; arg "limit" ~typ:(non_null int)
          ; arg "readTurns" ~typ:bool
          ; arg "historyForEvent" ~typ:string
          ; arg "page" ~typ:page_input
          ; arg "earlier" ~typ:earlier_input
          ]
      ~resolve:(fun info () patch_id cable_id from_jack to_jack limit read_turns history_for_event page earlier ->
        if limit < 1 then Error (Gql_field_error.Failed "limit must be at least 1")
        else
          match authorize_cable_passages info.ctx with
          | Error err -> Error err
          | Ok (config, access) -> (
              let open Result.Syntax in
              let* () =
                match page with
                | Some { since = Some a; until = Some b; _ } when a >= b ->
                    Error (Gql_field_error.Failed "since must be before until")
                | None | Some _ -> Ok ()
              in
              let* selection =
                match read_turns, history_for_event with
                | Some false, _ | None, None -> Ok Turns.Skip
                | Some true, None -> Ok Turns.Latest
                | (Some true | None), Some reference ->
                    (match Agent_core_sha256.of_hex reference with
                     | Ok event ->
                         (match earlier with
                          | None -> Ok (Turns.For_event event)
                          | Some (before, keeper) -> Ok (Turns.Earlier {event; before; keeper}))
                     | Error _ -> Error (Gql_field_error.Failed "historyForEvent must be an eventRef"))
              in
              let reads_keeper = reads_keeper info.ctx in
              match Patchbay_first_class.parse_out_jack from_jack with
              | Error detail ->
                  Error (Gql_field_error.Failed ("invalid fromJack: " ^ detail))
              | Ok from_end -> (
                  match Patchbay_first_class.parse_in_jack to_jack with
                  | Error detail ->
                      Error (Gql_field_error.Failed ("invalid toJack: " ^ detail))
                  | Ok to_end ->
                      let ends = { Patchbay_signal.from_end; to_end } in
                      Ok
                        (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                           (fun () ->
                             let sanitize =
                               Graphql_refused_files.sanitize_host_paths ~base_path:config.base_path
                                 ~config_root:(Patch_store.config_root_of config) ~access
                             in
                             match
                               Graphql_cable_passages.view_cable_lines ~config ~reads_keeper ~page ~selection ~patch_id ~cable_id
                                 ~ends ~limit
                             with
                             | Ok lines ->
                                 passage_lines_as_lines
                                   {
                                     lines with
                                     Graphql_cable_passages.newest_lines =
                                       List.map
                                         (fun (view : Graphql_cable_passages.passage_line_view) ->
                                           {
                                             view with
                                             Graphql_cable_passages.passage_line =
                                               Graphql_cable_passages.passage_line_for_reader
                                                 ~sanitize view.Graphql_cable_passages.passage_line;
                                           })
                                         lines.Graphql_cable_passages.newest_lines;
                                   }
                             | Error detail ->
                                 passage_lines_as_unreadable (sanitize detail))))))
  in
  let draft_field =
    Schema.io_field "patchbayDraft"
      ~doc:
        "The editor's unsaved patch document as a patch, with its cards on \
         their stages and its cables routed. Nothing is stored."
      ~typ:(Schema.non_null draft_result_typ)
      ~args:
        Arg.
          [ arg "patchId" ~typ:(non_null string)
          ; arg "toml" ~typ:(non_null string)
          ]
      ~resolve:(fun info () patch_id toml ->
        match authorize_draft info.ctx with
        | Error msg -> Error msg
        | Ok (config, lane_reader) ->
            Ok
              (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   match
                     Graphql_patch_edits.view_draft ~config ~reader:lane_reader
                       ~caller:(patch_writer info.ctx)
                       { Graphql_patchbay_dock.patch_id; toml }
                   with
                   | Ok patch -> draft_as_view patch
                   | Error reason -> draft_as_validation_failure reason)))
  in
  let reseat_field =
    Schema.io_field "patchbayReseat"
      ~doc:
        "The editor's unsaved patch document with another module in a seat it \
         names: every cable end, mounted entry, bay pin and filter that named \
         the seat names the occupant. Both are module addresses, such \
         as keeper:coordinator. Nothing is stored."
      ~typ:(Schema.non_null draft_result_typ)
      ~args:
        Arg.
          [ arg "patchId" ~typ:(non_null string)
          ; arg "toml" ~typ:(non_null string)
          ; arg "seat" ~typ:(non_null string)
          ; arg "occupant" ~typ:(non_null string)
          ]
      ~resolve:(fun info () patch_id toml seat occupant ->
        match authorize_reseat info.ctx with
        | Error msg -> Error msg
        | Ok (config, lane_reader) ->
            Ok
              (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   match
                     Graphql_patch_edits.reseat_draft ~config ~reader:lane_reader
                       ~caller:(patch_writer info.ctx)
                       ~seat ~occupant { Graphql_patchbay_dock.patch_id; toml }
                   with
                   | Ok patch -> draft_as_view patch
                   | Error reason -> draft_as_validation_failure reason)))
  in
  (* The revision a save or a deletion was made from. *)
  let revision_read = function
    | None -> Ok None
    | Some text -> (
        match Agent_core_sha256.of_hex text with
        | Ok revision -> Ok (Some revision)
        | Error (_ : Agent_core_sha256.hex_error) ->
            Error "expectedRevision must be 64 lowercase hex characters")
  in
  let mutation_fields =
    [ Schema.io_field "savePatch"
        ~typ:(Schema.non_null save_patch_result_typ)
        ~args:
          Arg.
            [ arg "id" ~typ:(non_null string)
            ; arg "toml" ~typ:(non_null string)
            ; arg "createOnly"
                ~doc:
                  "True to reserve an unused id. Incompatible with expectedRevision."
                ~typ:bool
            ; arg "expectedRevision"
                ~doc:
                  "Replace only the patch revision read by the editor. When omitted \
                   or null, no revision is checked."
                ~typ:string
            ]
        ~resolve:(fun info () id toml create_only expected_revision ->
          match authorize_patch_write info.ctx with
          | Error msg -> Error msg
          | Ok { config; caller; reader; actor } ->
              let create_only = Option.value create_only ~default:false in
              let outcome =
                match
                  Result.map
                    (fun expected_revision ->
                      Patch_store.replacement ~create_only ~expected_revision)
                    (revision_read expected_revision)
                with
                | Error reason -> Graphql_patch_edits.Save_patch_validation_failure reason
                | Ok None ->
                    Graphql_patch_edits.Save_patch_validation_failure
                      "Use either createOnly or expectedRevision for a save."
                | Ok (Some replaces) ->
                    (* The row follows the write, before the answer is drawn. *)
                    let stored =
                      Patchbay_patch_audit.change ~config ~actor
                        ~action:Audit_log.Save_patch ~patch_id:id
                        ~refusal:Patchbay_patch_audit.save_refusal
                        (fun () ->
                          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                            (fun () -> Patch_store.save ~config ~caller ~replaces ~id ~toml))
                    in
                    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                      (fun () -> Graphql_patch_edits.save_answer ~config ~reader stored)
              in
              Ok
                (match outcome with
                | Graphql_patch_edits.Save_patch_ok patch ->
                    announce_stored ();
                    save_patch_as_success patch
                | Graphql_patch_edits.Save_patch_revision_conflict patch_id ->
                    save_patch_as_revision_conflict patch_id
                | Graphql_patch_edits.Save_patch_validation_failure reason ->
                    save_patch_as_validation_failure reason
                | Graphql_patch_edits.Save_patch_walk_law_failure refusals ->
                    save_patch_as_walk_law_failure refusals
                | Graphql_patch_edits.Save_patch_authority_denied reason ->
                    save_patch_as_authority_denied reason
                | Graphql_patch_edits.Save_patch_already_exists taken_id ->
                    save_patch_as_already_exists taken_id
                | Graphql_patch_edits.Save_patch_storage_failure failure ->
                    save_patch_as_storage_failure
                      (Patch_store.storage_failure_reason ~via:"savePatch" ~caller
                         ~outcome:`Saved failure)))
    ; Schema.io_field "deletePatch"
        ~typ:(Schema.non_null delete_patch_result_typ)
        ~args:Arg.[ arg "id" ~typ:(non_null string); arg "expectedRevision" ~typ:string ]
        ~resolve:(fun info () id expected_revision ->
          match authorize_patch_delete info.ctx with
          | Error msg -> Error msg
          | Ok { config; caller; actor; reader = (_ : Lane_addon_visibility.reader) } ->
              let outcome =
                match revision_read expected_revision with
                | Error reason -> Graphql_patch_edits.Delete_patch_validation_failure reason
                | Ok expected_revision ->
                    Patchbay_patch_audit.change ~config ~actor
                      ~action:Audit_log.Delete_patch ~patch_id:id
                      ~refusal:Patchbay_patch_audit.delete_refusal
                      (fun () ->
                        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                          (fun () -> Patch_store.delete ~config ~caller ~id ~expected_revision))
                    |> Graphql_patch_edits.delete_answer
              in
              Ok
                (match outcome with
                | Graphql_patch_edits.Delete_patch_ok deleted_id ->
                    announce_stored ();
                    delete_patch_as_success deleted_id
                | Graphql_patch_edits.Delete_patch_not_found missing_id ->
                    delete_patch_as_not_found missing_id
                | Graphql_patch_edits.Delete_patch_authority_denied reason ->
                    delete_patch_as_authority_denied reason
                | Graphql_patch_edits.Delete_patch_revision_conflict patch_id ->
                    delete_patch_as_revision_conflict patch_id
                | Graphql_patch_edits.Delete_patch_validation_failure reason ->
                    delete_patch_as_validation_failure reason
                | Graphql_patch_edits.Delete_patch_storage_failure failure ->
                    delete_patch_as_storage_failure
                      (Patch_store.storage_failure_reason ~via:"deletePatch" ~caller
                         ~outcome:`Deleted failure)))
    ; Schema.io_field "saveKeeperGroup"
        ~typ:(Schema.non_null save_keeper_group_result_typ)
        ~args:
          Arg.
            [ arg "id" ~typ:(non_null string)
            ; arg "name" ~typ:(non_null string)
            ; arg "description" ~typ:(non_null string)
            ; arg "instructions" ~typ:(non_null string)
            ; arg "goals" ~typ:(non_null (list (non_null string)))
            ; arg "createOnly" ~typ:bool
                ~doc:"Refuse to replace any existing group file. Omit or pass false to edit a group."
            ; arg "requiredIdentities" ~typ:(list (non_null string))
                ~doc:
                  "Identity service ids a member should be connected to, stored as [requires].identity. Omit to keep what the group file holds; pass [] to clear it."
            ; arg "checks" ~typ:(list (non_null Graphql_patchbay_groups.check_input_arg))
                ~doc:
                  "The group's named checks, stored as [check.<name>] tables. Omit to keep what the group file holds; pass [] to clear them."
            ]
        ~resolve:(fun info () id name description instructions goals create_only
                      required_identities checks ->
          match authorize_group_write info.ctx with
          | Error msg -> Error msg
          | Ok config ->
              let outcome =
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                  (fun () ->
                    Graphql_patchbay_groups.save_keeper_group ~config ~create_only:(Option.value create_only ~default:false)
                      ~id ~name ~description
                      ~instructions ~goals ~required_identities ~checks)
              in
              (match outcome with
              | Graphql_patchbay_groups.Save_group_ok group ->
                  announce_stored ();
                  Ok (save_group_as_success group)
              | Graphql_patchbay_groups.Save_group_validation_failure reason ->
                  Ok (save_group_as_validation_failure reason)
              | Graphql_patchbay_groups.Save_group_created_sync_failed reason ->
                  announce_stored ();
                  Log.Keeper.warn "group %s created, directory sync failed: %s" id reason;
                  Error
                    (Gql_field_error.Failed
                       "Group created but directory sync failed. Refresh the group list.")))
    ; Schema.io_field "deleteKeeperGroup"
        ~typ:(Schema.non_null delete_keeper_group_result_typ)
        ~args:Arg.[ arg "id" ~typ:(non_null string) ]
        ~resolve:(fun info () id ->
          match authorize_group_delete info.ctx with
          | Error msg -> Error msg
          | Ok config ->
              let outcome =
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                  (fun () -> Graphql_patchbay_groups.delete_keeper_group ~config ~id)
              in
              Ok
                (match outcome with
                | Graphql_patchbay_groups.Delete_group_ok deleted_id ->
                    announce_stored ();
                    delete_group_as_success deleted_id
                | Graphql_patchbay_groups.Delete_group_not_found missing_id ->
                    delete_group_as_not_found missing_id
                | Graphql_patchbay_groups.Delete_group_has_members conflict ->
                    delete_group_as_has_members conflict
                | Graphql_patchbay_groups.Delete_group_validation_failure reason ->
                    delete_group_as_validation_failure reason))
    ; Schema.io_field "uploadCheckHarness"
        ~doc:
          "Store a group check's harness bundle (a tar) in the config folder and return its digest, to put in the check's harnessSha256. The bundle comes as one line of base64 without line breaks (base64 -w0); the request body limit leaves room for a bundle of about 15 MiB."
        ~typ:(Schema.non_null check_harness_upload_typ)
        ~args:Arg.[ arg "contentBase64" ~typ:(non_null string) ]
        ~resolve:(fun info () content_base64 ->
          match authorize_check_harness_upload info.ctx with
          | Error msg -> Error msg
          | Ok config ->
              (match Base64.decode content_base64 with
              | Error (`Msg detail) ->
                  Error (Gql_field_error.failed ("contentBase64 is not base64: " ^ detail))
              | Ok bytes ->
                  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                    Keeper_check_harness_store.put ~config_root:(Patch_store.config_root_of config) bytes)
                  |> Result.map_error (fun error ->
                    Gql_field_error.failed (Keeper_check_harness_store.put_error_to_string error))))
    ; Schema.io_field "cancelCheckRun"
        ~doc:"Stop a group check run as the operator, whichever Keeper started it."
        ~typ:(Schema.non_null check_run_cancel_typ)
        ~args:Arg.[ arg "runId" ~typ:(non_null string) ]
        ~resolve:(fun info () run_id ->
          match authorize_check_run_cancel info.ctx with
          | Error msg -> Error msg
          | Ok (_ : Workspace_utils.config) ->
              (match Keeper_check_run_service.global () with
              | None ->
                  Error
                    (Gql_field_error.failed
                       Keeper_check_run_service.not_installed)
              | Some service ->
                  (match
                     Keeper_check_run_service.cancel service ~run_id
                       Keeper_check_run_service.Operator_cancel
                   with
                  | Stop_requested -> Ok `Stop_requested
                  | Already_ended -> Ok `Already_ended
                  | Unknown_run -> Ok `Unknown_run
                  (* Only a Keeper's request is checked against the run's
                     caller; the service never answers the operator so. *)
                  | Not_callers_run ->
                      Error
                        (Gql_field_error.failed
                           "check run service refused the operator as not the run's caller"))))
    ; Schema.io_field "setKeeperGroup"
        ~typ:(Schema.non_null set_keeper_group_result_typ)
        ~args:
          Arg.
            [ arg "keeperName" ~typ:(non_null string)
            ; arg "groupId" ~typ:string
            ]
        ~resolve:(fun info () keeper_name group_id ->
          match authorize_keeper_group_assign info.ctx with
          | Error msg -> Error msg
          | Ok config ->
              let outcome =
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                  (fun () ->
                    Graphql_patchbay_groups.set_keeper_group ~config ~keeper_name ~group_id)
              in
              Ok
                (match outcome with
                | Graphql_patchbay_groups.Set_group_ok view ->
                    (* The seat write invalidated the Keeper declaration
                       snapshots, and that invalidation announced it. *)
                    set_group_as_success view
                | Graphql_patchbay_groups.Set_group_not_found missing_id ->
                    set_group_as_not_found missing_id
                | Graphql_patchbay_groups.Set_group_profile_not_found missing_keeper ->
                    set_group_as_profile_not_found missing_keeper
                | Graphql_patchbay_groups.Set_group_validation_failure reason ->
                    set_group_as_validation_failure reason))
    ; Schema.io_field "generateLaneCover"
        ~typ:(Schema.non_null generate_lane_cover_result_typ)
        ~args:
          Arg.
            [ arg "archetype" ~typ:lane_archetype_arg_typ
            ; arg "title" ~typ:(non_null string)
            ]
        ~resolve:(fun info () archetype title ->
          match authorize_cover_generate info.ctx with
          | Error msg -> Error msg
          | Ok config ->
              (* Runs on the caller Eio fiber because Eio.Switch.run + net/clock
                 require an active Eio context; non-Eio callers return
                 LaneCoverGeneratorUnavailable gracefully. *)
              Ok
                (match Graphql_lane_covers.generate_lane_cover ~config ~title ~archetype with
                | Graphql_lane_covers.Generate_cover_ok view -> generate_cover_as_success view
                | Graphql_lane_covers.Generate_cover_unavailable reason ->
                    generate_cover_as_unavailable reason
                | Graphql_lane_covers.Generate_cover_validation_failure reason ->
                    generate_cover_as_validation_failure reason))
    ]
  in
  ( (query_field :: dock_fields)
    @ [ draft_field; reseat_field; cable_passages_field ],
    mutation_fields )
