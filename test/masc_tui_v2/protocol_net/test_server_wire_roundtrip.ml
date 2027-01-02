(** Round trips between the server's code and the TUI's code for one endpoint.

    A response case builds the JSON with the server's own encoder and decodes
    it with the TUI decoder that reads that endpoint. A request case encodes
    the body with the TUI encoder and parses it with the server's own parser.
    A renamed or reshaped field fails here instead of on the operator's
    screen. *)

open Masc_tui_core
module Wire_config = Masc_tui_protocol.Wire_config
module Wire_board = Masc_tui_protocol.Wire_board
module Wire_wiki = Masc_tui_protocol.Wire_wiki
module Wire_artifacts = Masc_tui_protocol.Wire_artifacts
module Wire_world_memory = Masc_tui_protocol.Wire_world_memory
module Wire_memory_diff = Masc_tui_protocol.Wire_memory_diff
module Wire_infra = Masc_tui_protocol.Wire_infra
module Wire_keeper_lifecycle = Masc_tui_protocol.Wire_keeper_lifecycle
module Wire_turn_context_fill = Masc_tui_protocol.Wire_turn_context_fill
module Wire_chat_stream = Masc_tui_protocol.Wire_chat_stream
module Wire_chat_submit = Masc_tui_protocol.Wire_chat_submit
module Wire_keeper_turns = Masc_tui_protocol.Wire_keeper_turns
module Wire_keepers_roster = Masc_tui_protocol.Wire_keepers_roster
module Wire_tool_catalog = Masc_tui_protocol.Wire_tool_catalog
module Wire_lane_runs = Masc_tui_protocol.Wire_lane_runs
module Wire_common = Masc_tui_protocol.Wire_common
module Wire_schedules = Masc_tui_protocol.Wire_schedules
module Wire_verification = Masc_tui_protocol.Wire_verification
module Wire_gate = Masc_tui_protocol.Wire_gate
module Wire_tasks = Masc_tui_protocol.Wire_tasks
module Wire_goals = Masc_tui_protocol.Wire_goals
module Wire_goal_transition = Masc_tui_protocol.Wire_goal_transition
module Wire_goal_confirmation = Masc_tui_protocol.Wire_goal_confirmation
module Wire_planning = Masc_tui_protocol.Wire_planning
module Wire_prompts = Masc_tui_protocol.Wire_prompts
module Config_store = Masc_tui_store.Config_store
module Owner_registry = Masc.Keeper_owner_registry
module Workspace = Masc.Workspace
module Projection = Masc.Keeper_context_observation_projection

let observed_at = Clock.Mono.of_ns 1_000_000_000L

(* Removes a temporary workspace. Cleanup errors are ignored: the assertions
   have already run. *)
let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
      (try
         Array.iter
           (fun entry -> rm_rf (Filename.concat path entry))
           (Sys.readdir path)
       with Sys_error _ -> ());
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
  | {
      Unix.st_kind =
        ( Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO
        | Unix.S_SOCK );
      _;
    } -> (
      try Unix.unlink path with Unix.Unix_error _ -> ())

(* A fresh workspace, and the [expected_workspace] pair the TUI sends for it:
   the canonical paths [/health] reports, which is what the TUI stores. *)
let with_workspace f =
  let base = Filename.temp_dir "masc_tui_wire_rt_" "" in
  Fun.protect
    ~finally:(fun () -> rm_rf base)
    (fun () ->
      let config = Workspace.default_config base in
      ignore (Workspace.init config ~agent_name:None : string);
      let expected_workspace : Wire_common.expected_workspace =
        {
          base_path = Unix.realpath config.Workspace.base_path;
          masc_root = Unix.realpath (Workspace.masc_dir config);
        }
      in
      f config expected_workspace)

(* Query.scheduledAutomation: a GraphQL ScheduleWake carries status, timestamps,
   and optional error; a failed wake decodes as Wake_failed with its reason. *)
let gql_enum word = String.uppercase_ascii word

let graphql_schedule_page ?(due_count = 0) rows =
  `Assoc
    [
      ( "data",
        `Assoc
          [
            ( "scheduledAutomation",
              `Assoc
                [
                  ("__typename", `String "ScheduledAutomationPage");
                  ("requestCount", `Int (List.length rows));
                  ("nextCursor", `Null);
                  ("counts", `Assoc [ ("due", `Int due_count) ]);
                  ("wakeCounts", `Assoc [ ("succeeded", `Int 0); ("failed", `Int 0) ]);
                  ("fsm", `Assoc [ ("activeCount", `Int (List.length rows)) ]);
                  ("requests", `List rows);
                ] );
          ] );
    ]

let test_schedule_wake_roundtrip () =
  let wake : Schedule_domain.wake_record =
    {
      schedule_instance_id = "si-1";
      schedule_id = "sched-daily";
      attempt_identity = Schedule_domain.Unidentified;
      settlement_kind = None;
      started_at = 1795173600.0;
      finished_at = Some 1795173605.0;
      due_at = 1795173600.0;
      payload_digest = "digest-1";
      status = Schedule_domain.Wake_failed;
      detail =
        Some
          (`Assoc
             [
               ("kind", `String "keeper_wake_enqueued");
               ("queue", `String "keeper_event_queue");
             ]);
      error = Some "provider timeout";
    }
  in
  let wake_status_gql =
    match wake.status with
    | Schedule_domain.Wake_running -> "RUNNING"
    | Schedule_domain.Wake_succeeded -> "SUCCEEDED"
    | Schedule_domain.Wake_failed -> "FAILED"
  in
  let row =
    `Assoc
      [
        ("scheduleInstanceId", `String wake.schedule_instance_id);
        ("scheduleId", `String wake.schedule_id);
        ("status", `String "SCHEDULED");
        ("source", `String "OPERATOR_REQUEST");
        ("scheduledBy", `Assoc [ ("actorId", `String "op-1") ]);
        ("requestedAt", `Float 1795173500.0);
        ("createdAt", `Float 1795173500.0);
        ("editedAt", `Null);
        ("dueAt", `Float 1795260000.0);
        ("nextDueAt", `Float 1795260000.0);
        ("recurrenceKind", `String "cron");
        ("recurrenceSummary", `String "0 9 * * *");
        ("payloadKind", `String "keeper_wake");
        ("payloadSupport", `String "SUPPORTED");
        ("payloadTarget", `String "wkbl-growth");
        ("payloadKeeperName", `String "wkbl-growth");
        ("payloadSummary", `String "Daily standup");
        ( "definition",
          `Assoc
            [
              ("__typename", `String "ScheduleOpaquePayloadDefinition");
              ("kind", `String "keeper_wake");
            ] );
        ( "lastWake",
          `Assoc
            [
              ("dueAt", `Float wake.due_at);
              ("startedAt", `Float wake.started_at);
              ( "finishedAt",
                match wake.finished_at with Some ts -> `Float ts | None -> `Null );
              ("status", `String wake_status_gql);
              ( "error",
                match wake.error with Some e -> `String e | None -> `Null );
              ("keeperReactionEvidence", `Null);
            ] );
        ("keeperQueueEvidence", `Null);
        ("runnerHold", `Null);
      ]
  in
  match Wire_schedules.decode_schedules_snapshot (graphql_schedule_page [ row ]) with
  | Error e -> Alcotest.fail ("schedules decode failed: " ^ e)
  | Ok ([ (r : Wire_schedules.schedule_row) ], _) -> (
      Alcotest.(check (option (float 0.001)))
        "wake time is finished_at" (Some 1795173605.0) r.last_wake_unix;
      match r.last_disposition with
      | Wire_schedules.Wake_failed reason ->
          Alcotest.(check (option string))
            "failure reason comes from error" (Some "provider timeout") reason
      | Wire_schedules.Wake_succeeded | Wire_schedules.Wake_running | Wire_schedules.Wake_never
        ->
          Alcotest.fail "a failed wake decodes as Wake_failed")
  | Ok (_, _) -> Alcotest.fail "expected exactly one schedule row"

(* The GraphQL schedule page's [keeperReactionEvidence] and [keeperQueueEvidence]
   carry uppercase enum values derived 1:1 from [Schedule_contract_values]. The
   TUI ATD decoder accepts only closed enum names, so any unknown or miscased
   value is a refused read, never a successful dispatch. *)
module Schedule_view_model = Masc_tui_store.Schedule_view_model

let reaction_word = Schedule_contract_values.reaction_projection_status_to_string
let queue_word = Schedule_contract_values.queue_projection_status_to_string

let reaction_evidence_with_status ?(disposition = `Null) word =
  `Assoc
    [
      ("status", `String word);
      ("turnFinishedDisposition", disposition);
      ("turnStartedRecordedAt", `Null);
      ("turnFinishedRecordedAt", `Null);
      ("eventQueueAckRecordedAt", `Null);
      ("eventQueueCancelledRecordedAt", `Null);
      ("reason", `Null);
    ]

let queue_evidence_with_status word =
  `Assoc [ ("status", `String word) ]

(* A GraphQL schedule row whose last wake was accepted. [reaction] goes into
   [lastWake.keeperReactionEvidence] and [queue] goes into
   [keeperQueueEvidence]; [None] sets the nullable GraphQL field to [null].
   [status], [wake_status] and [wake_error] override the row's enum values. *)
let succeeded_schedule_row
    ?reaction ?queue ?(status = "SCHEDULED") ?(wake_status = "SUCCEEDED")
    ?wake_error () =
  `Assoc
    [
      ("scheduleInstanceId", `String "si-1");
      ("scheduleId", `String "sched-daily");
      ("status", `String status);
      ("source", `String "OPERATOR_REQUEST");
      ("scheduledBy", `Assoc [ ("actorId", `String "op-1") ]);
      ("requestedAt", `Float 1795173500.0);
      ("createdAt", `Null);
      ("editedAt", `Null);
      ("dueAt", `Float 1795260000.0);
      ("nextDueAt", `Null);
      ("recurrenceKind", `String "cron");
      ("recurrenceSummary", `String "0 9 * * *");
      ("payloadKind", `String "keeper_wake");
      ("payloadSupport", `String "SUPPORTED");
      ("payloadTarget", `Null);
      ("payloadKeeperName", `Null);
      ("payloadSummary", `Null);
      ( "definition",
        `Assoc
          [
            ("__typename", `String "ScheduleOpaquePayloadDefinition");
            ("kind", `String "keeper_wake");
          ] );
      ( "lastWake",
        `Assoc
          [
            ("dueAt", `Float 1795173600.0);
            ("startedAt", `Float 1795173600.0);
            ("finishedAt", `Float 1795173605.0);
            ("status", `String wake_status);
            ("error", match wake_error with Some e -> `String e | None -> `Null);
            ("keeperReactionEvidence", Option.value ~default:`Null reaction);
          ] );
      ("keeperQueueEvidence", Option.value ~default:`Null queue);
      ("runnerHold", `Null);
    ]

let decode_schedule_row_json row =
  match Wire_schedules.decode_schedules_snapshot (graphql_schedule_page [ row ]) with
  | Ok ([ (r : Wire_schedules.schedule_row) ], _) -> Ok r
  | Ok (_, _) -> Alcotest.fail "expected exactly one schedule row"
  | Error e -> Error e

let decoded_schedule_row row =
  match decode_schedule_row_json row with
  | Ok r -> r
  | Error e -> Alcotest.fail ("schedule row decode failed: " ^ e)

let decoded_stage row =
  let r = decoded_schedule_row row in
  match r.observation with
  | Some { last_run = Some { reaction = Some reaction; _ }; _ } ->
      Some reaction.stage
  | Some { last_run = Some { reaction = None; _ }; _ }
  | Some { last_run = None; _ }
  | None ->
      None

let decoded_queue row =
  match (decoded_schedule_row row).observation with
  | Some observation -> observation.queue
  | None -> Alcotest.fail "a decoded schedule row carries an observation"

let check_refused ~what row =
  match decode_schedule_row_json row with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail (what ^ " must fail the read")

let contains_substring ~affix text =
  let n = String.length affix and m = String.length text in
  let rec from i =
    i + n <= m && (String.equal (String.sub text i n) affix || from (i + 1))
  in
  from 0

(* Every word the server's table writes decodes to the value it names. *)
let test_schedule_reaction_words_roundtrip () =
  List.iter
    (fun word ->
      match
        decoded_stage
          (succeeded_schedule_row
             ~reaction:(reaction_evidence_with_status (gql_enum word))
             ())
      with
      | Some got ->
          Alcotest.(check string) ("reaction word " ^ word) word
            (reaction_word got)
      | None -> Alcotest.fail "the reaction evidence was dropped")
    Schedule_contract_values.reaction_projection_status_strings

let test_schedule_queue_words_roundtrip () =
  List.iter
    (fun word ->
      match
        decoded_queue
          (succeeded_schedule_row
             ~queue:(queue_evidence_with_status (gql_enum word))
             ())
      with
      | Some got ->
          Alcotest.(check string) ("queue word " ^ word) word (queue_word got)
      | None -> Alcotest.fail "the queue evidence was dropped")
    Schedule_contract_values.queue_projection_status_strings

let test_schedule_projection_words_are_refused () =
  let unknown = "NO_SUCH_PROJECTION_WORD" in
  check_refused ~what:"an unknown reaction word"
    (succeeded_schedule_row
       ~reaction:(reaction_evidence_with_status unknown)
       ());
  check_refused ~what:"an unknown queue word"
    (succeeded_schedule_row ~queue:(queue_evidence_with_status unknown) ());
  (* Each field accepts only its own enum: a word of the other enum is
     unknown here. *)
  check_refused ~what:"a queue word in the reaction field"
    (succeeded_schedule_row
       ~reaction:
         (reaction_evidence_with_status
            (gql_enum (queue_word Queue_matched_pending)))
       ());
  check_refused ~what:"a reaction word in the queue field"
    (succeeded_schedule_row
       ~queue:
         (queue_evidence_with_status
            (gql_enum (reaction_word Reaction_matched_stimulus)))
       ());
  check_refused ~what:"reaction evidence without status"
    (succeeded_schedule_row ~reaction:(`Assoc [ ("reason", `String "x") ]) ());
  check_refused ~what:"queue evidence without status"
    (succeeded_schedule_row ~queue:(`Assoc [ ("reason", `String "x") ]) ());
  check_refused ~what:"queue evidence that is not an object"
    (succeeded_schedule_row ~queue:(`String "MATCHED_PENDING") ());
  (* The refusal reports the ATD GraphQL decode failure. *)
  match
    decode_schedule_row_json
      (succeeded_schedule_row ~queue:(queue_evidence_with_status unknown) ())
  with
  | Error got ->
      Alcotest.(check bool)
        "the error names the scheduledAutomation GraphQL decode failure" true
        (contains_substring ~affix:"scheduledAutomation GraphQL decode failed"
           got)
  | Ok _ -> Alcotest.fail "an unknown queue word must fail the read"

let test_schedule_null_queue_evidence_is_none () =
  Alcotest.(check bool) "null queue evidence"
    true
    (decoded_queue (succeeded_schedule_row ~queue:`Null ()) = None);
  Alcotest.(check bool) "absent queue evidence"
    true
    (decoded_queue (succeeded_schedule_row ()) = None)

(* The words below are read through the server's own enums. Each expected
   value comes from an exhaustive function over the server's type, so a word
   the server adds stops the build here, and the lists are the server's own
   [all] / [wake_statuses] / [schedule_statuses]. *)
module Turn_disposition = Masc.Keeper_reaction_ledger.Turn_disposition

let expected_outcome : Turn_disposition.t -> Wire_schedules.schedule_turn_result =
  function
  | Turn_disposition.Completed -> Wire_schedules.Turn_completed
  | Turn_disposition.Checkpointed -> Wire_schedules.Turn_checkpointed
  | Turn_disposition.Input_required -> Wire_schedules.Turn_input_required
  | Turn_disposition.Cancelled -> Wire_schedules.Turn_cancelled
  | Turn_disposition.Skipped -> Wire_schedules.Turn_skipped
  | Turn_disposition.Failed -> Wire_schedules.Turn_failed
  | Turn_disposition.Rested -> Wire_schedules.Turn_rested

let expected_dispatch ~error :
    Schedule_contract_values.wake_status -> Wire_schedules.wake_disposition =
  function
  | Schedule_contract_values.Wake_succeeded -> Wire_schedules.Wake_succeeded
  | Schedule_contract_values.Wake_running -> Wire_schedules.Wake_running
  | Schedule_contract_values.Wake_failed -> Wire_schedules.Wake_failed error

let expected_schedule_status :
    Schedule_contract_values.schedule_status -> Wire_schedules.schedule_status =
  function
  | Schedule_contract_values.Scheduled -> Wire_schedules.Sched_scheduled
  | Schedule_contract_values.Due -> Wire_schedules.Sched_due
  | Schedule_contract_values.Running -> Wire_schedules.Sched_running
  | Schedule_contract_values.Succeeded -> Wire_schedules.Sched_succeeded
  | Schedule_contract_values.Failed -> Wire_schedules.Sched_failed
  | Schedule_contract_values.Cancelled -> Wire_schedules.Sched_cancelled
  | Schedule_contract_values.Expired -> Wire_schedules.Sched_expired

(* Reaction evidence of a finished turn. [disposition] is the raw value of
   [turnFinishedDisposition]; [None] sets it to [null]. *)
let finished_turn_evidence ?disposition () =
  reaction_evidence_with_status
    ?disposition
    (gql_enum
       (reaction_word Schedule_contract_values.Reaction_matched_turn_finished))

let decoded_outcome row =
  match (decoded_schedule_row row).observation with
  | Some { last_run = Some { reaction = Some reaction; _ }; _ } ->
      reaction.outcome
  | Some { last_run = Some { reaction = None; _ }; _ }
  | Some { last_run = None; _ }
  | None ->
      Alcotest.fail "the reaction evidence was dropped"

let distinct_count values = List.length (List.sort_uniq compare values)

let test_schedule_turn_dispositions_roundtrip () =
  let decoded =
    List.map
      (fun disposition ->
        let word = Turn_disposition.to_string disposition in
        let got =
          decoded_outcome
            (succeeded_schedule_row
               ~reaction:
                 (finished_turn_evidence ~disposition:(`String (gql_enum word))
                    ())
               ())
        in
        Alcotest.(check bool)
          ("disposition " ^ word) true
          (got = Some (expected_outcome disposition));
        got)
      Turn_disposition.all
  in
  Alcotest.(check int) "no two server dispositions decode to one value"
    (List.length Turn_disposition.all)
    (distinct_count decoded)

let test_schedule_wake_status_words_roundtrip () =
  List.iter
    (fun status ->
      let word = Schedule_contract_values.wake_status_to_string status in
      List.iter
        (fun error ->
          let r =
            decoded_schedule_row
              (succeeded_schedule_row ~wake_status:(gql_enum word)
                 ?wake_error:error ())
          in
          Alcotest.(check bool)
            ("wake status " ^ word) true
            (r.last_disposition = expected_dispatch ~error status))
        [ None; Some "provider timeout" ])
    Schedule_contract_values.wake_statuses;
  Alcotest.(check int) "no two wake statuses decode to one value"
    (List.length Schedule_contract_values.wake_statuses)
    (distinct_count
       (List.map
          (fun status ->
            (decoded_schedule_row
               (succeeded_schedule_row
                  ~wake_status:
                    (gql_enum
                       (Schedule_contract_values.wake_status_to_string status))
                  ()))
              .last_disposition)
          Schedule_contract_values.wake_statuses))

let test_schedule_status_words_roundtrip () =
  let decoded =
    List.map
      (fun status ->
        let word = Schedule_contract_values.schedule_status_to_string status in
        let r =
          decoded_schedule_row
            (succeeded_schedule_row ~status:(gql_enum word) ())
        in
        Alcotest.(check bool)
          ("schedule status " ^ word) true
          (r.status = expected_schedule_status status);
        r.status)
      Schedule_contract_values.schedule_statuses
  in
  Alcotest.(check int) "no two schedule statuses decode to one value"
    (List.length Schedule_contract_values.schedule_statuses)
    (distinct_count decoded)

(* The GraphQL page's [counts.due] carries the [Due] status count directly. *)
let test_schedule_due_count_uses_the_status_word () =
  let counts =
    List.mapi
      (fun i status ->
        (Schedule_contract_values.schedule_status_to_string status, i + 1))
      Schedule_contract_values.schedule_statuses
  in
  let due_word =
    Schedule_contract_values.schedule_status_to_string Schedule_contract_values.Due
  in
  let expected_due =
    match List.assoc_opt due_word counts with
    | Some n -> n
    | None -> Alcotest.fail "Due missing from schedule_statuses"
  in
  let body =
    graphql_schedule_page ~due_count:expected_due [ succeeded_schedule_row () ]
  in
  match Wire_schedules.decode_schedule_page body with
  | Error e -> Alcotest.fail ("schedule page decode failed: " ^ e)
  | Ok page ->
      Alcotest.(check (option int)) "due matches counts.due"
        (Some expected_due) page.due

let test_schedule_words_outside_the_tables_are_refused () =
  let unknown = "NO_SUCH_WORD" in
  check_refused ~what:"an unknown turn disposition"
    (succeeded_schedule_row
       ~reaction:(finished_turn_evidence ~disposition:(`String unknown) ())
       ());
  check_refused ~what:"an unknown wake status"
    (succeeded_schedule_row ~wake_status:unknown ());
  check_refused ~what:"an unknown schedule status"
    (succeeded_schedule_row ~status:unknown ());
  (* Case folding is absent: only the exact uppercase GraphQL enum is read. *)
  List.iter
    (fun status ->
      let word = Schedule_contract_values.schedule_status_to_string status in
      check_refused
        ~what:("the lower-cased schedule status " ^ word)
        (succeeded_schedule_row ~status:word ()))
    Schedule_contract_values.schedule_statuses;
  List.iter
    (fun status ->
      let word = Schedule_contract_values.wake_status_to_string status in
      check_refused
        ~what:("the lower-cased wake status " ^ word)
        (succeeded_schedule_row ~wake_status:word ()))
    Schedule_contract_values.wake_statuses;
  check_refused ~what:"a blank wake status"
    (succeeded_schedule_row ~wake_status:" " ());
  (* The refusal reports the ATD GraphQL decode failure. *)
  match
    decode_schedule_row_json (succeeded_schedule_row ~wake_status:unknown ())
  with
  | Error got ->
      Alcotest.(check bool)
        "the error names the scheduledAutomation GraphQL decode failure" true
        (contains_substring ~affix:"scheduledAutomation GraphQL decode failed"
           got)
  | Ok _ -> Alcotest.fail "an unknown wake status must fail the read"

(* A turn that has not finished has [turnFinishedDisposition: null]. Blank
   strings are rejected by the closed GraphQL enum decoder. *)
let test_schedule_absent_turn_disposition_is_none () =
  Alcotest.(check bool) "null disposition (default)" true
    (decoded_outcome (succeeded_schedule_row ~reaction:(finished_turn_evidence ()) ())
     = None);
  Alcotest.(check bool) "explicit null disposition" true
    (decoded_outcome
       (succeeded_schedule_row
          ~reaction:(finished_turn_evidence ~disposition:`Null ())
          ())
     = None);
  List.iter
    (fun (what, value) ->
      check_refused ~what
        (succeeded_schedule_row
           ~reaction:(finished_turn_evidence ~disposition:value ())
           ()))
    [ ("empty disposition", `String "");
      ("blank disposition", `String "  ") ]

let label_en row =
  fst (Schedule_view_model.last_run_label ~lang:Say.Lang_en row)

let theme_of row = snd (Schedule_view_model.last_run_label ~lang:Say.Lang_en row)

let dispatch_accepted_label = "Dispatch accepted"

(* A succeeded dispatch whose reaction record cannot be read is not shown as
   a successful dispatch when the queue holds nothing about the wake. *)
let test_schedule_reaction_problem_is_not_a_dispatch_label () =
  let problems : (Wire_schedules.schedule_reaction_stage * string) list =
    [
      (Reaction_quarantined, "Reaction record unreadable");
      (Reaction_read_error, "Reaction record read failed");
      (Reaction_missing_stimulus_id, "Reaction untraceable · no id");
      (Reaction_invalid_stimulus_id, "Reaction untraceable · bad id");
      (Reaction_unrecognized_receipt, "Dispatch receipt unreadable");
    ]
  in
  let queues =
    [
      ("no queue evidence", None);
      ( "not_found",
        Some (queue_evidence_with_status (gql_enum (queue_word Queue_not_found)))
      );
      ( "read_error",
        Some
          (queue_evidence_with_status (gql_enum (queue_word Queue_read_error)))
      );
    ]
  in
  List.iter
    (fun (stage, label) ->
      List.iter
        (fun (queue_name, queue) ->
          let row =
            decoded_schedule_row
              (succeeded_schedule_row
                 ~reaction:
                   (reaction_evidence_with_status
                      (gql_enum (reaction_word stage)))
                 ?queue ())
          in
          let what = reaction_word stage ^ " with " ^ queue_name in
          Alcotest.(check string) ("label of " ^ what) label (label_en row);
          Alcotest.(check bool)
            (what ^ " asks for attention")
            true
            (theme_of row = Theme.Status_attention))
        queues)
    problems

(* An outcome the queue observed shows before a reaction the ledger could not
   trace; a queue that could not tell either leaves the reaction problem in
   front. A conflict between ledger records still shows first. *)
let test_schedule_queue_result_shows_before_an_untraced_reaction () =
  let label_of reaction queue =
    label_en
      (decoded_schedule_row
         (succeeded_schedule_row
            ~reaction:
              (reaction_evidence_with_status (gql_enum (reaction_word reaction)))
            ~queue:(queue_evidence_with_status (gql_enum (queue_word queue)))
            ()))
  in
  (* A receipt older than stimulus_id: the server writes these two together. *)
  Alcotest.(check string) "missing stimulus id with an unrecognized receipt"
    "Reaction untraceable · no id"
    (label_of Reaction_missing_stimulus_id Queue_unrecognized_receipt);
  Alcotest.(check string) "read error with a completed queue"
    "Queue ACK recorded"
    (label_of Reaction_read_error Queue_matched_terminal_completed);
  Alcotest.(check string) "unreadable record with a pending queue"
    "Waiting in Keeper queue"
    (label_of Reaction_quarantined Queue_matched_pending);
  Alcotest.(check string) "conflicting records with a pending queue"
    "Conflicting records"
    (label_of Reaction_conflicting_terminal_evidence Queue_matched_pending)

(* A reaction that only reached the stimulus, or has no row, leaves the
   decision to the queue value. *)
let test_schedule_queue_value_labels_the_run () =
  let expected : Wire_schedules.schedule_queue_status -> string * Theme.status_token =
    function
    | Queue_matched_pending -> ("Waiting in Keeper queue", Theme.Status_attention)
    | Queue_retained_terminal_wake | Queue_withdrawn_at_cancel
    | Queue_matched_terminal_cancelled ->
        ("Queue cancelled", Theme.Status_historical)
    | Queue_not_found -> ("Dispatched · turn not yet seen", Theme.Status_attention)
    | Queue_matched_terminal_completed -> ("Queue ACK recorded", Theme.Status_active)
    | Queue_terminal_projection_pending ->
        ("Queue close being recorded", Theme.Status_active)
    | Queue_transfer_projection_pending ->
        ("Moving to another Keeper", Theme.Status_active)
    | Queue_evidence_invalid -> ("Queue record mismatch", Theme.Status_attention)
    | Queue_read_error -> ("Queue read failed", Theme.Status_attention)
    | Queue_unrecognized_receipt ->
        ("Dispatch receipt unreadable", Theme.Status_attention)
  in
  let reactions =
    [
      ("no reaction", None);
      ( "matched_stimulus",
        Some
          (reaction_evidence_with_status
             (gql_enum (reaction_word Reaction_matched_stimulus))) );
      ( "not_found",
        Some
          (reaction_evidence_with_status
             (gql_enum (reaction_word Reaction_not_found))) );
    ]
  in
  List.iter
    (fun word ->
      List.iter
        (fun (reaction_name, reaction) ->
          let row =
            decoded_schedule_row
              (succeeded_schedule_row ?reaction
                 ~queue:(queue_evidence_with_status (gql_enum word))
                 ())
          in
          let label, theme =
            match row.observation with
            | Some { queue = Some status; _ } -> expected status
            | Some { queue = None; _ } | None ->
                Alcotest.fail ("the queue evidence was dropped for " ^ word)
          in
          let what = word ^ " with " ^ reaction_name in
          Alcotest.(check string) ("label of " ^ what) label (label_en row);
          Alcotest.(check bool) ("theme of " ^ what) true (theme_of row = theme))
        reactions)
    Schedule_contract_values.queue_projection_status_strings;
  (* No queue evidence: the plain dispatch label stays. *)
  let row = decoded_schedule_row (succeeded_schedule_row ()) in
  Alcotest.(check string) "no evidence at all" dispatch_accepted_label
    (label_en row)

let read_tools_via_graphql () =
  let id_ok label = function
    | Ok v -> v
    | Error err -> failwith (label ^ ": " ^ Authz_id.error_to_string err)
  in
  let caller : Masc.Auth_gate.authenticated =
    {
      Masc.Auth_gate.principal =
        Authz_types.Principal.Human
          (id_ok "user id" (Authz_types.User_id.of_string "test-operator"));
      binding =
        Masc.Auth_gate.Session
          (id_ok "session id"
             (Authz_types.Session_id.of_string "test-operator-session"));
      pat_binding = Authz_types.Pat_binding.Not_pat;
      role = Masc_domain.Admin;
      narrowing = Auth.Unnarrowed;
    }
  in
  let response =
    Masc_test_graphql.handle_query
      ~config:(Masc.Workspace.default_config (Filename.get_temp_dir_name ()))
      ~caller ~allow_mutations:false ~variables_json:(`Assoc [])
      ~query:Masc_tui_protocol.Dashboard_tools_graphql_query.compact_query ()
  in
  (match response.status with
  | `OK -> ()
  | `Bad_request ->
      Alcotest.failf "expected HTTP 200 OK, got 400: %s" response.body);
  Yojson.Safe.from_string response.body

let decode_tools label json : Wire_tool_catalog.tools_dashboard_snapshot =
  match Wire_tool_catalog.decode_tools_dashboard ~observed_at json with
  | Ok snapshot -> snapshot
  | Error e -> Alcotest.failf "%s: tools dashboard decode failed: %s" label e

let tool_entry (snapshot : Wire_tool_catalog.tools_dashboard_snapshot) name =
  match
    List.find_opt
      (fun (entry : Wire_tool_catalog.tool_catalog_entry) -> String.equal entry.name name)
      snapshot.entries
  with
  | Some entry -> entry
  | None -> Alcotest.fail (name ^ " missing from catalog")

(* Query.dashboardTools: a row carries the calls of its backend however many
   tools were called more often, a visible tool nobody called counts 0, and a
   hidden one stays Unreported. *)
let test_tools_catalog_roundtrip () =
  let backend = "masc_web_search" and shown = "WebSearch" in
  let sample tool_name disposition duration_ms =
    { Tool_metrics.tool_name; disposition; duration_ms }
  in
  let seeded =
    Tool_metrics.replace_samples (fun add ->
        List.iter
          (fun tool_name ->
            for _i = 1 to 3 do
              add (sample tool_name Tool_metrics.Completed 5.0)
            done)
          (List.init 20 (Printf.sprintf "busy_tool_%02d"));
        add (sample backend Tool_metrics.Completed 12.0);
        add (sample backend Tool_metrics.Failed 30.0);
        Ok ())
  in
  (match seeded with
  | Ok () -> ()
  | Error () -> Alcotest.fail "seeding tool metrics failed");
  Fun.protect ~finally:Tool_metrics.clear (fun () ->
      let snapshot = decode_tools "seeded" (read_tools_via_graphql ()) in
      let owner = tool_entry snapshot backend and alias = tool_entry snapshot shown in
      Alcotest.(check bool) "one observation under both names" true
        (alias.backend_name = owner.name && alias.observation = owner.observation);
      Alcotest.(check (option (float 0.))) "its p95" (Some 30.)
        (Observed.to_option (Wire_tool_catalog.tool_p95 alias));
      Alcotest.(check (option int)) "its call count" (Some 2)
        (Observed.to_option (Wire_tool_catalog.tool_calls owner));
      Alcotest.(check (option (float 0.001))) "its failure rate" (Some 50.0)
        (Observed.to_option (Wire_tool_catalog.tool_failure_percent owner));
      let calls visibility =
        List.filter_map
          (fun (entry : Wire_tool_catalog.tool_catalog_entry) ->
            if
              entry.visibility = Wire_tool_catalog.Field_reported visibility
              && not (String.equal entry.backend_name backend)
            then Some (Observed.to_option (Wire_tool_catalog.tool_calls entry))
            else None)
          snapshot.entries
        |> List.sort_uniq compare
      in
      Alcotest.(check (list (option int))) "a visible tool nobody called counts 0"
        [ Some 0 ] (calls Wire_tool_catalog.Visibility_default);
      Alcotest.(check (list (option int))) "a hidden tool nobody called stays Unreported"
        [ None ] (calls Wire_tool_catalog.Visibility_hidden))

(* Read the actual inventory so projected Keeper aliases cannot accidentally
   acquire the catalog's fallback access values. *)
let test_tools_access_fields_roundtrip () =
  let tui_visibility : Tool_catalog.visibility -> Wire_tool_catalog.tool_visibility =
    function
    | Tool_catalog.Default -> Wire_tool_catalog.Visibility_default
    | Tool_catalog.Hidden -> Wire_tool_catalog.Visibility_hidden
  in
  let served = read_tools_via_graphql () in
  let snapshot = decode_tools "served" served in
  let served_entries = snapshot.entries in
  let served_as visibility =
    List.exists
      (fun (e : Wire_tool_catalog.tool_catalog_entry) ->
        e.visibility = Wire_tool_catalog.Field_reported visibility)
      served_entries
  in
  Alcotest.(check bool) "the read serves a default row" true
    (served_as Wire_tool_catalog.Visibility_default);
  Alcotest.(check bool) "the read serves a hidden row" true
    (served_as Wire_tool_catalog.Visibility_hidden);
  let write = tool_entry snapshot "Write" in
  Alcotest.(check bool)
    "Write has no catalog permission, visibility or direct-call answer" true
    (write.required_permission = Wire_tool_catalog.Field_not_reported
    && write.visibility = Wire_tool_catalog.Field_not_reported
    && Option.is_none write.direct_call_allowed);
  List.iter
    (fun (e : Wire_tool_catalog.tool_catalog_entry) ->
      let permission, visibility, direct_call =
        match Tool_catalog.registered_metadata e.name with
        | None ->
            ( Wire_tool_catalog.Field_not_reported
            , Wire_tool_catalog.Field_not_reported
            , None )
        | Some meta ->
            ( Wire_tool_catalog.Field_reported meta.required_permission
            , Wire_tool_catalog.Field_reported (tui_visibility meta.visibility)
            , Some (Tool_catalog.allow_direct_call e.name) )
      in
      Alcotest.(check bool) (e.name ^ " visibility") true
        (e.visibility = visibility);
      Alcotest.(check bool) (e.name ^ " required permission") true
        (e.required_permission = permission);
      Alcotest.(check (option bool)) (e.name ^ " direct call") direct_call
        e.direct_call_allowed)
    served_entries;
  (* MCP tools/list, help and transport keep the fail-closed fallback for a
     name the catalog does not register. *)
  Alcotest.(check bool) "MCP metadata keeps CanAdmin for an unregistered name"
    true
    (List.assoc_opt "requiredPermission"
       (Tool_catalog.metadata_to_fields "not_a_catalog_tool")
    = Some
        (`String (Masc_domain.permission_to_string Masc_domain.CanAdmin)));
  (* The same answer with one row, spelled as the server spells each
     permission. *)
  let with_only_row change =
    let within name change = function
      | `Assoc fields ->
          `Assoc
            (List.map
               (fun (key, value) ->
                 if String.equal key name then (key, change value) else (key, value))
               fields)
      | _ -> Alcotest.failf "%s: an object was expected" name
    in
    let first = function
      | `List (row :: _) -> `List [ change row ]
      | _ -> Alcotest.fail "the served list is empty"
    in
    within "data" (within "dashboardTools" (within "tools" first)) served
  in
  List.iter
    (fun permission ->
      let spelled = Masc_domain.permission_to_string permission in
      let set = function
        | `Assoc fields ->
            `Assoc
              (("requiredPermission", `String spelled)
              :: List.remove_assoc "requiredPermission" fields)
        | _ -> Alcotest.fail "a tool row is not an object"
      in
      match (decode_tools spelled (with_only_row set)).entries with
      | [ e ] ->
          Alcotest.(check bool) (spelled ^ " reads back") true
            (e.required_permission = Wire_tool_catalog.Field_reported permission)
      | ([] | _ :: _ :: _) as other ->
          Alcotest.failf "%s: expected one row, got %d" spelled
            (List.length other))
    Masc_domain.all_of_permission

let test_tools_declared_groups_roundtrip () =
  let open Tool_name in
  let snapshot = decode_tools "groups" (read_tools_via_graphql ()) in
  List.iter
    (fun (name, domain, family) ->
      let entry = tool_entry snapshot name in
      Alcotest.(check string) (name ^ " domain") domain entry.domain;
      Alcotest.(check (option string)) (name ^ " family") family entry.family)
    [ Task_name.to_string Task_name.Add_task, "work", Some "tasks"
    ; Task_name.to_string Task_name.Batch_add_tasks, "work", Some "tasks"
    ; Task_name.to_string Task_name.Transition, "work", Some "tasks"
    ; Task_name.to_string Task_name.Update_priority, "work", Some "tasks"
    ; Board_name.to_string Board_name.Board_list, "board", Some "board"
    ; Goal_name.to_string Goal_name.Goal_list, "work", Some "goals"
      (* A projected name inherits its backend's domain and no family. *)
    ; "Write", "files", None
    ]

(* [Query.laneRuns] merges three registries, each with its own status words.
   Every status any of them can name decodes, and the TUI spells it back the
   way the server did. *)
let test_lane_run_statuses_roundtrip () =
  let module Exact = Masc.Exact_lane_run_registry in
  let module Verification = Masc.Verification_run_registry in
  let module Goal = Masc.Goal_verification_run_registry in
  let started_at = 1795173600.0 in
  let exact_run ~run_id status : Exact.run =
    {
      run_id;
      lane = Exact.Librarian;
      actor = "keeper-test";
      started_at;
      input = Exact.Exact_input (`Assoc []);
      status;
      slot_observations = None;
      input_availability = Exact.Available;
      output_availability =
        (match status with
        | Exact.Running -> None
        | Exact.Completed _ | Exact.Completion_persistence_failed _ ->
            Some Exact.Available);
    }
  in
  let exact_completed outcome =
    Exact.Completed
      {
        outcome;
        origin = Exact.Producer;
        elapsed_s = None;
        output = `Null;
        selected_slot = None;
        usage = None;
      }
  in
  let exact_unpersisted state =
    Exact.Completion_persistence_failed
      {
        intended_outcome = Exact.Succeeded;
        elapsed_s = None;
        output = `Null;
        selected_slot = None;
        usage = None;
        failure = { Exact.detail = "disk full"; state };
      }
  in
  let exact_runs =
    List.mapi
      (fun i status -> exact_run ~run_id:(Printf.sprintf "exact-%d" i) status)
      [
        Exact.Running;
        exact_completed Exact.Succeeded;
        exact_completed Exact.Cancelled;
        exact_completed (Exact.Failed { code = "provider"; detail = "offline" });
        exact_unpersisted Exact.Not_persisted;
        exact_unpersisted Exact.Durability_unknown;
      ]
  in
  let task_run ~verification_id status : Verification.run =
    {
      verification_id;
      task_id = "task-9";
      producer = "keeper-test";
      authority_kind = Verification.System_llm_agent_kind;
      authority_actor = "verifier";
      started_at;
      status;
    }
  in
  let task_completed outcome =
    Verification.Completed
      { outcome; evaluator_runtime = None; elapsed_s = 1.0; tools = [] }
  in
  let verification_runs =
    List.mapi
      (fun i status ->
        task_run ~verification_id:(Printf.sprintf "task-run-%d" i) status)
      (Verification.Running
      :: List.map task_completed
           [
             Verification.Approved { reason = "" };
             Verification.Rejected { reason = "missing proof" };
             Verification.Infrastructure_unavailable
               { stage = Verification.Review_preparation; detail = "" };
             Verification.Not_reviewed { gate = "gate"; detail = "" };
             Verification.Commit_failed { detail = "" };
             Verification.Execution_pending { detail = "" };
             Verification.Execution_repair_required { detail = "" };
             Verification.Raised { detail = "" };
             Verification.Review_cancelled { detail = "" };
             Verification.Superseded_by { authority = "hitl" };
           ])
  in
  let goal_run ~run_id status : Goal.run =
    {
      run_id;
      goal_id = "goal-4";
      request_id = "proof-request-" ^ run_id;
      criterion =
        Goal_store.Criterion
          {
            revision = "criterion-4";
            title = "Four verified services";
            measure = Goal_measure_fixture.done_when "4";
            procedure = "verified services";
          };
      review_kind = Goal.Proof;
      authority_actor = "verifier";
      started_at;
      status;
    }
  in
  let goal_completed outcome =
    Goal.Completed
      {
        outcome;
        evaluated_verdict = None;
        evaluator_runtime = None;
        elapsed_s = 1.0;
        tools = [];
      }
  in
  let goal_verification_runs =
    List.mapi
      (fun i status -> goal_run ~run_id:(Printf.sprintf "goal-run-%d" i) status)
      (Goal.Running
      :: List.map goal_completed
           [
             Goal.Reviewed;
             Goal.Committed;
             Goal.Superseded { detail = "" };
             Goal.Deferred { detail = "" };
             Goal.Raised { detail = "" };
             Goal.Review_cancelled { detail = "" };
           ])
  in
  let expected =
    List.map
      (fun (r : Exact.run) ->
        (r.run_id, Masc.Lane_run_status.(label (fst (of_exact r.status)))))
      exact_runs
    @ List.map
        (fun (r : Verification.run) ->
          (r.verification_id, Verification.status_label r.status))
        verification_runs
    @ List.map (fun (r : Goal.run) -> (r.run_id, Goal.status_label r.status))
        goal_verification_runs
  in
  (* Query.laneRuns writes each row's enums as the upper-cased token. *)
  let wire_row (r : Masc.Retained_lane_runs.row) =
    `Assoc
      [
        ("runId", `String r.run_id);
        ( "runKind",
          `String
            (String.uppercase_ascii
               (Masc.Retained_lane_runs.run_kind_label r.run_kind))
        );
        ("lane", `String r.lane);
        ( "subjectId",
          match r.subject_id with None -> `Null | Some id -> `String id );
        ( "status",
          `String (String.uppercase_ascii (Masc.Lane_run_status.label r.status))
        );
        ( "failure",
          match r.failure with
          | None -> `Null
          | Some { code; detail } ->
              `Assoc [ ("code", `String code); ("detail", `String detail) ] );
        ("startedAt", `Float r.started_at);
      ]
  in
  let page =
    `Assoc
      [
        ( "data",
          `Assoc
            [
              ( "laneRuns",
                `List
                  (Masc.Retained_lane_runs.of_registries ~exact_runs
                     ~verification_runs ~goal_verification_runs
                  |> List.map (fun run ->
                         wire_row (Masc.Retained_lane_runs.row run)))
              );
            ] );
      ]
  in
  let spelling : Wire_lane_runs.lane_run_status -> string = function
    | Exact_output Exact_running -> "running"
    | Exact_output Exact_succeeded -> "succeeded"
    | Exact_output Exact_cancelled -> "cancelled"
    | Exact_output (Exact_failed _) -> "failed"
    | Exact_output Exact_completion_persistence_failed ->
        "completion_persistence_failed"
    | Exact_output Exact_completion_durability_unknown ->
        "completion_durability_unknown"
    | Task_verification Task_review_running -> "running"
    | Task_verification Task_review_approved -> "approved"
    | Task_verification Task_review_rejected -> "rejected"
    | Task_verification Task_review_infrastructure_unavailable ->
        "infrastructure_unavailable"
    | Task_verification Task_review_not_reviewed -> "not_reviewed"
    | Task_verification Task_review_commit_failed -> "commit_failed"
    | Task_verification Task_review_execution_pending -> "execution_pending"
    | Task_verification Task_review_execution_repair_required ->
        "execution_repair_required"
    | Task_verification Task_review_raised -> "raised"
    | Task_verification Task_review_cancelled -> "review_cancelled"
    | Task_verification Task_review_superseded -> "superseded_by"
    | Goal_verification Goal_review_running -> "running"
    | Goal_verification Goal_review_reviewed -> "reviewed"
    | Goal_verification Goal_review_committed -> "committed"
    | Goal_verification Goal_review_superseded -> "superseded"
    | Goal_verification Goal_review_deferred -> "deferred"
    | Goal_verification Goal_review_raised -> "raised"
    | Goal_verification Goal_review_cancelled -> "review_cancelled"
  in
  match Wire_lane_runs.decode_exact_lane_runs page with
  | Error e -> Alcotest.fail ("exact-lane runs decode failed: " ^ e)
  | Ok runs ->
      let decoded =
        List.map
          (fun (r : Wire_lane_runs.exact_lane_run) ->
            (r.run_id, spelling r.status))
          runs
      in
      let sort = List.sort (fun (a, _) (b, _) -> String.compare a b) in
      Alcotest.(check (list (pair string string)))
        "every server status decodes and keeps its spelling" (sort expected)
        (sort decoded);
      (match
         List.find_opt
           (fun (r : Wire_lane_runs.exact_lane_run) -> String.equal r.run_id "exact-3")
           runs
       with
      | Some
          {
            status =
              Wire_lane_runs.Exact_output
                (Wire_lane_runs.Exact_failed { code = "provider"; detail = "offline" });
            _;
          } ->
          ()
      | Some _ | None -> Alcotest.fail "failed exact run keeps its code and detail");
      match
        List.find_opt
          (fun (r : Wire_lane_runs.exact_lane_run) ->
            String.equal r.run_id "task-run-0")
          runs
      with
      | Some r ->
          Alcotest.(check (option string))
            "a task review names its task" (Some "task-9") r.subject_id
      | None -> Alcotest.fail "task review row missing"

(* Query.dashboardGate: GraphQL returns a typed approvalQueue union (ready or
   unavailable) when the queue store cannot be read. The TUI must report the
   failure instead of an empty queue. *)
let test_gate_queue_state_roundtrip () =
  let module Queue_result = Masc.Keeper_approval_queue_result in
  let gate approval_queue =
    `Assoc
      [
        ( "data",
          `Assoc
            [
              ( "dashboardGate",
                `Assoc
                  [
                    ("generatedAt", `String "2026-11-24T09:00:00Z");
                    ("approvalQueue", approval_queue);
                    ( "approvalRules",
                      `Assoc
                        [
                          ("__typename", `String "DashboardGateApprovalRulesReady");
                          ("rules", `List []);
                        ] );
                    ( "recentResolved",
                      `Assoc
                        [
                          ("__typename", `String "DashboardGateRecentResolvedReady");
                          ("items", `List []);
                          ( "page",
                            `Assoc
                              [
                                ("truncated", `Bool false);
                                ("scanExhausted", `Bool false);
                              ] );
                        ] );
                    ( "hitl",
                      `Assoc
                        [
                          ( "gateMode",
                            `Assoc
                              [
                                ("__typename", `String "DashboardGateModeReady");
                                ("mode", `String "MANUAL");
                                ("configured", `Bool false);
                              ] );
                          ( "externalGateMode",
                            `Assoc
                              [
                                ("__typename", `String "DashboardGateModeReady");
                                ("mode", `String "MANUAL");
                                ("configured", `Bool false);
                              ] );
                          ( "judgeLane",
                            `Assoc
                              [
                                ( "__typename",
                                  `String "DashboardGateJudgeLaneUnavailable" );
                                ("laneId", `String "exact/hitl_summary");
                                ("reason", `String "not configured");
                              ] );
                        ] );
                  ] );
            ] );
      ]
  in
  let decode json =
    match Wire_gate.decode_gate_snapshot json with
    | Ok snapshot -> snapshot
    | Error error -> Alcotest.fail ("gate snapshot decode failed: " ^ error)
  in
  let ready =
    decode
      (gate
         (`Assoc
            [
              ("__typename", `String "DashboardGateApprovalQueueReady");
              ("items", `List []);
            ]))
  in
  Alcotest.(check int) "ready queue has no rows" 0 (List.length ready.pending);
  Alcotest.(check (option string)) "ready queue has no error" None ready.pending_error;
  let unavailable =
    decode
      (gate
         (`Assoc
            [
              ("__typename", `String "DashboardGateApprovalQueueUnavailable");
              ("title", `String Queue_result.approval_queue_unavailable_title);
              ("operatorDetail", `String "approvals: corrupt");
            ]))
  in
  match unavailable.pending_error with
  | Some reason ->
      Alcotest.(check bool) "failure names the server's title" true
        (String.starts_with
           ~prefix:Queue_result.approval_queue_unavailable_title reason)
  | None -> Alcotest.fail "the snapshot must retain the queue failure"

(* POST /api/v1/keepers/chat/stream: a follow-up carries no admission intent,
   so the server queues it behind the running turn. A steer on the TUI's own
   request names that operation. The server cancels any non-maintenance turn
   that holds a token, so the TUI sends a turn token only for an autonomous
   turn, and that form must reach the Owner as an observed-turn target. The
   server reads the token as a UUID, the form the Owner mints. *)
let test_chat_submit_admission_roundtrip () =
  let parse mode =
    let request : Wire_chat_submit.chat_submit_request =
      {
        request_id = "tui-roundtrip-2";
        keeper_name = "alpha";
        message = "second";
        origin = Wire_chat_submit.Origin_bare;
        mode;
        since_seq = None;
        attachments = [];
      }
    in
    Server_keeper_chat_request.parse_keeper_chat_stream_request
      ~media_store:(Agent_core.History.Memory_store.create ())
      (Yojson.Safe.to_string (Wire_chat_submit.encode_chat_submit_request request))
  in
  (match parse Wire_chat_submit.Side_question with
  | Ok { admission_intent = Server_keeper_chat_request.Queue_only;
         guidance = Masc.Keeper_chat_operation_payload.Side_question; message = "second"; _ } -> ()
  | Ok _ -> Alcotest.fail "the side panel lost its question or changed admission"
  | Error detail -> Alcotest.failf "server rejected the side question: %s" detail);
  (match parse Wire_chat_submit.Follow_up with
  | Ok { Server_keeper_chat_request.admission_intent = Server_keeper_chat_request.Queue_only; _ } -> ()
  | Ok { Server_keeper_chat_request.admission_intent = Server_keeper_chat_request.Interactive _; _ } ->
      Alcotest.fail "a follow-up must queue, not interrupt"
  | Error detail -> Alcotest.failf "server rejected the follow-up: %s" detail);
  (match
    parse
      (Wire_chat_submit.Steer
         { control_token = "ctrl-1"; operation_id = "tui-roundtrip-1" })
  with
  | Ok
      {
        Server_keeper_chat_request.admission_intent =
          Server_keeper_chat_request.Interactive
            {
              control_token;
              target = Some (Owner_registry.Direct_operation_id operation_id);
            };
        _;
      } ->
      Alcotest.(check string) "steer keeps the control token" "ctrl-1"
        control_token;
      Alcotest.(check string) "steer cuts exactly the TUI's own operation"
        "tui-roundtrip-1"
        (Masc.Keeper_owner.Chat_operation.Operation_id.to_string operation_id)
  | Ok
      {
        Server_keeper_chat_request.admission_intent =
          Server_keeper_chat_request.Interactive
            { target = Some (Owner_registry.Observed_turn_token _); _ };
        _;
      } ->
      Alcotest.fail "a steer must not name the observed turn token"
  | Ok
      {
        Server_keeper_chat_request.admission_intent =
          Server_keeper_chat_request.Interactive { target = None; _ };
        _;
      } ->
      Alcotest.fail "a steer must name its own operation"
  | Ok { Server_keeper_chat_request.admission_intent = Server_keeper_chat_request.Queue_only; _ } ->
      Alcotest.fail "a steer must reach the server as an interactive admission"
  | Error detail -> Alcotest.failf "server rejected the steer: %s" detail);
  match
    parse
      (Wire_chat_submit.Steer_autonomous_turn
         { control_token = "ctrl-1"; interrupt_token = "3f6c2b1e-8d4a-4c9e-9b27-5a0e1d7c4f83" })
  with
  | Ok
      {
        Server_keeper_chat_request.admission_intent =
          Server_keeper_chat_request.Interactive
            {
              control_token;
              target = Some (Owner_registry.Observed_turn_token token);
            };
        _;
      } ->
      Alcotest.(check string) "autonomous steer keeps the control token"
        "ctrl-1" control_token;
      Alcotest.(check string) "autonomous steer names the Owner's turn token"
        "3f6c2b1e-8d4a-4c9e-9b27-5a0e1d7c4f83"
        (Masc.Keeper_interrupt_token.to_string token)
  | Ok
      {
        Server_keeper_chat_request.admission_intent =
          Server_keeper_chat_request.Interactive
            { target = Some (Owner_registry.Direct_operation_id _); _ };
        _;
      } ->
      Alcotest.fail "an autonomous steer must not name an operation"
  | Ok
      {
        Server_keeper_chat_request.admission_intent =
          Server_keeper_chat_request.Interactive { target = None; _ };
        _;
      } ->
      Alcotest.fail "an autonomous steer must name the turn token"
  | Ok { Server_keeper_chat_request.admission_intent = Server_keeper_chat_request.Queue_only; _ } ->
      Alcotest.fail
        "an autonomous steer must reach the server as an interactive admission"
  | Error detail ->
      Alcotest.failf "server rejected the autonomous steer: %s" detail

(* Query.boardPost: the server runs the TUI's generated query and returns
   [BoardComment.votes] as [votes_up - votes_down], which [decode_board_thread]
   reads into [board_comment.score]. *)
let test_board_comment_votes_roundtrip () =
  with_workspace (fun config _ ->
      let base_path =
        try Unix.realpath config.Workspace.base_path
        with Unix.Unix_error _ -> config.Workspace.base_path
      in
      let every_name =
        Masc.Recipient_lookup.make (fun candidate ->
            Ok
              (Result.to_option
                 (Masc.Board.Agent_id.parse
                    (Masc.Recipient_lookup.Candidate.to_string candidate))))
      in
      Fun.protect
        ~finally:(fun () ->
          Masc.Board.reset_global_for_test ();
          Masc.Board_dispatch.reset_for_test ())
        (fun () ->
          Adopted_workspace.with_adopted (Some base_path) @@ fun () ->
          Masc.Board.reset_global_for_test ();
          Masc.Board_dispatch.reset_for_test ();
          (match
             Masc.Board_dispatch.init_jsonl ~base_path
               ~recipient_lookup:every_name ()
           with
           | Ok () -> ()
           | Error
               ( Masc.Board_dispatch.Workspace_mismatch _
               | Masc.Board_dispatch.Workspace_binding_refused _ ) ->
               Alcotest.fail "Board_dispatch.init_jsonl refused workspace");
          let post_id =
            match
              Masc.Board_dispatch.create_post ~author:"e-masc-the-leader"
                ~title:"Release notes" ~content:"Ship the fix"
                ~post_kind:Masc.Board.Human_post ()
            with
            | Ok p -> Masc.Board.Post_id.to_string p.Masc.Board.id
            | Error err ->
                Alcotest.fail (Masc.Board.Post_publication_failure.to_string err)
          in
          let reader = Masc_board_handlers.Board_access.Operator in
          let comment_id =
            match
              Masc.Board_dispatch.add_comment ~reader ~post_id ~author:"analyst"
                ~content:"Measured twice" ()
            with
            | Ok c -> Masc.Board.Comment_id.to_string c.Masc.Board.id
            | Error err -> Alcotest.fail (Masc.Board.show_board_error err)
          in
          List.iter
            (fun (voter, direction) ->
              match
                Masc.Board_dispatch.vote_comment ~reader ~voter ~comment_id
                  ~direction
              with
              | Ok (_ : int) -> ()
              | Error err -> Alcotest.fail (Masc.Board.show_board_error err))
            [
              ("v1", Masc.Board.Up);
              ("v2", Masc.Board.Up);
              ("v3", Masc.Board.Up);
              ("v4", Masc.Board.Down);
            ];
          let id_ok label = function
            | Ok v -> v
            | Error err -> failwith (label ^ ": " ^ Authz_id.error_to_string err)
          in
          let caller : Masc.Auth_gate.authenticated =
            {
              Masc.Auth_gate.principal =
                Authz_types.Principal.Human
                  (id_ok "user id" (Authz_types.User_id.of_string "test-operator"));
              binding =
                Masc.Auth_gate.Session
                  (id_ok "session id"
                     (Authz_types.Session_id.of_string "test-operator-session"));
              pat_binding = Authz_types.Pat_binding.Not_pat;
              role = Masc_domain.Admin;
              narrowing = Auth.Unnarrowed;
            }
          in
          let response =
            Masc_test_graphql.handle_query ~config ~caller ~board_reader:reader
              ~allow_mutations:false
              ~variables_json:(`Assoc [ ("id", `String post_id) ])
              ~query:Masc_tui_protocol.Board_post_graphql_query.compact_query ()
          in
          (match response.status with
           | `OK -> ()
           | `Bad_request ->
               Alcotest.failf "expected HTTP 200 OK, got 400: %s" response.body);
          let thread = Yojson.Safe.from_string response.body in
          match Wire_board.decode_board_thread ~observed_at thread with
          | Error e -> Alcotest.fail ("board thread decode failed: " ^ e)
          | Ok (post, [ c ]) ->
              Alcotest.(check int) "comment score is votes_up - votes_down" 2
                c.score;
              Alcotest.(check (option int)) "only the three upvotes credit the commenter"
                (Some 3) (Observed.to_option c.author_karma);
              Alcotest.(check (option int)) "the post author received none"
                (Some 0) (Observed.to_option post.author_karma)
          | Ok (_, comments) ->
              Alcotest.fail
                (Printf.sprintf "expected one comment, got %d"
                   (List.length comments))))

(* GET /api/v1/published-artifacts: each row is the latest revision's summary
   and its body is a content-addressed [_blob] reference. *)
let test_published_artifact_roundtrip () =
  let sha256 = String.make 64 'a' in
  let body =
    match
      Tool_output.make_artifact_ref
        ~sha256:(Result.get_ok (Agent_core_sha256.of_hex sha256))
        ~bytes:2048 ~preview:"# Weekly"
        ~mime:"text/markdown"
    with
    | Ok body -> body
    | Error e -> Alcotest.fail (Tool_output.make_error_to_string e)
  in
  let revision : Masc.Published_artifact.revision =
    {
      revision = 2;
      title = "Weekly report";
      summary = "Throughput and failures";
      format = Masc.Published_artifact.Markdown;
      author = "e-masc-the-leader";
      created_at = "2026-11-23T01:02:03Z";
      body;
      task_id = None;
      goal_id = None;
    }
  in
  let id = "artifact-0123456789abcdef0123456789abcdef" in
  let response =
    `Assoc
      [
        ( "data",
          `Assoc
            [
              ( "publishedArtifacts",
                `Assoc
                  [
                    ("__typename", `String "PublishedArtifactsListing");
                    ( "publishedArtifacts",
                      `List
                        [
                          `Assoc
                            [
                              ("artifactId", `String id);
                              ( "latestRevision",
                                `Assoc
                                  [
                                    ("revision", `Int revision.revision);
                                    ("title", `String revision.title);
                                    ("summary", `String revision.summary);
                                    ("author", `String revision.author);
                                    ("createdAt", `String revision.created_at);
                                    ( "body",
                                      `Assoc
                                        [
                                          ("sha256",
                                           `String (Agent_core_sha256.to_hex revision.body.sha256));
                                          ("bytes", `Int revision.body.bytes);
                                          ("mime", `String revision.body.mime);
                                        ] );
                                  ] );
                            ];
                        ] );
                  ] );
            ] );
      ]
  in
  match Wire_artifacts.decode_artifacts_list response with
  | Error e -> Alcotest.fail ("published artifacts decode failed: " ^ e)
  | Ok [ a ] ->
      Alcotest.(check string) "id" id a.id;
      Alcotest.(check int) "revision" 2 a.revision;
      Alcotest.(check string) "title" "Weekly report" a.title;
      Alcotest.(check string) "summary" "Throughput and failures" a.summary;
      Alcotest.(check string) "author" "e-masc-the-leader" a.author;
      Alcotest.(check (float 0.001))
        "created_at reads the RFC3339 string" 1795395723.0 a.created_at_unix;
      Alcotest.(check string) "body sha256" sha256 a.body.sha256;
      Alcotest.(check int) "body bytes" 2048 a.body.bytes;
      Alcotest.(check string) "body mime" "text/markdown" a.body.mime
  | Ok rows ->
      Alcotest.fail
        (Printf.sprintf "expected one artifact row, got %d" (List.length rows))

let rec mkdir_p path =
  if not (Sys.file_exists path) then begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let unsupported_shape_name = function
  | Wire_wiki.Unsupported_anchor -> "anchor"
  | Wire_wiki.Unsupported_scheme -> "scheme"
  | Wire_wiki.Unsupported_path -> "path"
  | Wire_wiki.Unsupported_not_markdown -> "not_markdown"
  | Wire_wiki.Unsupported_wikilink -> "wikilink"

let pp_link_target ppf = function
  | Wire_wiki.Link_page { slug; exists } ->
      Format.fprintf ppf "page %s (exists=%b)" slug exists
  | Wire_wiki.Link_own_file file -> Format.fprintf ppf "own_file %s" file
  | Wire_wiki.Link_external url -> Format.fprintf ppf "external %s" url
  | Wire_wiki.Link_invalid_name raw ->
      Format.fprintf ppf "invalid_name %s" raw
  | Wire_wiki.Link_unsupported shape ->
      Format.fprintf ppf "unsupported %s" (unsupported_shape_name shape)

let link_target = Alcotest.testable pp_link_target ( = )

let operator_caller () : Masc.Auth_gate.authenticated =
  let id label = function
    | Ok id -> id
    | Error err -> failwith (label ^ ": " ^ Authz_id.error_to_string err)
  in
  {
    Masc.Auth_gate.principal =
      Authz_types.Principal.Human
        (id "user id" (Authz_types.User_id.of_string "test-operator"));
    binding =
      Masc.Auth_gate.Session
        (id "session id"
           (Authz_types.Session_id.of_string "test-operator-session"));
    pat_binding = Authz_types.Pat_binding.Not_pat;
    role = Masc_domain.Admin;
    narrowing = Auth.Unnarrowed;
  }

(* The evidence as the TUI reads it: its own generated query, run by the
   server's GraphQL handler, decoded by the TUI. *)
let verification_evidence_read ~config ~task_id ~verification_id =
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(operator_caller ())
      ~variables_json:
        (`Assoc
           [ ("taskId", `String task_id)
           ; ("verificationId", `String verification_id)
           ])
      ~query:Masc_tui_protocol.Verification_evidence_graphql_query.query ()
  in
  Wire_verification.decode_verification_evidence (Yojson.Safe.from_string response.body)

(* Query.verificationEvidence: a submitted request's note, inline artifact and
   unreadable artifact each arrive as their own item, read as the operator the
   caller is. A request read under another task is unavailable, and a blank id
   is refused. *)
let test_verification_evidence_roundtrip () =
  with_workspace (fun config _ ->
      let base = config.Workspace.base_path in
      let module Store = Workspace_verification_store in
      let items =
        [ Store.Evidence_note "tests are green"
        ; Store.Evidence_artifact
            { reference = "report.md"; content = "# OK"; bytes = 4 }
        ; Store.Evidence_artifact_unreadable
            { reference = "gone.log"; reason = Store.Evidence_missing }
        ]
      in
      let output =
        `Assoc
          [ ("task_title", `String "Change tempo")
          ; ("required_artifacts", `List [])
          ; ( "submitted_evidence",
              `List (List.map Store.submitted_evidence_item_to_yojson items) )
          ]
      in
      let request =
        match
          Masc.Verification.create_request ~base_path:base
            ~task_id:"task-evidence" ~output ~criteria:[ "build green" ]
            ~worker:"composer" ~request_id:"ver-evidence-1" ()
        with
        | Ok request -> request
        | Error e -> Alcotest.fail ("create_request failed: " ^ e)
      in
      (match
         verification_evidence_read ~config ~task_id:"task-evidence"
           ~verification_id:request.id
       with
       | Error e -> Alcotest.fail ("verification evidence decode failed: " ^ e)
       | Ok bundle -> (
           Alcotest.(check bool) "evidence is available" true bundle.available;
           Alcotest.(check (option string)) "producer" (Some "composer")
             bundle.producer;
           Alcotest.(check string) "the operator reads it" "test-operator"
             bundle.authority_actor;
           match bundle.items with
           | [ Wire_verification.Verif_ev_note "tests are green"
             ; Wire_verification.Verif_ev_artifact
                 { reference = "report.md"; content = "# OK"; bytes = 4 }
             ; Wire_verification.Verif_ev_unreadable
                 { reference = Some "gone.log"; code = "missing"; detail = None }
             ] -> ()
           | other ->
               Alcotest.failf "unexpected evidence items: %d"
                 (List.length other)));
      (match
         verification_evidence_read ~config ~task_id:"another-task"
           ~verification_id:request.id
       with
       | Error e -> Alcotest.fail ("unavailable evidence decode failed: " ^ e)
       | Ok bundle ->
           Alcotest.(check bool) "another task's id is unavailable" false
             bundle.available;
           Alcotest.(check bool) "unavailable evidence says why" true
             (Option.is_some bundle.unavailable_reason));
      match
        verification_evidence_read ~config ~task_id:"task-evidence"
          ~verification_id:"  "
      with
      | Ok _ -> Alcotest.fail "a blank verification id must be refused"
      | Error _ -> ())

(* The page as the TUI reads it: its own generated query, run by the server's
   GraphQL handler, decoded by the TUI. *)
let wiki_page_read ~config ~slug =
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(operator_caller ())
      ~variables_json:(`Assoc [ ("slug", `String slug) ])
      ~query:Masc_tui_protocol.Wiki_page_graphql_query.query ()
  in
  Alcotest.(check bool) "HTTP 200" true (response.status = `OK);
  Wire_wiki.decode_wiki_page (Yojson.Safe.from_string response.body)

let the_wiki_page ~config ~slug =
  match wiki_page_read ~config ~slug with
  | Ok (Some page) -> page
  | Ok None -> Alcotest.failf "the server has no wiki page %s" slug
  | Error e -> Alcotest.fail ("wiki page decode failed: " ^ e)

(* A save as the TUI sends it, run by the server's GraphQL handler, decoded by
   the TUI. *)
let wiki_page_save ~config save =
  let response =
    Masc_test_graphql.handle_request ~config ~caller:(operator_caller ())
      ~find_document:(fun id ->
        Alcotest.failf "the TUI names no document id: %s" id)
      (Yojson.Safe.to_string (Wire_wiki.wiki_save_body save))
  in
  Alcotest.(check bool) "HTTP 200" true (response.status = `OK);
  match Wire_wiki.decode_wiki_save (Yojson.Safe.from_string response.body) with
  | Ok outcome -> outcome
  | Error e -> Alcotest.fail ("wiki save decode failed: " ^ e)

let saved_wiki_page ~config save =
  match wiki_page_save ~config save with
  | Wire_wiki.Wiki_saved saved -> saved
  | Wire_wiki.Wiki_moved _ -> Alcotest.fail "the wiki page moved before the save"
  | Wire_wiki.Wiki_refused reason -> Alcotest.fail ("wiki save refused: " ^ reason)

let new_wiki_page ~slug ~title body : Wire_wiki.wiki_save =
  {
    slug;
    replaces = None;
    title;
    summary = title ^ " the wiki reads";
    source = Wire_wiki.Source_observation;
    tags = [ "wiki" ];
    body;
    note = "TUI inline edit";
  }

(* The world memory as the TUI reads it: its own generated query, run by the
   server's GraphQL handler, decoded by the TUI. *)
let world_memory_read ~reads_keeper ~config () =
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(operator_caller ())
      ~reads_keeper ~variables_json:(`Assoc [])
      ~query:Masc_tui_protocol.World_memory_graphql_query.query ()
  in
  Alcotest.(check bool) "HTTP 200" true (response.status = `OK);
  Wire_world_memory.decode_world_memory (Yojson.Safe.from_string response.body)

(* A workspace with the Keepers' folders and no memory yet. *)
let with_memory_workspace f =
  let base = Filename.temp_dir "masc_tui_memory_" "" in
  Fun.protect
    ~finally:(fun () -> rm_rf base)
    (fun () ->
      mkdir_p (Filename.concat base ".masc/config/keepers");
      mkdir_p (Filename.concat base ".masc/keepers");
      f (Workspace.default_config base))

let world_ok = function
  | Ok written -> written
  | Error e -> Alcotest.fail (Masc.World_memory_db.error_to_string e)

(* Shares [claim] as [keeper] and returns its id. *)
let write_world_claim ~(config : Workspace.config) ~keeper claim =
  let scope = "workspace" in
  let fact_id =
    match Masc.World_memory_types.scope_of_string scope with
    | Ok scope -> Masc.World_memory_types.fact_id_of_claim ~scope ~claim
    | Error e -> Alcotest.fail e
  in
  let fact =
    world_ok
      (Masc.World_memory_facts.put ~base_path:config.base_path ~now:100.
         ~actor:keeper ~fact_id ~claim ~scope
         ~category:Masc.Keeper_memory_os_types.Fact ~facets:[]
         ~provenance:
           (Masc.World_memory_types.Proposed_by
              { keeper_id = keeper; source_fact_ids = []; board_threads = [] })
         ~lifecycle:Masc.World_memory_types.Working)
  in
  fact.fact_id

let write_world_contradiction ~(config : Workspace.config) ~from_fact_id ~to_fact_id =
  ignore
    (world_ok
       (Masc.World_memory_facts.add_edge ~base_path:config.base_path ~now:101.
          ~actor:"alpha" ~from_fact_id ~to_fact_id
          ~kind:Masc.World_memory_types.Contradicts ~reason:"two ports")
      : Masc.World_memory_types.world_edge)

(* Query.worldMemory: no database is the missing state with nothing in it, and
   two shared facts joined by a contradicts edge arrive as two claims and the
   edge, which are one conflict between them. *)
let test_world_memory_roundtrip () =
  with_memory_workspace (fun config ->
      (match world_memory_read ~reads_keeper:(Fun.const true) ~config () with
       | Error e -> Alcotest.fail ("world memory decode failed: " ^ e)
       | Ok wm ->
           Alcotest.(check bool) "no database is the missing state" true
             (wm.ledger_state = Wire_world_memory.World_ledger_missing);
           Alcotest.(check int) "no claims" 0 (List.length wm.claims);
           Alcotest.(check bool) "no digest is a missing briefing" true
             (wm.briefing.status = Wire_world_memory.Briefing_missing);
           Alcotest.(check bool) "this process runs no writer table" true
             (wm.librarian_writers = Wire_world_memory.Writers_none_in_process));
      let first = write_world_claim ~config ~keeper:"alpha" "The port is 8935" in
      let second = write_world_claim ~config ~keeper:"beta" "The port is 8936" in
      write_world_contradiction ~config ~from_fact_id:first ~to_fact_id:second;
      match world_memory_read ~reads_keeper:(Fun.const true) ~config () with
      | Error e -> Alcotest.fail ("world memory decode failed: " ^ e)
      | Ok wm -> (
          Alcotest.(check bool) "the database is available" true
            (wm.ledger_state = Wire_world_memory.World_ledger_available);
          Alcotest.(check int) "two claims" 2 (List.length wm.claims);
          Alcotest.(check (list string)) "claims keep their supporters"
            [ "alpha"; "beta" ]
            (List.sort String.compare
               (List.concat_map
                  (fun (c : Wire_world_memory.world_claim) -> c.supporting_keepers)
                  wm.claims));
          (match wm.edges with
           | [ { from_fact_id; to_fact_id; kind; reason = "two ports" } ] ->
               Alcotest.(check (pair string string)) "the edge joins the facts"
                 (first, second) (from_fact_id, to_fact_id);
               Alcotest.(check bool) "the edge contradicts" true
                 (Wire_world_memory.equal_world_edge_kind kind
                    Wire_world_memory.World_edge_contradicts)
           | _ -> Alcotest.fail "expected one edge");
          match wm.conflicts with
          | [ { from_claim; to_claim; reason = "two ports" } ] ->
              Alcotest.(check (pair string string)) "the conflict joins the claims"
                (first, second) (from_claim.claim_id, to_claim.claim_id)
          | _ -> Alcotest.fail "expected one conflict"))

(* What changed in World Memory as the TUI reads it: the request it sends, run
   by the server's GraphQL handler, decoded by the TUI. *)
let world_memory_diff_read ~config =
  let request =
    Uri.of_string
      (Wire_memory_diff.memory_diff_path ~keeper:None ~window:None ~from_rev:(Some 1)
         ~to_rev:(Some 9))
  in
  let parameter name =
    match Uri.get_query_param request name with
    | Some value -> value
    | None -> Alcotest.failf "the request has no %s" name
  in
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(operator_caller ())
      ~reads_keeper:(Fun.const true)
      ~variables_json:(Yojson.Safe.from_string (parameter "variables"))
      ~query:(parameter "query") ()
  in
  Alcotest.(check bool) "HTTP 200" true (response.status = `OK);
  Wire_memory_diff.decode_world_memory_diff (Yojson.Safe.from_string response.body)

(* Query.worldMemoryDiff: each write to World Memory arrives as one change, in
   the order it came. A database that does not open is named as such, and is not
   a history in which nothing changed. *)
let test_world_memory_diff_roundtrip () =
  with_memory_workspace (fun config ->
      let base_path = config.Workspace.base_path in
      let database = Masc.World_memory_db.db_path ~base_path in
      mkdir_p database;
      (match world_memory_diff_read ~config with
       | Ok (Wire_memory_diff.Memory_diff_unavailable _) -> ()
       | Ok (Wire_memory_diff.Memory_diff_ready _) | Error _ ->
           Alcotest.fail "a database that does not open must be named as unavailable");
      Unix.rmdir database;
      let first = write_world_claim ~config ~keeper:"alpha" "The port is 8935" in
      let second = write_world_claim ~config ~keeper:"beta" "The port is 8936" in
      write_world_contradiction ~config ~from_fact_id:first ~to_fact_id:second;
      ignore
        (world_ok
           (Masc.World_memory_facts.transition ~base_path ~now:102.
              ~actor:"beta" ~fact_id:first
              ~to_lifecycle:Masc.World_memory_types.Molted ~reason:"the port moved")
          : Masc.World_memory_types.world_fact);
      match world_memory_diff_read ~config with
      | Error reason | Ok (Wire_memory_diff.Memory_diff_unavailable { detail = reason }) ->
          Alcotest.fail ("the World Memory diff was not read: " ^ reason)
      | Ok (Wire_memory_diff.Memory_diff_ready { body = Keeper_diff _; _ }) ->
          Alcotest.fail "World Memory answered as a Keeper's"
      | Ok
          (Wire_memory_diff.Memory_diff_ready
             { body = World_diff { total_claims_now; changes; _ }; _ }) -> (
          Alcotest.(check int) "one claim is left" 1 total_claims_now;
          match changes with
          | [
           Claim_changed
             { kind = Claim_added; claim_id = shared; actor = "alpha"; before_text = None; _ };
           Claim_changed { kind = Claim_added; claim_id = answered; actor = "beta"; _ };
           Edge_added _;
           Claim_changed
             { kind = Claim_retracted; claim_id = withdrawn; actor = "beta";
               text = "The port is 8935"; _ };
          ] ->
              Alcotest.(check (list string)) "each change names its claim"
                [ first; second; first ] [ shared; answered; withdrawn ]
          | _ -> Alcotest.fail "expected two claims, their edge and one withdrawal"))

(* Query.wikiPage: one row per link in the page body. The server
   sends an unsupported link's raw text as its target, and that text is blank
   for [[x]()] and [[x](<>)]. *)
let test_wiki_page_links_roundtrip () =
  let base = Filename.temp_dir "masc_tui_wiki_links_" "" in
  Fun.protect
    ~finally:(fun () -> rm_rf base)
    (fun () ->
      mkdir_p (Filename.concat base ".masc/config/keepers");
      mkdir_p (Filename.concat base ".masc/keepers");
      let config = Masc.Workspace.default_config base in
      let slug = "link-shapes" in
      let page_body =
        String.concat "\n"
          [
            "[Self](link-shapes.md)";
            "[Missing](missing-page.md)";
            "[Index](index.md)";
            "[Docs](https://example.com/docs)";
            "[Bad](Bad_Name.md)";
            "[Anchor](link-shapes.md#top)";
            "[Mail](mailto:ops)";
            "[Nested](notes/guide.md)";
            "[Plain](notes.txt)";
            "[Empty]()";
            "[Angle](<>)";
            "[[old-style]]";
          ]
      in
      let (_ : Wire_wiki.wiki_saved) =
        saved_wiki_page ~config
          (new_wiki_page ~slug ~title:"Every link shape" page_body)
      in
      let page = the_wiki_page ~config ~slug in
      let decoded =
        List.map
          (fun (link : Wire_wiki.wiki_outgoing_link) ->
            (link.text, link.target))
          page.outgoing_links
        |> List.sort compare
      in
      let expected =
        [
          ("Self", Wire_wiki.Link_page { slug; exists = true });
          ( "Missing",
            Wire_wiki.Link_page
              { slug = "missing-page"; exists = false } );
          ("Index", Wire_wiki.Link_own_file "index.md");
          ("Docs", Wire_wiki.Link_external "https://example.com/docs");
          ("Bad", Wire_wiki.Link_invalid_name "Bad_Name.md");
          ( "Anchor",
            Wire_wiki.Link_unsupported Wire_wiki.Unsupported_anchor
          );
          ( "Mail",
            Wire_wiki.Link_unsupported Wire_wiki.Unsupported_scheme
          );
          ( "Nested",
            Wire_wiki.Link_unsupported Wire_wiki.Unsupported_path );
          ( "Plain",
            Wire_wiki.Link_unsupported
              Wire_wiki.Unsupported_not_markdown );
          ( "Empty",
            Wire_wiki.Link_unsupported
              Wire_wiki.Unsupported_not_markdown );
          ( "Angle",
            Wire_wiki.Link_unsupported
              Wire_wiki.Unsupported_not_markdown );
          ( "old-style",
            Wire_wiki.Link_unsupported
              Wire_wiki.Unsupported_wikilink );
        ]
        |> List.sort compare
      in
      Alcotest.(check (list (pair string link_target)))
        "every link shape decodes to its kind" expected decoded)

(* Query.wikiPage lists the embeds the server found, outside code,
   and the TUI decodes each kind the server sends. *)
let test_wiki_page_embeds_roundtrip () =
  let base = Filename.temp_dir "masc_tui_wiki_embeds_" "" in
  Fun.protect
    ~finally:(fun () -> rm_rf base)
    (fun () ->
      mkdir_p (Filename.concat base ".masc/config/keepers");
      mkdir_p (Filename.concat base ".masc/keepers");
      let config = Masc.Workspace.default_config base in
      let base_path = config.Masc.Workspace.base_path in
      let slug = "embed-shapes" in
      let sha = String.make 64 'a' in
      let link_sha = String.make 64 'b' in
      let store = Attachment_store.create ~base_path in
      let canonical =
        match
          Attachment_store.put
            ~origin:Attachment_store.User_upload
            ~created_by:"tester"
            ~retention:Attachment_store.Durable
            store
            ~bytes:"GIF89a\001\000\001\000\000\000\000;"
        with
        | Ok meta -> meta
        | Error error -> Alcotest.fail (Attachment_store.put_error_to_string error)
      in
      let canonical_url = Attachment_store.url_of_id canonical.id in
      let canonical_sha = Agent_core_sha256.to_hex canonical.sha256 in
      let legacy_url = Media_ref_scan.media_path_prefix ^ sha in
      let artifact = "artifact-" ^ String.make 32 'b' in
      let page_body =
        String.concat "\n"
          [
            "![[wiki:embed-shapes|Self]]";
            "![[wiki:missing-page]]";
            "![[media:" ^ sha ^ "|Chart]]";
            "![Chart](/api/v1/media/" ^ sha ^ ")";
            "![Att](/api/v1/attachments/att_" ^ sha ^ ")";
            "[Raw attachment](/api/v1/attachments/att_" ^ link_sha ^ ")";
            "![[media:" ^ canonical.id ^ "|Canonical]]";
            "![By digest](/api/v1/media/" ^ canonical_sha ^ ")";
            "![[artifact:" ^ artifact ^ "]]";
            "![[nope:x]]";
            "![[media:not-a-token]]";
            "`![[wiki:embed-shapes]]` in code is not an embed";
          ]
      in
      let saved =
        saved_wiki_page ~config
          (new_wiki_page ~slug ~title:"Every embed shape" page_body)
      in
      (* The page is saved; what a reader will not see is a warning. *)
      let warned digest =
        List.exists (Text_util.contains_ci ~needle:digest) saved.warnings
      in
      Alcotest.(check (list bool))
        "a digest without an attachment is a warning, a stored one is not"
        [ true; true; false ]
        [ warned sha; warned link_sha; warned canonical_sha ];
      let page = the_wiki_page ~config ~slug in
      let shape (embed : Wire_wiki.wiki_embed) =
        let syntax =
          match embed.syntax with
          | Wire_wiki.Embed_obsidian -> "obsidian"
          | Wire_wiki.Embed_markdown_media -> "markdown"
        in
        let target =
          match embed.target with
          | Wire_wiki.Embed_media { sha256; media } ->
              let resolution =
                match media with
                | Media_ready { path } -> path
                | Media_missing -> "missing"
                | Media_unavailable -> "unavailable"
              in
              Printf.sprintf "media %s %s" sha256 resolution
          | Wire_wiki.Embed_wiki { slug; exists } ->
              Printf.sprintf "wiki %s %b" slug exists
          | Wire_wiki.Embed_artifact { id; _ } -> "artifact " ^ id
          | Wire_wiki.Embed_invalid -> "invalid"
          | Wire_wiki.Embed_unsupported -> "unsupported"
        in
        (embed.raw, (syntax, target, embed.label))
      in
      let embed_shape = Alcotest.(triple string string (option string)) in
      Alcotest.(check (list (pair string embed_shape)))
        "every embed outside code decodes to its kind"
        (List.sort compare
           [
             ("![[wiki:embed-shapes|Self]]",
              ("obsidian", "wiki embed-shapes true", Some "Self"));
             ("![[wiki:missing-page]]",
              ("obsidian", "wiki missing-page false", None));
             ("![[media:" ^ sha ^ "|Chart]]",
              ("obsidian", "media " ^ sha ^ " missing", Some "Chart"));
             (legacy_url,
              ("markdown", "media " ^ sha ^ " missing", Some "Chart"));
             ("/api/v1/attachments/att_" ^ sha,
              ("markdown", "media " ^ sha ^ " missing", Some "Att"));
             ("![[media:" ^ canonical.id ^ "|Canonical]]",
              ("obsidian", "media " ^ canonical_sha ^ " " ^ canonical_url,
               Some "Canonical"));
             ("/api/v1/media/" ^ canonical_sha,
              ("markdown", "media " ^ canonical_sha ^ " " ^ canonical_url,
               Some "By digest"));
             ("![[artifact:" ^ artifact ^ "]]",
              ("obsidian", "artifact " ^ artifact, None));
             ("![[nope:x]]", ("obsidian", "unsupported", None));
             ("![[media:not-a-token]]", ("obsidian", "invalid", None));
           ])
        (List.sort compare (List.map shape page.embeds)))

(* POST /api/v1/tools/masc_goal_transition refuses a body without
   [expected_workspace]. The check it then runs accepts the pair the TUI sends
   and strips it, so the Goal tool reads only the transition itself. *)
let test_goal_transition_workspace_roundtrip () =
  with_workspace (fun config expected_workspace ->
      let body =
        match Wire_goal_transition.drop ~goal_id:"goal-1" ~note:"no longer needed" ~expected_workspace with
        | Ok request -> Wire_goal_transition.encode request
        | Error detail -> Alcotest.fail detail
      in
      Alcotest.(check bool)
        "the body names the workspace" true
        (List.mem "expected_workspace" (Yojson.Safe.Util.keys body));
      match Workspace.validate_expected_workspace ~config body with
      | Ok args ->
          Alcotest.(check (list string))
            "the Goal tool reads goal_id, action and reason" [ "action"; "goal_id"; "note" ]
            (List.sort String.compare (Yojson.Safe.Util.keys args))
      | Error error ->
          Alcotest.fail (Workspace.expected_workspace_error_message error))

(* The proof of a Goal as the TUI reads it, and the confirmation as the TUI
   sends it: its own generated documents, run by the server's GraphQL handlers,
   decoded by the TUI. *)
let goal_standing_read ~config ~node_id =
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(operator_caller ())
      ~allow_mutations:false
      ~variables_json:(`Assoc [ ("id", `String node_id) ])
      ~query:Masc_tui_protocol.Goal_confirmation_graphql_query.query ()
  in
  Alcotest.(check bool) "HTTP 200" true (response.status = `OK);
  Wire_goal_confirmation.decode_standing ~node_id (Yojson.Safe.from_string response.body)

let goal_confirmation_sent ~config proof =
  let response =
    Masc_test_graphql.handle_request ~config ~caller:(operator_caller ())
      ~find_document:(fun id ->
        Alcotest.failf "the TUI names no document id: %s" id)
      (Yojson.Safe.to_string (Wire_goal_confirmation.confirm_body proof))
  in
  Alcotest.(check bool) "HTTP 200" true (response.status = `OK);
  Wire_goal_confirmation.decode_confirmed proof (Yojson.Safe.from_string response.body)

(* Query.node and Mutation.confirmGoal: the id the Goals screen holds reads the
   Goal's proof once the verifier commits it, while the Goal waits. The server
   refuses a confirmation that names another verifier run, and completes the
   Goal for the proof that was read. *)
let test_goal_confirmation_roundtrip () =
  with_workspace (fun config expected_workspace ->
      let goal_id =
        match
          Goal_store.upsert_goal_with_events config
            ~actor:(Goal_event_row.Person "operator") ~title:"Ship it"
            ~measure:(Goal_measure_fixture.done_when "All checks pass")
            ~procedure:"Run the checks" ()
        with
        | Ok (goal, _, _) -> goal.Goal_store.id
        | Error error -> Alcotest.fail (Goal_store.write_error_to_string error)
      in
      let selected =
        let response =
          Masc_test_graphql.handle_query ~config ~caller:(operator_caller ())
            ~allow_mutations:false
            ~query:Masc_tui_protocol.Planning_graphql_query.query ()
        in
        match
          Wire_planning.decode_planning_graphql
            (Yojson.Safe.from_string response.body)
        with
        | Error e -> Alcotest.fail ("planning decode failed: " ^ e)
        | Ok (goals, _) -> (
            match goals with
            | [ goal ] -> goal
            | goals ->
                Alcotest.failf "expected the one Goal, got %d"
                  (List.length goals))
      in
      let node_id = selected.Wire_goals.node_id in
      let standing () =
        match goal_standing_read ~config ~node_id with
        | Ok standing -> standing
        | Error e -> Alcotest.fail ("goal standing decode failed: " ^ e)
      in
      let phase () =
        match Goal_store.find_goal config ~goal_id with
        | Goal_store.Goal_found goal -> goal.Goal_store.phase
        | Goal_store.Goal_absent | Goal_store.Store_unavailable _ ->
            Alcotest.fail "the Goal cannot be read"
      in
      let succeeds result =
        if not (Tool_result.is_success result) then
          Alcotest.fail (Tool_result.message result)
      in
      Alcotest.(check bool) "a Goal nobody reviewed waits for no confirmation"
        true
        (standing () = Wire_goal_confirmation.Not_waiting);
      let ctx : Masc.Workspace_types.context =
        { config; agent_name = "planner" }
      in
      let prepare goal action = match Wire_goal_transition.for_goal ~goal ~action ~expected_workspace with
        | Ok req -> req | Error _ -> Alcotest.fail "planning did not supply a transition target" in
      let submit req =
        let body = Wire_goal_transition.encode req in
        let result = Masc.Workspace_goals.handle_goal_transition
            ~actor:(Goal_event_row.Person "planner")
            ~tool_name:"masc_goal_transition" ~start_time:(Tool_timing.start ()) ctx body in
        succeeds result;
        let response = `Assoc ["ok", `Bool true; "result", Tool_result.to_json result] in
        match Wire_goal_transition.decode req response with
        | Ok receipt -> receipt
        | Error detail -> Alcotest.fail ("the server's transition did not decode: " ^ detail)
      in
      let pause = prepare selected Pause in
      let paused = Wire_goals.Paused Resume_executing in
      Alcotest.(check bool) "the requested phase includes the resume target" true
        ((submit pause).change = Wire_goal_transition.Phase_changed paused);
      Alcotest.(check bool) "repeating a pause preserves the existing phase" true
        ((submit pause).change = Wire_goal_transition.Already_in_phase paused);
      let resume = prepare { selected with phase = paused } Resume in
      Alcotest.(check bool) "resume restores the original phase" true
        ((submit resume).change = Wire_goal_transition.Phase_changed Executing);
      let blocked = Wire_goals.Blocked Resume_executing in
      Alcotest.(check bool) "block keeps the phase to restore" true
        ((submit (prepare selected Block)).change = Wire_goal_transition.Phase_changed blocked);
      Alcotest.(check bool) "unblock restores the captured phase" true
        ((submit (prepare { selected with phase = blocked } Unblock)).change
         = Wire_goal_transition.Phase_changed Executing);
      let submitted = submit (prepare selected Request_complete) in
      let request_id, criterion =
        match Goal_verification.get_record_authoritative config ~goal_id with
        | Ok
            (Some
              {
                Goal_verification.completion =
                  Goal_verification.Proof_pending { request_id; criterion; _ };
                _;
              }) ->
            (request_id, criterion)
        | Ok (Some _) | Ok None -> Alcotest.fail "no review was asked for"
        | Error e -> Alcotest.fail e
      in
      Alcotest.(check bool) "the receipt only confirms the verification now pending" true
        (submitted.change = Wire_goal_transition.Verification_requested request_id);
      succeeds
        (Masc.Workspace_goals.commit_verifier_decision
           ~tool_name:"goal_verifier_commit" ~start_time:(Tool_timing.start ())
           config ~goal_id ~verification_run_id:"run-1" ~request_id ~criterion
           ~decision:Masc.Workspace_goals.Proof_proven
           ~evidence:"The checks passed.");
      let proof =
        match standing () with
        | Wire_goal_confirmation.Proven proof -> proof
        | Wire_goal_confirmation.Confirmed_unfinished _
        | Wire_goal_confirmation.Unproven | Wire_goal_confirmation.Not_waiting ->
            Alcotest.fail "the verifier's proof was not read"
      in
      Alcotest.(check (list string)) "the proof the verifier committed"
        [ request_id; "run-1"; "The checks passed." ]
        [
          proof.Wire_goal_confirmation.request_id;
          proof.Wire_goal_confirmation.verification_run_id;
          proof.Wire_goal_confirmation.evidence;
        ];
      (match
         goal_confirmation_sent ~config
           { proof with Wire_goal_confirmation.verification_run_id = "run-2" }
       with
      | Error (_ : string) -> ()
      | Ok () -> Alcotest.fail "a run that proved nothing was confirmed");
      Alcotest.(check bool) "the Goal still waits" true
        (phase () = Goal_phase.Awaiting_confirmation);
      (match goal_confirmation_sent ~config proof with
      | Ok () -> ()
      | Error e -> Alcotest.fail ("the proof that was read is refused: " ^ e));
      Alcotest.(check bool) "the Goal is completed" true
        (phase () = Goal_phase.Completed);
      Alcotest.(check bool) "a completed Goal waits for no confirmation" true
        (standing () = Wire_goal_confirmation.Not_waiting);
      Alcotest.(check bool) "reopen reports the phase the server restored" true
        ((submit (prepare { selected with phase = Completed } Reopen)).change
         = Wire_goal_transition.Phase_changed Executing
         && phase () = Goal_phase.Executing))

(* Query.prompts, Mutation.savePromptOverride and Mutation.deletePromptOverride:
   the prompt the list gave is what a write is made over. The server answers a
   write over an older one with the prompt as it is now, and the TUI's next
   write is over that one. *)
let test_prompt_write_roundtrip () =
  with_workspace (fun config _ ->
      let key = "test.plain" in
      let prompts = Filename.concat config.Workspace.base_path "prompts" in
      Unix.mkdir prompts 0o755;
      Out_channel.with_open_bin
        (Filename.concat prompts (key ^ ".md"))
        (fun channel ->
          output_string channel
            "---\ndescription: a prompt\ncategory: test\n---\nthe default");
      Prompt_registry.clear ();
      Prompt_registry.set_markdown_dir prompts;
      Fun.protect ~finally:Prompt_registry.clear @@ fun () ->
      let read () =
        let response =
          Masc_test_graphql.handle_query ~config ~caller:(operator_caller ())
            ~allow_mutations:false
            ~query:Masc_tui_protocol.Prompts_graphql_query.query ()
        in
        match
          Wire_prompts.decode_prompts_catalog
            (Yojson.Safe.from_string response.body)
        with
        | Error e -> Alcotest.fail ("prompts decode failed: " ^ e)
        | Ok catalog -> (
            match catalog.Wire_prompts.prompts with
            | [ prompt ] -> prompt
            | prompts ->
                Alcotest.failf "expected the one prompt, got %d"
                  (List.length prompts))
      in
      let send write =
        let response =
          Masc_test_graphql.handle_request ~config ~caller:(operator_caller ())
            ~find_document:(fun id ->
              Alcotest.failf "the TUI names no document id: %s" id)
            (Yojson.Safe.to_string (Wire_prompts.write_body write))
        in
        Wire_prompts.decode_write_outcome write
          (Yojson.Safe.from_string response.body)
      in
      let written label write =
        Alcotest.(check bool) label true (send write = Ok Wire_prompts.Written)
      in
      let opened = read () in
      let save prompt value = Wire_prompts.Save { prompt; value } in
      written "a save over what was read" (save opened "the first text");
      let now_there =
        match send (save opened "the second text") with
        | Ok (Wire_prompts.Moved (Some prompt)) -> prompt
        | Ok (Wire_prompts.Moved None | Wire_prompts.Written | Wire_prompts.Refused _)
        | Error _ ->
            Alcotest.fail "an older prompt was written over"
      in
      Alcotest.(check bool) "the answer is the prompt a read gives" true
        (now_there = read ());
      Alcotest.(check string) "with the first text" "the first text"
        now_there.Wire_prompts.effective;
      (match send (save now_there "{{unknown}}") with
      | Ok (Wire_prompts.Refused reason) ->
          Alcotest.(check bool) "a refusal says why" true (reason <> "")
      | Ok (Wire_prompts.Written | Wire_prompts.Moved _) ->
          Alcotest.fail "a variable the prompt does not declare was saved"
      | Error e -> Alcotest.fail ("the refusal does not read: " ^ e));
      match now_there.Wire_prompts.saved with
      | None -> Alcotest.fail "the saved text is not on its prompt"
      | Some saved ->
          written "the saved text is dropped" (Wire_prompts.Clear saved);
          Alcotest.(check bool) "and the prompt is as it was first read" true
            (opened = read ()))

(* POST /api/v1/dashboard/tasks/cancel: the route's own parser and commit
   take the body the TUI encodes. The body the TUI sent before, without
   [expected_workspace], is refused. *)
let test_task_cancel_roundtrip () =
  with_workspace (fun config expected_workspace ->
      (match
         Workspace.add_task_with_result config ~title:"Cancel from the terminal"
           ~priority:1 ~description:""
       with
       | Ok _ -> ()
       | Error error -> Alcotest.fail (Workspace.add_task_error_to_string error));
      let module Route = Server_routes_http_routes_verification.For_testing in
      let commit body =
        Route.commit_operator_cancel_json ~config ~operator_id:"operator-test"
          body
      in
      (match commit (`Assoc [ ("task_id", `String "task-001") ]) with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "a cancel without expected_workspace committed");
      let task_id = "task-001" in
      let cancel () =
        match commit (Wire_tasks.encode_task_cancel ~task_id
                         ~reason:(Some "wrong scope") ~expected_workspace) with
        | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
        | Ok receipt -> receipt
      in
      let first = cancel () in
      let retry = cancel () in
      Alcotest.(check bool) "a retry sees the existing cancellation" true
        (Wire_tasks.decode_task_cancel ~task_id first = Ok Wire_tasks.Cancellation_committed
         && Wire_tasks.decode_task_cancel ~task_id retry = Ok Wire_tasks.Previously_cancelled);
      Alcotest.(check bool) "cancellation cannot settle a different Task or Goal link" true
        (Result.is_error (Wire_tasks.decode_task_cancel ~task_id:"task-002" first)
         && Result.is_error (Wire_tasks.decode_task_link_goal ~task_id ~goal_id:"g" first));
      let linked =
        `Assoc [ "ok", `Bool true; "task_id", `String task_id; "goal_id", `String "g" ] in
      Alcotest.(check bool) "link requires both identities" true
        (Result.is_ok (Wire_tasks.decode_task_link_goal ~task_id ~goal_id:"g" linked)
         && Result.is_error (Wire_tasks.decode_task_link_goal ~task_id ~goal_id:"another" linked)))

let test_verification_verdict_roundtrip () =
  with_workspace (fun config expected_workspace ->
      (match
         Workspace.add_task_with_result config ~title:"Approve from the terminal"
           ~priority:1 ~description:""
       with
       | Ok _ -> ()
       | Error error -> Alcotest.fail (Workspace.add_task_error_to_string error));
      let task_id = "task-001" and agent_name = "tui-producer" in
      ignore (Workspace.bind_session config ~agent_name ~capabilities:[] () : string);
      let moved = function
        | Ok _ -> ()
        | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
      in
      moved (Workspace.claim_task_r config ~agent_name ~task_id ());
      moved (Workspace.transition_task_r config ~agent_name ~task_id
        ~action:Masc_domain.Submit_for_verification ~notes:"evidence"
        ~prepare_verification_request:(Masc.Verification_protocol.prepare_submit_request ~config)
        ());
      let status () =
        match Workspace.get_tasks_raw config with
        | [task] -> task.Masc_domain.task_status
        | _ -> Alcotest.fail "expected the submitted Task"
      in
      let waiting () =
        match status () with
        | Masc_domain.AwaitingVerification row -> row.verification_id
        | _ -> Alcotest.fail "the Task no longer awaits a decision"
      in
      let verification_id = waiting () in
      let decide expected_workspace =
        let body =
          Wire_verification.encode_verification_verdict ~expected_workspace ~task_id
            ~verification_id ~verdict:Wire_verification.Verdict_approve ~notes:None
        in
        Server_routes_http_routes_verification.For_testing.commit_operator_verdict_json
          ~config ~operator_id:"operator-test" body
      in
      let code, _ = decide { expected_workspace with base_path = "/elsewhere" } in
      Alcotest.(check bool) "other workspace refused" true (code = `Conflict);
      Alcotest.(check string) "same submission awaits review" verification_id (waiting ());
      let code, verdict = decide expected_workspace in
      Alcotest.(check bool) "approved" true (code = `OK);
      Alcotest.(check bool) "the actual Task completed" true
        (match status () with Masc_domain.Done _ -> true | _ -> false);
      let verdict_fields = List.remove_assoc "workspace" (Yojson.Safe.Util.to_assoc verdict) in
      let matched = "workspace", Wire_common.encode_expected_workspace expected_workspace in
      let check ~verification_id decision receipt =
        Result.is_ok (Wire_verification.decode_verification_verdict ~expected_workspace ~task_id
          ~verification_id ~verdict:decision receipt)
      in
      let mismatched workspace =
        `Assoc (("workspace", Wire_common.encode_expected_workspace workspace) :: verdict_fields)
      in
      Alcotest.(check bool) "the decision is about one workspace and submission" true
        (check ~verification_id Verdict_approve verdict
         && not (check ~verification_id:"vrf-2" Verdict_approve verdict)
         && not (check ~verification_id (Verdict_reject { reason = "missing proof" }) verdict));
      List.iter (fun wrong ->
        Alcotest.(check bool) "unconfirmed workspace" false
          (check ~verification_id Verdict_approve wrong))
        [ `Assoc verdict_fields; `Assoc (matched :: matched :: verdict_fields);
          mismatched {expected_workspace with base_path = "/elsewhere"};
          mismatched {expected_workspace with masc_root = "/elsewhere/.masc"} ])

(* The server receives the request at 09:00 on Friday in Seoul. A daily
   rule for that time must next run on Saturday, a weekday rule on Monday. *)
let test_schedule_create_roundtrip () =
  with_workspace @@ fun config _ ->
  let schema =
    match Tool_schemas_schedule.find_definition "masc_schedule_create" with
    | Some definition -> definition.Tool_schemas_schedule.schema.input_schema
    | None -> Alcotest.fail "masc_schedule_create has no registered schema"
  in
  let validate args =
    Masc.Tool_input_validation.validate ~schema ~name:"masc_schedule_create"
      ~args ()
  in
  (match
     validate
       (`Assoc
          [
            ("keeper", `String "alpha");
            ("recurrence", `String "every 1h");
            ("prompt", `String "Check the queue");
          ])
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "the old form body passed the schema");
  let ok = function Ok value -> value | Error detail -> Alcotest.fail detail in
  let timestamp iso = Wire_common.parse_rfc3339_unix iso |> ok in
  let dispatched_at = timestamp "2026-12-25T00:00:00Z" in
  let request repeat first_run =
    Wire_schedules.make_schedule_create ~schedule_id:(Wire_schedules.fresh_schedule_id ()) ~keeper_name:"alpha"
      ~message:"Check the queue" ~first_run ~repeat
  in
  let check_wake label repeat first_run expected =
    let submitted = request repeat first_run |> Result.map_error (Say.resolve Say.Lang_en) |> ok in
    let body = Wire_schedules.encode_schedule_create submitted in
    let args =
      match validate body with
      | Ok args -> args
      | Error rejection ->
          Alcotest.fail
            (label ^ ": " ^ rejection.Masc.Tool_input_validation.message)
    in
    let payload = ok (Masc.Tool_schedule.keeper_wake_payload_from_args args) in
    let recurrence = ok (Masc.Tool_schedule.recurrence_of_arg args) in
    Alcotest.(check bool) (label ^ ": server read the chosen rule") true
      (recurrence = repeat);
    let due =
      let open Result.Syntax in
      let* supplied_kind = Masc.Tool_schedule.strict_string args "recurrence_kind" in
      let* inputs = Masc.Tool_schedule.due_inputs_of_args args in
      Masc.Tool_schedule.resolve_due_at ~dispatched_at ~supplied_kind recurrence inputs
    in
    match due with
    | Ok due_at ->
        Alcotest.(check (float 0.001)) (label ^ ": first wake") (timestamp expected)
          due_at;
        let actor : Schedule_domain.actor =
          { id = "operator"; kind = Human_operator; display_name = None } in
        let schedule_id = Yojson.Safe.Util.(args |> member "schedule_id" |> to_string) in
        let create () = Schedule_service.create config ~now:dispatched_at ~runner_tick_sec:1.
            ~schedule_id ~requested_at:dispatched_at ~requested_by:actor ~scheduled_by:actor
            ~due_at ~payload ~source:Operator_request ~recurrence () in
        let saved = create () |> Result.map_error Schedule_service.service_error_to_string |> ok in
        let data = Masc.Tool_schedule.schedule_request_json saved in
        let answer = `Assoc [ "ok", `Bool true; "data", data ] in
        let receipt = answer |> Yojson.Safe.to_string |> Yojson.Safe.from_string
            |> Wire_schedules.decode_schedule_create submitted |> ok in
        Alcotest.(check bool) (label ^ ": confirmed the first due time on the saved instance") true
          (receipt.first_due = Wire_schedules.Checked
           && String.equal receipt.created_instance saved.schedule_instance_id);
        (match create () with
         | Error (Schedule_service.Store_error Schedule_store.Schedule_already_exists) -> ()
         | Ok _ | Error _ -> Alcotest.fail "a retried creation must be refused as a duplicate")
    | Error _ -> Alcotest.fail (label ^ ": server refused the due time")
  in
  let open Wire_schedules in
  let refuse_clock ~hour ~minute ~second expected =
    let repeat = Daily { hour; minute; second; timezone = "KST" } in
    match Schedule_domain.check_recurrence repeat, request repeat Next_occurrence with
    | Error reason, Error _ ->
        Alcotest.(check bool) "identifies the clock component" true (reason = expected)
    | Ok _, _ | Error _, Ok _ -> Alcotest.fail "invalid clock accepted"
  in
  refuse_clock ~hour:24 ~minute:0 ~second:0 Schedule_domain.Hour_out_of_range;
  refuse_clock ~hour:9 ~minute:60 ~second:0 Schedule_domain.Minute_out_of_range;
  refuse_clock ~hour:9 ~minute:0 ~second:60 Schedule_domain.Second_out_of_range;
  check_wake "once" One_shot (After_seconds 600) "2026-12-25T00:10:00Z";
  check_wake "every 30m" (Interval { interval_sec = 1800 }) (After_seconds 600)
    "2026-12-25T00:10:00Z";
  check_wake "daily"
    (Daily { hour = 9; minute = 0; second = 0; timezone = "Asia/Seoul" })
    Next_occurrence "2026-12-26T00:00:00Z";
  check_wake "daily with seconds"
    (Daily { hour = 9; minute = 0; second = 15; timezone = "+09:00" })
    Next_occurrence "2026-12-25T00:00:15Z";
  check_wake "morning on the New York winter clock"
    (Daily { hour = 9; minute = 0; second = 0; timezone = "America/New_York" })
    Next_occurrence "2026-12-25T14:00:00Z";
  let morning timezone = Daily { hour = 9; minute = 0; second = 0; timezone } in
  let from text =
    match local_date text with
    | Some date -> From_date date
    | None -> Alcotest.fail ("valid start date refused: " ^ text)
  in
  let saturday = from "2027-01-02" in
  check_wake "daily on the selected local date" (morning "Pacific/Kiritimati")
    saturday "2027-01-01T19:00:00Z";
  check_wake "skip a missing local time on the start date"
    (Daily { hour = 2; minute = 30; second = 0; timezone = "America/New_York" })
    (from "2027-03-14") "2027-03-15T06:30:00Z";
  Alcotest.(check bool) "once cannot start on a calendar date" true
    (Result.is_error (request One_shot saturday));
  Alcotest.(check bool) "an elapsed interval needs a delay" true
    (Result.is_error (request (Interval { interval_sec = 1800 }) saturday));
  let body =
    request (morning "Missing/Zone") Next_occurrence
    |> Result.map_error (Say.resolve Say.Lang_en) |> ok |> encode_schedule_create
  in
  let args = match validate body with
    | Ok args -> args
    | Error rejection -> Alcotest.fail rejection.Masc.Tool_input_validation.message
  in
  Alcotest.(check bool) "the server decides which region files are available" true
    (Result.is_error (Masc.Tool_schedule.recurrence_of_arg args));
  Alcotest.(check bool) "the client refuses non-region keys" true
    (Result.is_error (request (morning "right/America/New_York") Next_occurrence));
  let weekdays = Cron { expression = "0 9 * * 1-5"; timezone = "KST" } in
  check_wake "weekdays" weekdays Next_occurrence "2026-12-28T00:00:00Z";
  check_wake "weekdays starting Saturday" weekdays saturday "2027-01-04T00:00:00Z";
  check_wake "explicit first delay" weekdays (After_seconds 90) "2026-12-25T00:01:30Z"

(* Mutation.saveWikiPage: a save names the page it replaces, and each answer
   carries the page as it is after it. *)
let test_wiki_save_roundtrip () =
  with_workspace (fun config _ ->
      let slug = "guide" in
      let there () = the_wiki_page ~config ~slug in
      let over (page : Wire_wiki.wiki_page_detail) body =
        { (new_wiki_page ~slug ~title:"Guide" body) with
          Wire_wiki.replaces =
            Some
              { Wire_wiki.revision = page.frontmatter.revision;
                sha256 = page.sha256 } }
      in
      Alcotest.(check bool) "nothing is there before the first save" true
        (wiki_page_read ~config ~slug = Ok None);
      let created =
        saved_wiki_page ~config (new_wiki_page ~slug ~title:"Guide" "# Guide\n\nFirst.")
      in
      let first = there () in
      Alcotest.(check bool) "a new page is answered as it was written" true
        (created
         = { Wire_wiki.action = Wire_wiki.Wiki_page_created; revision = 1; warnings = [];
             page = Some first });
      let updated = saved_wiki_page ~config (over first "# Guide\n\nSecond.") in
      let second = there () in
      Alcotest.(check bool) "so is the next revision" true
        (updated
         = { Wire_wiki.action = Wire_wiki.Wiki_page_updated; revision = 2; warnings = [];
             page = Some second });
      List.iter
        (fun (label, save) ->
          Alcotest.(check bool) label true
            (wiki_page_save ~config save = Wire_wiki.Wiki_moved (Some second)))
        [ ("a save over an older page is given the page there is now",
           over first "# Guide\n\nWritten over the first.");
          ("so is a new page where there is one",
           new_wiki_page ~slug ~title:"Guide" "# Another guide") ];
      (match wiki_page_save ~config { (over second "x") with Wire_wiki.title = "two\nlines" } with
       | Wire_wiki.Wiki_refused reason ->
           Alcotest.(check bool) "a refusal says why" true (reason <> "")
       | Wire_wiki.Wiki_saved _ | Wire_wiki.Wiki_moved _ ->
           Alcotest.fail "a title of two lines was saved");
      Alcotest.(check bool) "none of them changed the page" true (there () = second);
      Sys.remove
        (Masc.Tool_wiki.page_path ~base_path:config.Masc.Workspace.base_path slug);
      Alcotest.(check bool) "a page that is gone is answered as gone" true
        (wiki_page_save ~config (over second "# Guide\n\nThird.")
         = Wire_wiki.Wiki_moved None))

(* Query.repositories. The match is exhaustive over the server's status type,
   so a status added there stops this file from compiling until the TUI reads
   it. *)
let tui_status_of_server (status : Repo_manager_types.repository_status) :
    Wire_infra.repo_status =
  match status with
  | Repo_manager_types.Active -> Wire_infra.Repo_active
  | Repo_manager_types.Paused -> Wire_infra.Repo_paused
  | Repo_manager_types.Cloning -> Wire_infra.Repo_cloning
  | Repo_manager_types.Error message -> Wire_infra.Repo_error message

let repo_status_label = function
  | Wire_infra.Repo_active -> "active"
  | Wire_infra.Repo_paused -> "paused"
  | Wire_infra.Repo_cloning -> "cloning"
  | Wire_infra.Repo_error message -> "error: " ^ message

let test_repositories_roundtrip () =
  let base_path = "/srv/masc-base" in
  let statuses =
    [
      Repo_manager_types.Active;
      Repo_manager_types.Paused;
      Repo_manager_types.Cloning;
      Repo_manager_types.Error "fetch failed: authentication required";
    ]
  in
  let repos =
    List.mapi
      (fun i status : Repo_manager_types.repository ->
        {
          id = Printf.sprintf "repo-%d" i;
          name = Printf.sprintf "repo-%d" i;
          url =
            Result.get_ok
              (Repo_manager_types.Git_url.of_string
                 (Printf.sprintf "https://github.com/example/repo-%d" i));
          local_path = Printf.sprintf "repos/repo-%d" i;
          aliases = [];
          default_branch =
            (if i = 0 then None
             else Some (Result.get_ok (Repo_manager_types.Branch.of_string "main")));
          keepers = [ "alpha" ];
          status;
          auto_sync = true;
          sync_interval = Repo_manager_types.Sync_interval.default;
          created_at = 0L;
          updated_at = 0L;
        })
      statuses
  in
  let not_read_yet =
    `Assoc [ ("__typename", `String "PullsNotRead"); ("notRead", `Bool true) ]
  in
  (* What the server lists for a row of the store file that it could not read. *)
  let unread =
    `Assoc
      [
        ("repositoryId", `String "half-written");
        ("name", `String "half-written");
        ("url", `String "");
        ("resolvedLocalPath", `String "");
        ("defaultBranch", `Null);
        ("status", `String "ERROR");
        ("errorMessage", `String "the row is not read");
        ("keepers", `List []);
        ("autoSync", `Bool false);
        ("pulls", not_read_yet);
      ]
  in
  let body =
    `Assoc
      [
        ( "data",
          `Assoc
            [
              ( "repositoryPulls",
                `Assoc
                  [
                    ( "reader",
                      `Assoc
                        [
                          ("__typename", `String "PullsReaderNotDeclared");
                          ("notDeclared", `Bool true);
                        ] );
                    ("repositoriesError", `Null);
                  ] );
              ( "repositories",
                `List
                  (List.map
                     (fun (r : Repo_manager_types.repository) ->
                       `Assoc
                         [
                           ("repositoryId", `String r.id);
                           ("name", `String r.name);
                           ("url", `String (r.url :> string));
                           ( "resolvedLocalPath",
                             `String (Repo_store.local_path ~base_path r) );
                           ( "defaultBranch",
                             match r.default_branch with
                             | Some branch -> `String (branch :> string)
                             | None -> `Null );
                           ( "status",
                             `String
                               (String.uppercase_ascii
                                  (Repo_manager_types.status_wire_name r.status))
                           );
                           ( "errorMessage",
                             match
                               Repo_manager_types.status_error_message r.status
                             with
                             | Some message -> `String message
                             | None -> `Null );
                           ( "keepers",
                             `List (List.map (fun k -> `String k) r.keepers) );
                           ("autoSync", `Bool r.auto_sync);
                           ("pulls", not_read_yet);
                         ])
                     repos
                   @ [ unread ]) );
            ] );
      ]
  in
  match Wire_infra.decode_repositories body with
  | Error e -> Alcotest.fail ("repositories decode failed: " ^ e)
  | Ok decoded ->
      Alcotest.(check (list string))
        "every server status reads as its own TUI status"
        (List.map
           (fun (r : Repo_manager_types.repository) ->
             repo_status_label (tui_status_of_server r.status))
           repos
        @ [ "error: the row is not read" ])
        (List.map
           (fun (r : Wire_infra.repository) -> repo_status_label r.status)
           decoded.repositories);
      Alcotest.(check (list (option string)))
        "a default branch that is not known is none"
        (List.map
           (fun (r : Repo_manager_types.repository) -> (r.default_branch :> string option))
           repos
        @ [ None ])
        (List.map
           (fun (r : Wire_infra.repository) -> r.default_branch)
           decoded.repositories);
      Alcotest.(check (list string))
        "the link path is the absolute one the server resolved"
        (List.init (List.length repos)
           (Printf.sprintf "/srv/masc-base/repos/repo-%d")
        @ [ "" ])
        (List.map
           (fun (r : Wire_infra.repository) -> r.resolved_local_path)
           decoded.repositories)

(* GET /api/v1/ide/repository-activity. Each row is encoded by the
   projection's own [to_json], and edit and insert evidence comes from the
   patch step that writes the file. The envelope is the one
   [Server_ide_http.repository_activity_json] builds inside [json_ok]. *)
module Change = Masc.Keeper_tool_call_file_change
module Evidence = Masc.Keeper_file_change_evidence
module Patch = Masc.Keeper_tool_patch

let patch_evidence operation content =
  match Patch.apply operation content with
  | Ok application -> Patch.file_change_evidence application
  | Error e -> Alcotest.fail ("patch failed: " ^ e)

let change_row ?(succeeded = true) ?(turn_ref = Some "trace-wire#3") ?line_evidence ~path kind : Change.t =
  {
    at = 1795173600.0;
    keeper = "alpha";
    turn = Some 3;
    turn_ref;
    task_id = None;
    execution_id = Some ("exec-" ^ path);
    line_evidence;
    location = Change.In_repo { repo_id = "masc"; relative_path = path };
    address = None;
    kind;
    succeeded;
  }

let activity_body ~repo_id rows =
  `Assoc
    [
      ("ok", `Bool true);
      ( "data",
        `Assoc
          [
            ("repo_id", `String repo_id);
            ("window_hours", `Float 24.0);
            ("changes", `List (List.map Change.to_json rows));
            ("incomplete", `Int 2);
            ("unattributed", `Int 1);
          ] );
    ]

(* Exhaustive over the server's kind, so a kind added there stops this file
   from compiling until the TUI reads it. *)
let server_change_label (row : Change.t) =
  let kind =
    match row.kind with
    | Change.Edited { before; after; replace_all } ->
        Printf.sprintf "edit %S -> %S replace_all=%b" before after replace_all
    | Change.Written { content } -> Printf.sprintf "write %S" content
    | Change.Inserted { line; text } -> Printf.sprintf "insert %d %S" line text
    | Change.Received_from_host -> "from host"
    | Change.Materialized { sha256 } -> "materialize " ^ Agent_core_sha256.to_hex sha256
  in
  let path =
    match row.location with
    | Change.In_repo { relative_path; _ } -> relative_path
    | Change.In_bundle { bundle_path } -> "bundle:" ^ bundle_path
    | Change.At_absolute_path { path } -> "absolute:" ^ path
    | Change.On_endpoint { endpoint; path } -> "endpoint:" ^ endpoint ^ ":" ^ path
  in
  let tr = Option.value row.turn_ref ~default:"-" in
  Printf.sprintf "%s %s @%s tr=%s ok=%b" path kind row.keeper tr row.succeeded

let tui_change_label (fc : Wire_infra.file_change) =
  let kind =
    match fc.change with
    | Wire_infra.Change_edit { before; after; replace_all } ->
        Printf.sprintf "edit %S -> %S replace_all=%b" before after replace_all
    | Wire_infra.Change_write { content } -> Printf.sprintf "write %S" content
    | Wire_infra.Change_insert { line; text } ->
        Printf.sprintf "insert %d %S" line text
    | Wire_infra.Change_from_host -> "from host"
    | Wire_infra.Change_materialize { sha256 } -> "materialize " ^ sha256
  in
  let tr = Option.value fc.turn_ref ~default:"-" in
  Printf.sprintf "%s %s @%s tr=%s ok=%b" fc.path kind fc.keeper tr fc.succeeded

let line_counts_label (fc : Wire_infra.file_change) =
  let counts = Wire_infra.file_change_line_counts fc in
  let side = function Some n -> string_of_int n | None -> "?" in
  Printf.sprintf "%s +%s -%s" fc.path (side counts.added) (side counts.removed)

let test_repository_activity_roundtrip () =
  let edit_before = "let x = 1\nlet y = 2" in
  let edit_after = "let x = 1\nlet y = 3\nlet z = 4" in
  let rows =
    [
      change_row ~path:"lib/edit.ml"
        ~line_evidence:
          (patch_evidence
             (Patch.Replace
                {
                  old_string = edit_before;
                  new_string = edit_after;
                  replace_all = false;
                })
             "(* head *)\nlet x = 1\nlet y = 2\n")
        (Change.Edited
           { before = edit_before; after = edit_after; replace_all = false });
      change_row ~path:"lib/all.ml"
        ~line_evidence:
          (patch_evidence
             (Patch.Replace
                { old_string = "foo"; new_string = "bar\nbaz"; replace_all = true })
             "foo\nx\nfoo\n")
        (Change.Edited { before = "foo"; after = "bar\nbaz"; replace_all = true });
      change_row ~path:"docs/new.md"
        ~line_evidence:(Evidence.written "a\nb\nc\n")
        (Change.Written { content = "a\nb\nc\n" });
      change_row ~path:"lib/memo.ml"
        ~line_evidence:
          (patch_evidence
             (Patch.Insert_before_line { line = 2; text = "(* note *)" })
             "let a = 1\nlet q = 0\n")
        (Change.Inserted { line = 2; text = "(* note *)" });
      change_row ~path:"assets/inbound.bin" Change.Received_from_host;
      change_row ~path:"assets/blob.bin"
        ~line_evidence:(Evidence.written "x\ny")
        (Change.Materialized { sha256 = Agent_core_sha256.digest_string "x\ny" });
      change_row ~path:"lib/failed.ml" ~succeeded:false
        (Change.Written { content = "zzz" });
      change_row ~path:"lib/old.ml" ~turn_ref:None
        (Change.Edited { before = "a"; after = "b"; replace_all = false });
      change_row ~path:"lib/many.ml"
        ~line_evidence:
          (Evidence.edited_ranges_omitted
             ~occurrence_count:(Evidence.max_recorded_edit_occurrences + 1))
        (Change.Edited { before = "a"; after = "b"; replace_all = true });
    ]
  in
  match
    Wire_infra.decode_repository_activity ~repo_id:"masc"
      (activity_body ~repo_id:"masc" rows)
  with
  | Error e -> Alcotest.fail ("repository activity decode failed: " ^ e)
  | Ok activity ->
      Alcotest.(check (list string)) "every row keeps its path, kind and outcome"
        (List.map server_change_label rows)
        (List.map tui_change_label activity.changes);
      Alcotest.(check (list string))
        "line counts come only from what the row determines"
        [
          "lib/edit.ml +3 -2";
          "lib/all.ml +4 -2";
          "docs/new.md +3 -?";
          "lib/memo.ml +1 -0";
          "assets/inbound.bin +? -?";
          "assets/blob.bin +? -?";
          "lib/failed.ml +? -?";
          "lib/old.ml +? -?";
          "lib/many.ml +? -?";
        ]
        (List.map line_counts_label activity.changes);
      Alcotest.(check (pair int int)) "unreadable counts are carried"
        (2, 1)
        (activity.incomplete, activity.unattributed);
      Alcotest.(check bool) "an answer for another repository is rejected" true
        (Result.is_error
           (Wire_infra.decode_repository_activity ~repo_id:"docs"
              (activity_body ~repo_id:"masc" rows)));
      let bundle_row =
        {
          (change_row ~path:"notes.md" (Change.Written { content = "n" })) with
          location = Change.In_bundle { bundle_path = "notes.md" };
        }
      in
      Alcotest.(check bool) "a change outside the repository is rejected" true
        (Result.is_error
           (Wire_infra.decode_repository_activity ~repo_id:"masc"
              (activity_body ~repo_id:"masc" [ bundle_row ])))

let test_symbol_lookup_roundtrip () =
  let module Answer = Masc.Keeper_code_lookup in
  let server_result : Answer.by_name_result =
    {
      symbol = "run_turn";
      place = "lib";
      definitions =
        [
          {
            path = "lib/def.ml";
            line = 14;
            declaration = Some "let run_turn () = ()";
            comment = Some "(* Main turn entrypoint *)";
          };
          {
            path = "repo/.env";
            line = 1;
            declaration = Some "SECRET=1";
            comment = None;
          };
        ];
      other_places =
        [
          { path = "lib/use.ml"; lines = [ 9; 22 ] };
          { path = "config/db_credentials.json"; lines = [ 2 ] };
        ];
      search_truncated = true;
      definitions_complete = false;
      truncated = true;
      notes = [ "ctags capped at 32 files" ];
    }
  in
  let decode_with ~path =
    let body =
      `Assoc
        [
          ("ok", `Bool true);
          ( "data",
            Server_lsp_symbol_lookup.result_to_json ~path server_result );
        ]
    in
    match Wire_infra.decode_symbol_lookup_answer body with
    | Error e -> Alcotest.fail ("symbol-lookup decode failed: " ^ e)
    | Ok (Wire_infra.Lsp_symbol_lookup_result decoded) -> decoded
    | Ok
        ( Wire_infra.Lsp_locations _
        | Wire_infra.Lsp_hover_text _
        | Wire_infra.Lsp_symbols _ ) ->
        Alcotest.fail "expected Lsp_symbol_lookup_result"
  in
  let decoded_scoped = decode_with ~path:(Some "lib") in
  Alcotest.(check string) "symbol" "run_turn" decoded_scoped.symbol;
  Alcotest.(check (option string)) "scoped path" (Some "lib")
    decoded_scoped.path;
  Alcotest.(check bool) "truncated" true decoded_scoped.truncated;
  Alcotest.(check bool) "definitions_complete" false
    decoded_scoped.definitions_complete;
  Alcotest.(check (list string)) "notes" [ "ctags capped at 32 files" ]
    decoded_scoped.notes;
  (match decoded_scoped.definitions with
  | [ def ] ->
      Alcotest.(check string) "def path (confidential filtered)" "lib/def.ml"
        def.path;
      Alcotest.(check int) "def line" 14 def.line;
      Alcotest.(check (option string)) "def declaration"
        (Some "let run_turn () = ()") def.declaration;
      Alcotest.(check (option string)) "def comment"
        (Some "(* Main turn entrypoint *)") def.comment
  | [] | _ :: _ :: _ ->
      Alcotest.fail "expected exactly 1 non-confidential definition");
  (match decoded_scoped.other_places with
  | [ other ] ->
      Alcotest.(check string) "other path (confidential filtered)" "lib/use.ml"
        other.path;
      Alcotest.(check (list int)) "other lines" [ 9; 22 ] other.lines
  | [] | _ :: _ :: _ ->
      Alcotest.fail "expected exactly 1 non-confidential other_place");
  let decoded_root = decode_with ~path:None in
  Alcotest.(check (option string)) "root path decodes as None" None
    decoded_root.path

(* The context projection reads the keeper's turn-record store, so the
   roster cases run against a throwaway workspace. *)
let with_temp_workspace f =
  let path = Filename.temp_file "tui-wire-roundtrip-" ".dir" in
  Sys.remove path;
  Sys.mkdir path 0o700;
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree path)
    (fun () -> f (Masc.Workspace.default_config path))

let trace_id = "trace-1781200000000-00000"
let record_ts = 1_781_200_000.0

let turn_record ~keeper ?(absolute_turn = 7) ?(input_tokens = Some 40_000)
    ?(context_window = Some 200_000) ?(provider_context_window = None)
    ?(usage_scope = Runtime_usage_scope.Per_request)
    ?(input_provenance = Some Turn_input_provenance.Measured_request) () :
    Turn_record.t =
  {
    request_observations = [];
    execution_ids = [];
    keeper;
    agent_name = keeper ^ "-agent";
    turn_kind = Turn_record.Direct;
    trace_id;
    absolute_turn;
    turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn;
    prompt_link = Prompt_capture_link.Legacy_prompt_link;
    blocks =
      [
        {
          Turn_record.block = Prompt_block_id.Keeper_instructions;
          bytes = 4;
          digest = String.make 64 'a';
        };
      ];
    input_components =
      Some [ { component = Turn_record.Tool_schemas; bytes = 8192 } ];
    tool_surface_ref = None;
    runtime_profile = "glm-coding.glm-5-turbo";
    selected_model = Some "glm-5-turbo";
    finish_reason = Some "completed";
    context_window;
    provider_context_window;
    price_input_per_million = None;
    price_output_per_million = None;
    request_latency_ms = Some 1234;
    ttfrc_ms = None;
    request_wire_observation =
      Some { runtime_profile = "glm-coding.glm-5-turbo"; body_bytes = 560_513 };
    model_input_window = None;
    response_observed_model_input = None;
    refused_model_input = None;
    raw_trace_run_ref = None;
    sampling =
      {
        temperature = None;
        top_p = None;
        max_tokens = None;
        enable_thinking = Some true;
      };
    usage =
      {
        input_tokens;
        output_tokens = Some 412;
        cache_creation_input_tokens = None;
        cache_read_input_tokens = Some 15_000;
        scope = usage_scope;
        input_provenance;
      };
    turn_output_tokens = None;
    causal_origin = None;
    ts = record_ts;
  }

let append_record config (record : Turn_record.t) =
  Dated_jsonl.append
    (Masc.Keeper_types_support.keeper_turn_record_store config record.keeper)
    (Turn_record.to_json record)

let gql_context_of_rest_fields fields =
  let find k = List.assoc_opt k fields |> Option.value ~default:`Null in
  let provenance =
    match find "context_provenance" with
    | `String "measured" -> `String "MEASURED"
    | `String "estimated" -> `String "ESTIMATED"
    | _ -> `String "UNAVAILABLE"
  in
  let nested =
    match find "context" with
    | `Assoc cs -> cs
    | _ -> []
  in
  let find_nested k = List.assoc_opt k nested |> Option.value ~default:`Null in
  `Assoc
    [ "contextRatio", find "context_ratio"
    ; "contextTokens", find "context_tokens"
    ; "contextMax", find "context_max"
    ; "provenance", provenance
    ; "estimatedContextRatio", find "estimated_context_ratio"
    ; "metricsUnavailableReason", find "context_metrics_unavailable_reason"
    ; "observedAt", find_nested "observed_at"
    ; "absoluteTurn", find_nested "absolute_turn"
    ]

let keeper_row name context_fields =
  `Assoc
    [ "name", `String name
    ; ( "observation"
      , `Assoc
          [ "__typename", `String "KeeperRosterReady"
          ; "group", `Null
          ; "meta", `Assoc [ "sandboxProfile", `String "docker" ]
          ; "phase", `String "running"
          ; "health", `String "healthy"
          ; "paused", `Bool false
          ; "nextAction", `Null
          ; "lastFailure", `Null
          ; "runtimeBlockerSummary", `Null
          ; "runtimeBlockerSignature", `Null
          ; "bootRefusal", `Null
          ; "attention", `Assoc [ "state", `String "CLEAR" ]
          ; "runtimeLaneObservationJson", `Null
          ; ( "runtimePathRest"
            , `Assoc
                [ "status", `String "SERVING"
                ; "runtimeId", `String "glm-coding.glm-5-turbo"
                ; "releaseAt", `Null
                ; "releaseBasis", `Null
                ] )
          ; "operatorDisposition", `Null
          ; "operatorDispositionReason", `Null
          ; "failingSince", `Null
          ; "turnFailureStreak", `Null
          ; "recentTurns", `Null
          ; "keepaliveRunning", `Bool true
          ; "activationMode", `String "autonomous"
          ; "runtimeId", `String "glm-coding.glm-5-turbo"
          ; "context", gql_context_of_rest_fields context_fields
          ; "candleBalanceMilli", `Null
          ] )
    ]

let gql_roster_envelope ?(owner = "owner") ?name ?(truncated = false) ?candle
    ~total rows =
  `Assoc
    [ ( "data"
      , `Assoc
          [ ( "keepers"
            , `Assoc
                [ "observerInstanceId", `String owner
                ; "members", `List rows
                ; "total", `Int total
                ; "truncated", `Bool truncated
                ; "name", (match name with Some n -> `String n | None -> `Null)
                ; "candle", Option.value ~default:`Null candle
                ] )
          ] )
    ]

(* Query.keepers: every ready row carries the context projection, and a keeper
   whose meta did not read is a KeeperRosterUnreadable row that must not fail
   the rest of the roster. *)
let test_keepers_roster_roundtrip () =
  with_temp_workspace (fun config ->
      append_record config (turn_record ~keeper:"alpha" ());
      append_record config
        (turn_record ~keeper:"beta"
           ~input_provenance:(Some Turn_input_provenance.Context_estimate) ());
      let context name =
        Projection.context_fields ~config ~keeper_name:name
          ~current_trace_id:trace_id
      in
      let error_row_rest =
        Masc.Keeper_tool_surface_ops.keeper_list_error_row_json
          ~persisted_meta:None ~runtime_class:"keeper" config
          (Result.get_ok (Keeper_id.Keeper_name.of_string "broken"))
          "keeper.toml: unknown field model_x"
      in
      let error_message =
        Yojson.Safe.Util.(
          error_row_rest |> member "effective_meta_error" |> member "message"
          |> to_string)
      in
      let error_row =
        `Assoc
          [ "name", `String "broken"
          ; ( "observation"
            , `Assoc
                [ "__typename", `String "KeeperRosterUnreadable"
                ; "effectiveMetaError", `Assoc [ "message", `String error_message ]
                ; "persistedMeta", `Null
                ; "candleBalanceMilli", `Null
                ] )
          ]
      in
      let body =
        gql_roster_envelope ~total:4
          [ keeper_row "alpha" (context "alpha")
          ; keeper_row "beta" (context "beta")
          ; keeper_row "gamma" (Projection.missing_context_fields ())
          ; error_row
          ]
      in
      match Wire_keepers_roster.decode_keepers_roster ~observed_at body with
      | Error e -> Alcotest.fail ("roster decode failed: " ^ e)
      | Ok roster -> (
          Alcotest.(check (list (pair string string)))
            "the error row is an unreadable keeper with its message"
            [ ("broken", "keeper.toml: unknown field model_x") ]
            (List.map
               (fun (u : Wire_keepers_roster.unreadable_keeper) -> (u.name, u.reason))
               roster.unreadable);
          let context_of name =
            match
              List.find_opt
                (fun (k : Wire_keepers_roster.keeper_summary) -> String.equal k.name name)
                roster.keepers
            with
            | Some k -> Observed.to_option k.context
            | None -> Alcotest.fail (name ^ " is missing from the roster")
          in
          (match context_of "alpha" with
          | Some
              (Wire_keepers_roster.Context_measured
                 { ratio; tokens; window; absolute_turn; measured_at_unix }) ->
              Alcotest.(check (option (float 1e-9)))
                "measured ratio is tokens over window" (Some 0.2) ratio;
              Alcotest.(check int) "measured tokens" 40_000 tokens;
              Alcotest.(check (option int)) "window" (Some 200_000) window;
              Alcotest.(check (option int)) "turn" (Some 7) absolute_turn;
              Alcotest.(check (option (float 1.0)))
                "measured at the record's time" (Some record_ts) measured_at_unix
          | Some (Wire_keepers_roster.Context_not_measured _) | None ->
              Alcotest.fail "alpha's context decodes as measured");
          (match context_of "beta" with
          | Some
              (Wire_keepers_roster.Context_not_measured
                 { reason = Wire_keepers_roster.Context_input_estimate; estimated_ratio })
            ->
              Alcotest.(check (option (float 1e-9)))
                "the estimate comes with the reason" (Some 0.2) estimated_ratio
          | Some
              (Wire_keepers_roster.Context_not_measured _ | Wire_keepers_roster.Context_measured _)
          | None ->
              Alcotest.fail "beta's context decodes as an input estimate");
          match context_of "gamma" with
          | Some
              (Wire_keepers_roster.Context_not_measured
                 {
                   reason = Wire_keepers_roster.Context_measurement_missing;
                   estimated_ratio = None;
                 }) ->
              ()
          | Some
              (Wire_keepers_roster.Context_not_measured _ | Wire_keepers_roster.Context_measured _)
          | None ->
              Alcotest.fail "gamma's context decodes as a missing measurement"))

(* A Keeper declared in config that has never started is a whole roster row
   built by Keeper_declared_roster.to_json, with no runtime fields (#55725).
   It decodes into [declared] beside the readable rows, a named read answers
   it, and a requirement the TUI does not know fails the decode. *)
let test_declared_keepers_roster_roundtrip () =
  let module Declared = Masc.Keeper_declared_roster in
  let gql_req_of_rest = function
    | `String "runtime_check_required" -> `String "RUNTIME_CHECK_REQUIRED"
    | `String "sandbox_check_required" -> `String "SANDBOX_CHECK_REQUIRED"
    | `String "declaration_invalid" -> `String "DECLARATION_INVALID"
    | other -> other
  in
  let declared_member name preparation_requirements =
    `Assoc
      [ "name", `String name
      ; ( "observation"
        , `Assoc
            [ "__typename", `String "KeeperRosterDeclared"
            ; "preparationRequirements", `List preparation_requirements
            ; "bootRefusal", `Null
            ; "candleBalanceMilli", `Null
            ] )
      ]
  in
  let declared_row name requirements =
    let rest =
      Declared.to_json
        { Declared.name = Result.get_ok (Keeper_id.Keeper_name.of_string name)
        ; group = Declared.Group_declared (Some "ops")
        ; requirements
        }
    in
    declared_member name
      Yojson.Safe.Util.(
        rest |> member "preparation_requirements" |> to_list
        |> List.map gql_req_of_rest)
  in
  let imp =
    declared_row "imp" [ Declared.Runtime_check_required; Declared.Sandbox_check_required ]
  in
  let zed =
    declared_row "zed"
      [
        Declared.Declaration_invalid;
        Declared.Runtime_check_required;
        Declared.Sandbox_check_required;
      ]
  in
  let words (d : Wire_keepers_roster.declared_keeper) =
    ( d.name,
      List.map
        (function
          | Wire_keepers_roster.Runtime_check_required -> "runtime"
          | Wire_keepers_roster.Sandbox_check_required -> "sandbox"
          | Wire_keepers_roster.Declaration_invalid -> "invalid")
        d.requirements )
  in
  let roster rows = gql_roster_envelope ~total:(List.length rows) rows in
  (match
     Wire_keepers_roster.decode_keepers_roster ~observed_at
       (roster
          [ keeper_row "alpha" (Projection.missing_context_fields ()); imp; zed ])
   with
  | Error e -> Alcotest.fail ("roster decode failed: " ^ e)
  | Ok decoded ->
      Alcotest.(check (list string)) "the runtime row is a keeper" [ "alpha" ]
        (List.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name) decoded.keepers);
      Alcotest.(check (list (pair string (list string))))
        "declaration rows keep their name and what they still need"
        [ ("imp", [ "runtime"; "sandbox" ]); ("zed", [ "invalid"; "runtime"; "sandbox" ]) ]
        (List.map words decoded.declared));
  (match
     Wire_keepers_roster.decode_named_roster_row ~keeper:"imp" ~observer_instance_id:"owner"
       ~observed_at
       (gql_roster_envelope ~owner:"owner" ~name:"imp" ~total:1 [ imp ])
   with
  | Ok (Wire_keepers_roster.Declared_only (d, extras), None) ->
      Alcotest.(check bool) "a declaration has no observed sandbox" true
        (Option.is_none extras.sandbox_profile);
      Alcotest.(check (pair string (list string)))
        "a named read answers the declaration row" ("imp", [ "runtime"; "sandbox" ])
        (words d)
  | Ok
      ( ( Wire_keepers_roster.Declared_only _ | Wire_keepers_roster.Listed _ | Wire_keepers_roster.Unreadable _
        | Wire_keepers_roster.Not_listed ),
        _ ) ->
      Alcotest.fail "the named read is not the declaration row"
  | Error e -> Alcotest.fail ("named row decode failed: " ^ e));
  let unknown = declared_member "imp" [ `String "PRAY" ] in
  match Wire_keepers_roster.decode_keepers_roster ~observed_at (roster [ unknown ]) with
  | Ok _ -> Alcotest.fail "an unknown requirement was accepted"
  | Error _ -> ()

(* Query.keeperTurnRecords through the real executor: the field reads the
   Keeper's turn-record store, oldest first, and counts the rows it cannot
   read. Only a per-request input the provider measured, within the window,
   counts as a fill. *)
let turn_records_answer ~config ~reads_keeper ~keeper ~limit =
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(operator_caller ())
      ~reads_keeper
      ~variables_json:(`Assoc [ ("keeper", `String keeper); ("limit", `Int limit) ])
      ~query:Masc_tui_protocol.Keeper_turn_records_graphql_query.query ()
  in
  Alcotest.(check bool) "HTTP 200" true (response.status = `OK);
  Yojson.Safe.from_string response.body

let test_turn_records_roundtrip () =
  with_temp_workspace (fun config ->
      List.iter (append_record config)
        [
          turn_record ~keeper:"alpha" ~absolute_turn:5 ();
          turn_record ~keeper:"alpha" ~absolute_turn:6
            ~input_provenance:(Some Turn_input_provenance.Context_estimate) ();
          turn_record ~keeper:"alpha" ~absolute_turn:7
            ~usage_scope:Runtime_usage_scope.Conversation_cumulative ();
          turn_record ~keeper:"alpha" ~absolute_turn:8
            ~provider_context_window:(Some 100_000) ();
          turn_record ~keeper:"alpha" ~absolute_turn:9
            ~input_tokens:(Some 250_000) ();
        ];
      Dated_jsonl.append
        (Masc.Keeper_types_support.keeper_turn_record_store config "alpha")
        (`Assoc [ ("not_a_turn_record", `Bool true) ]);
      let read ~reads ~limit =
        Wire_turn_context_fill.decode_keeper_turn_records
          (turn_records_answer ~config ~reads_keeper:(String.equal reads)
             ~keeper:"alpha" ~limit)
      in
      let turns (decoded : Wire_turn_context_fill.keeper_turn_records) =
        List.map
          (fun (r : Wire_turn_context_fill.turn_record_row) -> r.absolute_turn)
          decoded.rows
      in
      (match read ~reads:"alpha" ~limit:50 with
      | Error e -> Alcotest.fail ("turn records decode failed: " ^ e)
      | Ok decoded ->
          Alcotest.(check string) "keeper" "alpha" decoded.keeper;
          Alcotest.(check int) "skipped rows" 1 decoded.skipped_rows;
          Alcotest.(check (list int)) "turns, oldest first" [ 5; 6; 7; 8; 9 ]
            (turns decoded);
          Alcotest.(check (list (option (float 1e-9))))
            "fill per turn: measured, estimate, cumulative, provider window, \
             over the window"
            [ Some 0.2; None; None; Some 0.4; None ]
            (List.map Wire_turn_context_fill.turn_record_context_fill decoded.rows));
      (match read ~reads:"alpha" ~limit:2 with
      | Error e -> Alcotest.fail ("limited decode failed: " ^ e)
      | Ok limited ->
          Alcotest.(check (list int)) "a limit of two keeps the newest turn"
            [ 9 ] (turns limited);
          Alcotest.(check int) "and counts the unreadable row" 1
            limited.skipped_rows);
      match read ~reads:"beta" ~limit:50 with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "a denied Keeper's records were decoded")

(* The roster's top-level [candle] is Candle_observation.to_json. Only a ready
   ledger carries a supply; off and disabled stay apart from a 0 supply. *)
let test_candle_observation_roundtrip () =
  let gql_candle_of_observation candle =
    let raw = Candle_observation.to_json candle in
    let open Yojson.Safe.Util in
    match raw |> member "status" |> to_string with
    | "off" ->
        `Assoc [ "__typename", `String "KeeperCandleOff"; "status", `String "off" ]
    | "disabled" ->
        `Assoc
          [ "__typename", `String "KeeperCandleDisabled"
          ; "status", `String "disabled"
          ; "reason", raw |> member "reason"
          ]
    | "ready" ->
        `Assoc
          [ "__typename", `String "KeeperCandleReady"
          ; "status", `String "ready"
          ; "issuedMilli", raw |> member "issued_milli"
          ; "burnedMilli", raw |> member "burned_milli"
          ; "circulatingMilli", raw |> member "circulating_milli"
          ]
    | other -> Alcotest.fail ("unexpected candle status: " ^ other)
  in
  let decode candle =
    Result.map
      (fun (extras : Wire_keepers_roster.keeper_roster_extras) -> extras.candle_summary)
      (Wire_keepers_roster.decode_keepers_roster_extras
         (gql_roster_envelope ~candle:(gql_candle_of_observation candle) ~total:0 []))
  in
  Alcotest.(check bool) "off" true
    (decode Candle_observation.Off = Ok (Some Wire_keepers_roster.Candle_off));
  Alcotest.(check bool) "disabled keeps its reason" true
    (decode (Candle_observation.Disabled { reason = "candle.toml unreadable" })
    = Ok (Some (Wire_keepers_roster.Candle_disabled { reason = "candle.toml unreadable" })));
  Alcotest.(check bool) "ready carries the supply" true
    (decode
       (Candle_observation.Ready
          {
            Candle_balance.issued_milli = "10000";
            burned_milli = "2500";
            circulating_milli = "7500";
          })
    = Ok
        (Some
           (Wire_keepers_roster.Candle_ready
              {
                issued_milli = "10000";
                burned_milli = "2500";
                circulating_milli = "7500";
              })))

(* GET /api/v1/keepers/<keeper>/chat/events. The journal rows are written by
   the server's own encoder and served through the route's own query parsing,
   at the paths the TUI builds; the TUI decodes the pages and folds them with
   Cut_reply. The text has to hold every byte the server's own
   Keeper_chat_response_ownership admits from the same events, in order. The
   channel connectors read the same ownership for their live draft only; what
   they deliver is the turn's answer (Keeper_chat_reply_draft). *)
module Chat_events = Masc.Keeper_chat_events
module Chat_event_log = Masc.Keeper_chat_event_log
module Response_ownership = Masc.Keeper_chat_response_ownership
module Chat_operations_http = Server_dashboard_http_keeper_chat_operations
module Wire_chat_journal = Masc_tui_protocol.Wire_chat_journal
module Cut_reply = Masc_tui_store.Cut_reply

(* The ownership fold: Run_started starts over with fresh
   ownership, an attempt boundary retires the owner and starts over, a Stale
   delta is dropped, and Run_finished or Event_error ends the reply. *)
let admitted_reply events =
  let rec fold ~text ~ownership = function
    | [] -> text
    | (event : Chat_events.keeper_chat_event) :: rest -> (
        match event with
        | Chat_events.Run_started _ ->
            fold ~text:"" ~ownership:(Response_ownership.create ()) rest
        | Chat_events.Agent_core_runtime_attempt_started _ ->
            fold ~text:""
              ~ownership:(Response_ownership.retire_attempt ownership)
              rest
        | Chat_events.Text_delta { text = delta; response } -> (
            match Response_ownership.admit ownership response with
            | Response_ownership.Stale -> fold ~text ~ownership rest
            | Response_ownership.Admitted ownership
            | Response_ownership.Server_written ownership ->
                fold ~text:(text ^ delta) ~ownership rest)
        | Chat_events.Run_finished _ | Chat_events.Event_error _ -> text
        | _ -> fold ~text ~ownership rest)
  in
  match fold ~text:"" ~ownership:(Response_ownership.create ()) events with
  | "" -> None
  | text -> Some text

let journal_rows events =
  events
  |> List.mapi (fun seq event ->
         Chat_event_log.journaled_event_to_string
           { Chat_event_log.seq; ts = 1_781_300_000.0 +. Float.of_int seq; event }
         ^ "\n")
  |> String.concat ""

let cut_operation_id = "kmsg-roundtrip-cut"

let tui_reply events =
  let rows = journal_rows events in
  let rec read cut =
    match Cut_reply.next_page cut with
    | None -> cut
    | Some from -> (
        let target =
          Wire_chat_journal.path ~keeper:"alpha" ~operation_id:cut_operation_id
            ~from
        in
        match
          Chat_operations_http.For_testing.events_page_of_request
            ~path:"kmsg-roundtrip-cut.jsonl"
            (Httpun.Request.create `GET target)
            rows
        with
        | Error (_status, code) ->
            Alcotest.failf "the route refused %s: %s" target code
        | Ok body -> (
            match
              Wire_chat_journal.decode_page ~operation_id:cut_operation_id body
            with
            | Ok page -> read (Cut_reply.apply_page page cut)
            | Error detail -> Alcotest.failf "the TUI refused a page: %s" detail))
  in
  Cut_reply.text (read Cut_reply.start)

let observed generation scope =
  Chat_events.Observed_response
    { response_generation = generation; response_scope = scope }

let delta ?(response = Chat_events.Server_text) text =
  Chat_events.Text_delta { text; response }

let run_started =
  Chat_events.Run_started { run_id = "run-cut"; thread_id = "keeper:alpha" }

let attempt_started index =
  Chat_events.Agent_core_runtime_attempt_started
    { runtime_id = Some "runtime-b"; attempt_index = Some index }

let cut = Chat_events.event_error "interrupted"

(* Events the fold passes over, the way they sit between text deltas. *)
let unread_events =
  [
    Chat_events.Text_message_start
      { message_id = "msg-cut"; role = Chat_events.Assistant };
    Chat_events.Agent_core_thinking_delta
      { index = 0; delta = "thinking"
      ; response = { response_generation = 0; response_scope = 0 } };
    Chat_events.Text_message_end;
  ]

let random_journal state =
  let pick list = List.nth list (Random.State.int state (List.length list)) in
  List.init
    (1 + Random.State.int state 40)
    (fun index ->
      let text = Printf.sprintf "<%d>" index in
      match Random.State.int state 20 with
      | 0 -> run_started
      | 1 | 2 -> attempt_started index
      | 3 -> cut
      | 4 | 5 -> pick unread_events
      | 6 | 7 | 8 | 9 | 10 -> delta text
      | _ ->
          delta
            ~response:
              (observed (Random.State.int state 3) (Random.State.int state 4))
            text)

let test_cut_reply_journal_roundtrip () =
  Alcotest.(check int) "the TUI pages at the route's ceiling"
    Chat_event_log.page_max_limit Wire_chat_journal.page_limit;
  let cases =
    [
      ( "streamed text before the cut"
      , [ run_started ] @ unread_events
        @ [ delta "Hel"; delta "lo"; cut; delta "after the cut" ] );
      ( "an attempt boundary"
      , [
          run_started;
          delta ~response:(observed 1 0) "first";
          attempt_started 1;
          delta ~response:(observed 1 0) "late";
          delta ~response:(observed 2 0) "second";
          cut;
        ] );
      ("a new run", [ run_started; delta "a"; run_started; delta "b" ]);
      ( "a finished run"
      , [
          run_started;
          delta "done";
          Chat_events.Run_finished { run_id = "run-cut" };
          delta "late";
        ] );
      ("no text", [ run_started; cut ]);
      ( "three pages"
      , (run_started
        :: List.init
             ((2 * Wire_chat_journal.page_limit) + 3)
             (fun index -> delta (string_of_int (index mod 10))))
        @ [ cut ] );
    ]
  in
  List.iter
    (fun (label, events) ->
      Alcotest.(check (option string)) label (admitted_reply events)
        (tui_reply events))
    cases;
  let state = Random.State.make [| 54492 |] in
  for round = 1 to 300 do
    let events = random_journal state in
    Alcotest.(check (option string))
      (Printf.sprintf "random journal %d" round)
      (admitted_reply events) (tui_reply events)
  done

(* POST /api/v1/keepers/chat/stream live AG-UI SSE projection:
   Server_keeper_chat_agui_projection.project -> Ag_ui.event_to_json ->
   Wire_chat_stream.decode_chat_stream_chunk -> Fleet_chat_stream.apply_chat_stream_chunk.
   Live streaming text must equal [admitted_reply] across runtime attempt
   retries, superseded response generations/scopes, and post-terminal frames. *)
module Agui_projection = Server_keeper_chat_agui_projection
module Fleet_state = Masc_tui_store.Fleet_state
module Fleet_chat_stream = Masc_tui_store.Fleet_chat_stream

let tui_live_stream_reply events =
  let _, fleet =
    List.fold_left
      (fun (proj, fleet) (seq, event) ->
        let proj, agui_frames =
          Agui_projection.project ~seq ~timestamp:1_781_300_000.0
            ~redact_text:Fun.id proj event
        in
        let fleet =
          List.fold_left
            (fun fleet (_, agui_ev) ->
              let json = Ag_ui.event_to_json agui_ev in
              match Wire_chat_stream.decode_chat_stream_chunk json with
              | Ok chunk ->
                  Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"alpha"
                    ~request_id:cut_operation_id chunk fleet
              | Error detail ->
                  Alcotest.failf
                    "the TUI refused a projected AG-UI frame: %s (%s)" detail
                    (Yojson.Safe.to_string json))
            fleet agui_frames
        in
        (proj, fleet))
      ( Agui_projection.initial
      , Fleet_chat_stream.start_chat_stream ~keeper:"alpha"
          ~request_id:cut_operation_id Fleet_state.empty )
      (* The bus numbers a stream's events from 0. *)
      (List.mapi (fun seq event -> seq, event) events)
  in
  match Fleet_state.String_map.find_opt "alpha" fleet.chat_streams with
  | Some buf when not (String.equal buf.text "") -> Some buf.text
  | Some _ | None -> None

(* The events up to the first turn end, that end included: the stretch
   [admitted_reply] folds. A Keeper chat response runs past a turn's end to
   the run's end, which the operation record builds, and a later turn
   replaces what the TUI shows; [admitted_reply] holds one turn's. *)
let through_first_turn_end events =
  let rec go acc = function
    | [] -> List.rev acc
    | ((Chat_events.Run_finished _ | Chat_events.Event_error _) as turn_end) :: _ ->
        List.rev (turn_end :: acc)
    | event :: rest -> go (event :: acc) rest
  in
  go [] events

let test_live_chat_stream_ownership_roundtrip () =
  let cases =
    [
      ( "live stream before cut"
      , [ run_started ] @ unread_events
        @ [ delta "Hel"; delta "lo"; cut; delta "after the cut" ] );
      ( "live stream runtime attempt retry retires attempt 1"
      , [
          run_started;
          delta ~response:(observed 1 0) "first";
          attempt_started 1;
          delta ~response:(observed 1 0) "late";
          delta ~response:(observed 2 0) "second";
          Chat_events.Run_finished { run_id = "run-cut" };
        ] );
      ( "live stream runtime attempt with None runtime_id"
      , [
          run_started;
          delta ~response:(observed 1 0) "stale";
          Chat_events.Agent_core_runtime_attempt_started
            { runtime_id = None; attempt_index = Some 2 };
          delta ~response:(observed 1 0) "dropped";
          delta ~response:(observed 2 0) "fresh";
        ] );
      ("live stream new run resets", [ run_started; delta "a"; run_started; delta "b" ]);
      ( "live stream finished run ignores late delta"
      , [
          run_started;
          delta "done";
          Chat_events.Run_finished { run_id = "run-cut" };
          delta "late";
        ] );
      ("live stream no text", [ run_started; cut ]);
    ]
  in
  List.iter
    (fun (label, events) ->
      Alcotest.(check (option string)) label (admitted_reply events)
        (tui_live_stream_reply events))
    cases;
  Alcotest.(check (option string)) "a later turn replaces the text of a turn that ended"
    (Some "b")
    (tui_live_stream_reply
       [ run_started; delta "a"; Chat_events.Run_finished { run_id = "run-cut" };
         run_started; delta "b"; Chat_events.Run_finished { run_id = "run-cut" } ]);
  let state = Random.State.make [| 54530 |] in
  for round = 1 to 300 do
    (* A live stream starts with its turn's Run_started: the route and the
       autonomous stream publish it before any text, and the projection gives
       text outside an open turn no frame. *)
    let events = through_first_turn_end (run_started :: random_journal state) in
    Alcotest.(check (option string))
      (Printf.sprintf "random live stream %d" round)
      (admitted_reply events) (tui_live_stream_reply events)
  done

(* Query.keeperTurns: Keeper_turn_preview and Keeper_turn_slot.turn_lane projected
   through GraphQL round-trip cleanly into Wire_keeper_turns.active_turn. *)
let check_keeper_turns_preview_roundtrip phase expected =
  let module Preview = Masc.Keeper_turn_preview in
  let gql_lane = function
    | Masc.Keeper_turn_slot.Autonomous -> "AUTONOMOUS"
    | Masc.Keeper_turn_slot.Chat_operation -> "CHAT_OPERATION"
    | Masc.Keeper_turn_slot.Maintenance -> "MAINTENANCE"
  in
  let gql_activity = function
    | Preview.Preparing -> "PREPARING"
    | Preview.Awaiting_response -> "AWAITING_RESPONSE"
    | Preview.Receiving_response -> "RECEIVING_RESPONSE"
    | Preview.Tool_observed -> "TOOL_OBSERVED"
    | Preview.Failed -> "FAILED"
  in
  let gql_prep_phase = function
    | Preview.Task_preparation -> "TASK"
    | Preview.World_preparation -> "WORLD"
    | Preview.Context_preparation -> "CONTEXT"
    | Preview.Prompt_preparation -> "PROMPT"
    | Preview.Tool_preparation -> "TOOLS"
    | Preview.Skill_preparation -> "SKILLS"
    | Preview.Lane_inputs_preparation -> "LANE_INPUTS"
    | Preview.Workspace_memory_preparation -> "WORKSPACE_MEMORY"
    | Preview.Wiki_preparation -> "WIKI"
    | Preview.Addon_start_wait -> "ADDON_START_WAIT"
  in
  let gql_prep_state = function
    | Preview.Preparation_active -> "ACTIVE"
    | Preview.Preparation_finished { outcome = Preview.Prepared; _ } -> "PREPARED"
    | Preview.Preparation_finished { outcome = Preview.Rejected; _ } -> "REJECTED"
    | Preview.Preparation_finished { outcome = Preview.Raised; _ } -> "RAISED"
    | Preview.Preparation_finished { outcome = Preview.Cancelled; _ } -> "CANCELLED"
  in
  let gql_open_activity = function
    | Preview.Response_open r ->
        let channel, prefill =
          match r.channel with
          | Preview.No_content -> ("NO_CONTENT", `Null)
          | Preview.Prefill { processed_tokens; total_tokens; _ } ->
              ( "PREFILL",
                `Assoc
                  [
                    ("processedTokens", `Int processed_tokens);
                    ("totalTokens", `Int total_tokens);
                  ] )
          | Preview.Thinking -> ("THINKING", `Null)
          | Preview.Text -> ("TEXT", `Null)
        in
        `Assoc
          [
            ("__typename", `String "KeeperTurnOpenResponse");
            ("channel", `String channel);
            ("prefill", prefill);
            ("startedAtUnix", `Float r.started_at);
            ("sinceUnix", `Float r.since);
          ]
    | Preview.Tool_open t ->
        let stage =
          match t.stage with
          | Preview.Tool_requested -> "REQUESTED"
          | Preview.Tool_executing -> "EXECUTING"
        in
        let opt_str = function Some s -> `String s | None -> `Null in
        `Assoc
          [
            ("__typename", `String "KeeperTurnOpenTool");
            ("toolUseId", opt_str t.tool_use_id);
            ("name", `String t.tool_name);
            ("stage", `String stage);
            ("startedAtUnix", `Float t.started_at);
            ("sinceUnix", `Float t.since);
            ("cohort", `Null);
            ("reach", opt_str (Option.map Masc.Keeper_tool_reach.to_wire t.reach));
          ]
  in
  let gql_preview (p : Preview.t) =
    let opt_str = function Some s -> `String s | None -> `Null in
    let prep =
      match p.preparation with
      | None -> `Null
      | Some pr ->
          `Assoc
            [
              ("phase", `String (gql_prep_phase pr.phase));
              ("startedAtUnix", `Float pr.started_at);
              ("state", `String (gql_prep_state pr.state));
            ]
    in
    let work =
      match p.work_context with
      | None -> `Null
      | Some w ->
          `Assoc
            [
              ("taskId", opt_str w.task_id);
              ( "startReasons",
                `List (List.map (fun s -> `String s) w.start_reasons) );
            ]
    in
    `Assoc
      [
        ("statusText", `String (Preview.status_text p));
        ("activity", `String (gql_activity p.activity));
        ("openActivities", `List (List.map gql_open_activity p.open_activities));
        ("textTail", `String p.text_tail);
        ("lastTool", opt_str p.last_tool);
        ("lastFailure", opt_str p.last_failure);
        ("updatedAtUnix", `Float p.updated_at);
        ("revision", `Int p.revision);
        ("preparation", prep);
        ("workContext", work);
      ]
  in
  let writer =
    Preview.reset ~base_path:"/tmp/wire-rt" ~keeper_name:"roundtrip-keeper"
      ~execution_scope:None ~turn_ref:None ~now:1795503000.0
      ~redaction:Masc.Keeper_secret_redaction.empty
  in
  Preview.note_work_context ~writer
    { task_id = Some "task-42"; start_reasons = [ "scheduled_automation_due"; "scheduled_autonomous_turn" ] };
  Preview.note_attempt ~writer:(Some writer) ~now:1795503001.0
    ~runtime_id:"ollama-rt" ~checkpoint_owner:Runtime_execution.Masc_agent_core;
  Preview.note_tool_started ~writer:(Some writer) ~now:1795503002.0 ~tool_use_id:None
    ~tool_name:"Execute" ~cohort:None ~reach:None;
  Preview.note_request ~writer:(Some writer) ~now:1795503003.0;
  Preview.note_text ~writer:(Some writer) ~now:1795503004.0
    "Streaming summary line";
  let snap_stream = Preview.snapshot writer in
  let prep_snap =
    let prep_writer =
      Preview.reset ~base_path:"/tmp/wire-rt" ~keeper_name:"roundtrip-prep"
        ~execution_scope:None ~turn_ref:None ~now:1795503010.0
        ~redaction:Masc.Keeper_secret_redaction.empty
    in
    Preview.with_preparation ~writer:(Some prep_writer) ~turn_ref:None
      ~phase (fun () -> Preview.snapshot prep_writer)
  in
  let stream_preview = Preview.to_json prep_snap in
  let update =
    `Assoc [ "owner_key", `String (String.make 64 'a'); "preview", stream_preview ]
  in
  (match Wire_keeper_turns.decode_turn_preview_update update with
   | Ok { preview = { preparation = Some p; _ }; _ } ->
     Alcotest.(check bool) "the stream and snapshot agree on the phase" true
       (Wire_keeper_turns.equal_turn_preparation_phase p.phase expected)
   | Ok _ -> Alcotest.fail "missing stream preparation"
   | Error detail -> Alcotest.fail detail);
  (match phase with
   | Preview.Addon_start_wait ->
     let open Yojson.Safe.Util in
     Alcotest.(check string) "old readers still see the preparing activity" "preparing"
       (stream_preview |> member "activity" |> to_string);
     Alcotest.(check bool) "old stream readers never decode an unsupported phase" true
       (member "preparation" stream_preview = `Null)
   | Preview.Task_preparation | World_preparation | Context_preparation | Prompt_preparation
   | Tool_preparation | Skill_preparation | Lane_inputs_preparation
   | Workspace_memory_preparation | Wiki_preparation -> ());
  let envelope =
    `Assoc
      [
        ( "data",
          `Assoc
            [
              ( "keeperTurns",
                `Assoc
                  [
                    ("observerInstanceId", `String "obs-rt-1");
                    ( "keepers",
                      `List
                        [
                          `Assoc
                            [
                              ("__typename", `String "KeeperTurnReady");
                              ("keeperName", `String "roundtrip-keeper");
                              ("chatControlToken", `String "ctrl-rt-1");
                              ( "turn",
                                `Assoc
                                  [
                                    ( "lane",
                                      `String
                                        (gql_lane Masc.Keeper_turn_slot.Autonomous) );
                                    ("turnRef", `String "trace-rt#42");
                                    ("startedAtUnix", `Float 1795503000.0);
                                    ("interruptToken", `String "itok-rt-1");
                                    ( "previewObservedThrough",
                                      `Int snap_stream.revision );
                                    ("preview", gql_preview snap_stream);
                                  ] );
                            ];
                          `Assoc
                            [
                              ("__typename", `String "KeeperTurnReady");
                              ("keeperName", `String "roundtrip-prep");
                              ("chatControlToken", `String "ctrl-rt-2");
                              ( "turn",
                                `Assoc
                                  [
                                    ( "lane",
                                      `String
                                        (gql_lane Masc.Keeper_turn_slot.Chat_operation)
                                    );
                                    ("turnRef", `Null);
                                    ("startedAtUnix", `Float 1795503010.0);
                                    ("interruptToken", `String "itok-rt-2");
                                    ( "previewObservedThrough",
                                      `Int prep_snap.revision );
                                    ("preview", gql_preview prep_snap);
                                  ] );
                            ];
                        ] );
                  ] );
            ] );
      ]
  in
  match Wire_keeper_turns.decode_keeper_turns envelope with
  | Error e -> Alcotest.fail ("decode_keeper_turns roundtrip failed: " ^ e)
  | Ok [ r1; r2 ] -> (
      (match r1.state with
      | Wire_keeper_turns.Turn_active t -> (
          Alcotest.(check bool) "Autonomous maps to Lane_proactive" true
            (Wire_keeper_turns.equal_turn_lane t.lane Wire_keeper_turns.Lane_proactive);
          Alcotest.(check (option string)) "turn_ref preserved"
            (Some "trace-rt#42") t.turn_ref;
          Alcotest.(check (option int)) "the preview observation revision survives decoding"
            (Some snap_stream.revision) t.preview_observed_through;
          match t.preview with
          | Some p ->
              Alcotest.(check (option int)) "preview revision preserved"
                (Some snap_stream.revision) p.revision;
              (* The turn's text is recorded once the model's turn is over, so
                 the response has ended and the preview waits (#54744). *)
              Alcotest.(check bool) "the turn text ends the response" true
                (Wire_keeper_turns.equal_turn_preview_activity p.activity
                   Wire_keeper_turns.Preview_waiting);
              Alcotest.(check (option string)) "last_tool preserved"
                (Some "Execute") p.last_tool;
              Alcotest.(check string) "text_tail preserved"
                "Streaming summary line" p.text_tail;
              (match p.work_context with
               | None -> Alcotest.fail "owned work context missing"
               | Some work ->
                   Alcotest.(check (option string)) "Task reference stays with its turn"
                     (Some "task-42") work.task_id;
                   Alcotest.(check (list string)) "decision inputs cross the wire"
                     [ "scheduled_automation_due"; "scheduled_autonomous_turn" ]
                     (List.map Wire_keeper_turns.start_reason_to_string work.start_reasons))
          | None -> Alcotest.fail "expected preview on r1")
      | Wire_keeper_turns.Turn_idle | Wire_keeper_turns.Turn_unavailable _ ->
          Alcotest.fail "expected Turn_active for r1");
      match r2.state with
      | Wire_keeper_turns.Turn_active t -> (
          Alcotest.(check bool) "Chat_operation maps to Lane_chat" true
            (Wire_keeper_turns.equal_turn_lane t.lane Wire_keeper_turns.Lane_chat);
          match t.preview with
          | Some { preparation = Some prep; work_context; _ } ->
              Alcotest.(check bool) "another writer cannot borrow work context"
                true (Option.is_none work_context);
              Alcotest.(check bool) "preparation phase survives the wire" true
                (Wire_keeper_turns.equal_turn_preparation_phase prep.phase expected);
              Alcotest.(check bool) "active preparation maps to Prep_active"
                true
                (Wire_keeper_turns.equal_turn_preparation_state prep.state
                   Wire_keeper_turns.Prep_active)
          | Some { preparation = None; _ } | None ->
              Alcotest.fail "expected active preparation on r2")
      | Wire_keeper_turns.Turn_idle | Wire_keeper_turns.Turn_unavailable _ ->
          Alcotest.fail "expected Turn_active for r2")
  | Ok _ -> Alcotest.fail "expected exactly two keeper turn rows"

let test_keeper_turns_preview_roundtrip () =
  check_keeper_turns_preview_roundtrip Masc.Keeper_turn_preview.Context_preparation
    Wire_keeper_turns.Prep_context;
  check_keeper_turns_preview_roundtrip Masc.Keeper_turn_preview.Addon_start_wait
    Wire_keeper_turns.Prep_addon_start_wait

(* POST /api/v1/keepers/:name/directive: TUI directive encoder matches the
   server's workspace precondition validation and Resume_owner parser. *)
let test_keeper_lifecycle_directive_roundtrip () =
  with_workspace @@ fun config expected_workspace ->
  let resume_body =
    Wire_keeper_lifecycle.encode_keeper_lifecycle_body
      ~expected_workspace
      (Wire_keeper_lifecycle.Keeper_resume { operator_operation_id = "op-rt-resume-1" })
  in
  (match Workspace.validate_expected_workspace ~config resume_body with
  | Error _ ->
      Alcotest.fail "server validate_expected_workspace rejected TUI resume body"
  | Ok validated -> (
      match
        Server_dashboard_http_keeper_api_post.For_testing.parse_resume_request
          validated
      with
      | Ok op_id ->
          Alcotest.(check string) "server parsed operator_operation_id"
            "op-rt-resume-1" op_id
      | Error err ->
          Alcotest.fail ("server parse_resume_request rejected TUI body: " ^ err)));
  (* Plain wakeup & pause bodies pass workspace precondition and fail only with
     "request is not Resume_owner" (meaning server parsed them as Plain_directive!). *)
  List.iter
    (fun (label, op) ->
      let body =
        Wire_keeper_lifecycle.encode_keeper_lifecycle_body ~expected_workspace op
      in
      match Workspace.validate_expected_workspace ~config body with
      | Error _ ->
          Alcotest.fail
            ("server validate_expected_workspace rejected " ^ label)
      | Ok validated -> (
          match
            Server_dashboard_http_keeper_api_post.For_testing.parse_resume_request
              validated
          with
          | Error "request is not Resume_owner" -> ()
          | Ok _ -> Alcotest.fail (label ^ " must not parse as Resume_owner")
          | Error other ->
              Alcotest.fail
                (Printf.sprintf "server rejected %s directive: %s" label other)))
    [
      ("wakeup", Wire_keeper_lifecycle.Keeper_wakeup);
      ("pause", Wire_keeper_lifecycle.Keeper_pause);
    ];
  let other : Wire_common.expected_workspace =
    { base_path = expected_workspace.base_path; masc_root = "/nonexistent/other/.masc" }
  in
  let open Wire_keeper_lifecycle in
  List.iter (fun op ->
    let body expected_workspace = encode_keeper_lifecycle_body ~expected_workspace op in
    let label = action_name op in
    Alcotest.(check bool) (label ^ " refuses a different MASC root") true
      (match Workspace.validate_expected_workspace ~config (body other) with
       | Error Workspace.Workspace_precondition_failed -> true
       | Error Workspace.Invalid_workspace_precondition | Ok _ -> false);
    match Workspace.validate_expected_workspace ~config (body expected_workspace) with
    | Error _ -> Alcotest.fail ("expected workspace rejected for " ^ label)
    | Ok validated ->
        Alcotest.(check bool) (label ^ " consumes the condition before forwarding") false
          (List.mem "expected_workspace" (Yojson.Safe.Util.keys validated));
        (match op with
         | Keeper_clear { reason; preserve_system_prompt } ->
             Alcotest.(check bool) "the preservation flag and reason survive" true
               Yojson.Safe.Util.(member "reason" validated = `String reason
                                  && member "preserve_system_prompt" validated = `Bool preserve_system_prompt)
         | Keeper_boot | Keeper_up | Keeper_reset | Keeper_shutdown ->
             Alcotest.(check bool) "no additional options" true (validated = `Assoc [])
         | Keeper_pause | Keeper_resume _ | Keeper_wakeup -> ()))
    [ Keeper_boot; Keeper_up; Keeper_reset; Keeper_shutdown; Keeper_wakeup; Keeper_pause;
      Keeper_resume { operator_operation_id = "op-rt-resume-1" };
      Keeper_clear { reason = "clear"; preserve_system_prompt = true } ]

(* Settings tui.* enum parity: every canonical TUI enum list matches the
   server's Board_dispatch / Tui_preference parsers and wire codecs 1:1 so
   adding or renaming an enum on either side fails here immediately. *)
let test_tui_settings_enum_parity_roundtrip () =
  let module Bd = Masc.Board_dispatch in
  let module Tp = Masc.Tui_preference in
  let sort_uniq xs = List.sort_uniq String.compare xs in
  (* Exhaustiveness witnesses: adding a constructor on either server or TUI
     triggers -warn-error +a (Warning 8) here immediately. *)
  let sort_order_string = function
    | (Bd.Hot | Bd.Trending | Bd.Recent | Bd.Updated | Bd.Discussed) as o ->
        Bd.sort_order_to_string o
  in
  let server_lang_string = function
    | (Tp.Lang_ko | Tp.Lang_en) as l -> Tp.language_to_string l
  in
  let tui_lang_string = function
    | (Say.Lang_ko | Say.Lang_en) as l -> Say.lang_code l
  in
  (* 1. tui.board_sort <-> Board_dispatch.sort_order & Tui_preference.change_of_yojson *)
  Alcotest.(check (list string))
    "Config_store.valid_board_sort_values matches Board_dispatch.valid_sort_order_strings"
    (sort_uniq Bd.valid_sort_order_strings)
    (sort_uniq Config_store.valid_board_sort_values);
  List.iter
    (fun raw ->
      (match Bd.sort_order_of_string_opt raw with
      | Some order ->
          Alcotest.(check string)
            ("Board_dispatch round-trip for " ^ raw)
            raw (sort_order_string order)
      | None ->
          Alcotest.fail
            ("Board_dispatch.sort_order_of_string_opt rejected " ^ raw));
      let wire_json =
        Wire_config.encode_tui_preference_change (Wire_config.Pref_board_sort raw)
      in
      match Tp.change_of_yojson wire_json with
      | Ok (Tp.Board_sort_chosen order) ->
          Alcotest.(check string)
            ("Tui_preference board_sort wire round-trip for " ^ raw)
            raw (sort_order_string order)
      | Ok (Tp.Theme_chosen _ | Tp.Language_chosen _) ->
          Alcotest.fail ("unexpected preference variant for board_sort " ^ raw)
      | Error err ->
          Alcotest.fail
            (Printf.sprintf "Tui_preference.change_of_yojson rejected board_sort %S: %s"
               raw err))
    Config_store.valid_board_sort_values;
  (* 2. tui.language <-> Tui_preference.language & change_of_yojson *)
  let all_tui_langs = [ Say.Lang_ko; Say.Lang_en ] in
  let all_server_langs = [ Tp.Lang_ko; Tp.Lang_en ] in
  Alcotest.(check (list string))
    "Say.lang covers every Tui_preference.language"
    (sort_uniq (List.map server_lang_string all_server_langs))
    (sort_uniq (List.map tui_lang_string all_tui_langs));
  List.iter
    (fun lang ->
      let code = tui_lang_string lang in
      let wire_json =
        Wire_config.encode_tui_preference_change (Wire_config.Pref_language lang)
      in
      match Tp.change_of_yojson wire_json with
      | Ok (Tp.Language_chosen parsed) ->
          Alcotest.(check string)
            ("Tui_preference language wire round-trip for " ^ code)
            code (server_lang_string parsed)
      | Ok (Tp.Theme_chosen _ | Tp.Board_sort_chosen _) ->
          Alcotest.fail ("unexpected preference variant for language " ^ code)
      | Error err ->
          Alcotest.fail
            (Printf.sprintf "Tui_preference.change_of_yojson rejected language %S: %s"
               code err))
    all_tui_langs

(* The TUI writes served image paths with its own prefixes. They must be the
   prefixes the server routes, or every retained image fetch misses. *)
let test_served_path_prefixes_match_server_routes () =
  Alcotest.(check string) "attachment path prefix" Attachment_store.url_prefix
    Masc_tui_protocol.Wire_attachment.attachment_path_prefix;
  Alcotest.(check string) "media path prefix"
    Media_ref_scan.media_path_prefix
    Masc_tui_protocol.Wire_attachment.media_path_prefix

(* The requests as the TUI reads them: its own generated query, run by the
   server's GraphQL handler, decoded by the TUI. *)
let verification_requests_read ~config ~view =
  let view_name = match view with `All -> "ALL" | `Pending -> "AWAITING" in
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(operator_caller ())
      ~variables_json:
        (`Assoc
           [ ("view", `String view_name); ("limit", `Int 50); ("offset", `Int 0) ])
      ~query:Masc_tui_protocol.Verification_requests_graphql_query.query ()
  in
  Alcotest.(check bool) "HTTP 200" true (response.status = `OK);
  Wire_verification.decode_verification_snapshot ~view ~offset:0 (Yojson.Safe.from_string response.body)

(* Query.verificationRequests: a submitted request arrives with its contract,
   its artifacts and its evidence line, and with no review run recorded it is
   still waiting. The awaiting view carries the backlog join's own count. *)
let test_verification_requests_roundtrip () =
  let base = Filename.temp_dir "masc_tui_verification_requests_" "" in
  Fun.protect
    ~finally:(fun () -> rm_rf base)
    (fun () ->
      mkdir_p (Filename.concat base ".masc/config/keepers");
      mkdir_p (Filename.concat base ".masc/keepers");
      let config = Masc.Workspace.default_config base in
      let output =
        `Assoc
          [ ("required_artifacts", `List [ `String "report.md" ])
          ; ( "submitted_evidence",
              `List
                [ `Assoc
                    [ ("kind", `String "artifact")
                    ; ("reference", `String "build.log")
                    ; ("content", `String "")
                    ; ("bytes", `Int 0)
                    ]
                ] )
          ; ("task_title", `String "Change tempo")
          ]
      in
      (match
         Masc.Verification.create_request ~base_path:base ~task_id:"task-rt"
           ~output ~criteria:[ "build green" ] ~worker:"composer"
           ~request_id:"ver-roundtrip-1" ()
       with
       | Ok _ -> ()
       | Error e -> Alcotest.fail ("create_request failed: " ^ e));
      (match verification_requests_read ~config ~view:`All with
       | Error e -> Alcotest.fail ("verification requests decode failed: " ^ e)
       | Ok snapshot -> (
           Alcotest.(check bool) "the whole store fits one page" false
             snapshot.coverage.truncated;
           Alcotest.(check (option int)) "no record failed to read" (Some 0)
             snapshot.coverage.unreadable_total;
           Alcotest.(check bool) "the whole store has no backlog join" true
             (snapshot.coverage.backlog_issue = None
              && snapshot.coverage.awaiting_unresolved_total = None);
           match snapshot.requests with
           | [ request ] ->
               Alcotest.(check string) "request id" "ver-roundtrip-1"
                 request.request_id;
               Alcotest.(check string) "task title" "Change tempo"
                 request.task_title;
               Alcotest.(check string) "submitted by" "composer"
                 request.submitted_by;
               Alcotest.(check (list string)) "completion contract"
                 [ "build green" ] request.completion_contract;
               Alcotest.(check (result (list string) string)) "required artifacts"
                 (Ok [ "report.md" ]) request.required_artifacts;
               Alcotest.(check bool) "evidence line" true
                 (request.submitted_evidence
                  = Wire_verification.Submitted [ "build.log" ]);
               Alcotest.(check bool) "no review run is a pending request" true
                 (Wire_verification.verification_outcome request
                  = Wire_verification.Verification_pending)
           | other ->
               Alcotest.failf "expected one request, got %d"
                 (List.length other)));
      match verification_requests_read ~config ~view:`Pending with
      | Error e -> Alcotest.fail ("awaiting view decode failed: " ^ e)
      | Ok snapshot ->
          Alcotest.(check bool) "the awaiting view names its unresolved count"
            true
            (Option.is_some snapshot.coverage.awaiting_unresolved_total))

let test_login_receipts () =
  let module Server = Runtime_setup_login_receipt in
  let module Client = Masc_tui_protocol.Wire_setup_login in
  let module Host = Masc_tui_protocol.Wire_model_login in
  let encode account status =
    Server.to_json { login_id = "login-1"; integration_id = "service"; account; status }
  in
  let event scope started name body =
    match Client.decode_event ~scope ~started ~event:name ~integration_id:"service" body with
    | Ok value -> value
    | Error problem -> Alcotest.fail problem
  in
  let begin_login scope account =
    match event scope None "started" (encode account Server.Running) with
    | Client.Started receipt -> receipt
    | _ -> Alcotest.fail "no running receipt"
  in
  let observed = Server.Complete Runtime_setup_login_client.Authenticated in
  let person = begin_login Client.Personal Server.Unselected in
  let linked = encode Server.Linked observed in
  Alcotest.(check bool) "only the linked account ends the personal login" true
    (Result.is_error (Client.decode_setup_login_receipt ~scope:Host linked)
     && match event Client.Personal (Some person) "complete" linked with
        | Client.Completed { account = Some "linked"; login_id; authentication = Some "authenticated"; _ } ->
            String.equal login_id person.login_id
        | _ -> false);
  let published = match Runtime_setup_accounts.reference_of_string (Auth.generate_token ()) with
    | Ok reference -> Server.Published reference
    | Error _ -> Alcotest.fail "invalid host reference"
  in
  List.iter (fun account ->
    let started = begin_login Client.Host account in
    let body = encode account (Server.Complete Runtime_setup_login_client.Login_completed) in
    let done_ = Host.of_event (event Client.Host (Some started) "complete" body) in
    Alcotest.(check bool) "host stream and public status agree for the same account" true
      (done_ = Host.Signed_in { login = started.login_id }
       && Host.decode_state ~started body = Ok Host.Somebody_got_in
       && Result.is_error (Client.decode_setup_login_receipt ~scope:Personal body)
       && Result.is_error (Host.decode_state ~started linked)
       && Host.decode_state ~started (encode account Server.Interrupted) = Ok Host.Nobody_knows))
    [ published; Server.Keyring_host ]

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Alcotest.run "server_wire_roundtrip"
    [
      ( "login", [ Alcotest.test_case "personal and host login records" `Quick test_login_receipts ] );
      ( "config",
        [
          Alcotest.test_case "Add-on file publication and the submitted change" `Quick
            Test_declaration_roundtrip.test;
          Alcotest.test_case
            "tui.* Settings enums -> Board_dispatch & Tui_preference" `Quick
            test_tui_settings_enum_parity_roundtrip;
        ] );
      ( "work",
        [
          Alcotest.test_case "schedule wake record -> decode_schedules_snapshot"
            `Quick test_schedule_wake_roundtrip;
          Alcotest.test_case "reaction projection words -> schedule stage" `Quick
            test_schedule_reaction_words_roundtrip;
          Alcotest.test_case "queue projection words -> schedule queue status"
            `Quick test_schedule_queue_words_roundtrip;
          Alcotest.test_case "turn disposition words -> schedule outcome" `Quick
            test_schedule_turn_dispositions_roundtrip;
          Alcotest.test_case "wake status words -> schedule dispatch" `Quick
            test_schedule_wake_status_words_roundtrip;
          Alcotest.test_case "schedule status words -> schedule status" `Quick
            test_schedule_status_words_roundtrip;
          Alcotest.test_case "counts key for due is the Due status word" `Quick
            test_schedule_due_count_uses_the_status_word;
          Alcotest.test_case "words outside the tables fail the schedule read"
            `Quick test_schedule_words_outside_the_tables_are_refused;
          Alcotest.test_case "absent or null turn disposition is no outcome"
            `Quick test_schedule_absent_turn_disposition_is_none;
          Alcotest.test_case "unknown projection words fail the schedule read"
            `Quick test_schedule_projection_words_are_refused;
          Alcotest.test_case "null queue evidence -> no queue status" `Quick
            test_schedule_null_queue_evidence_is_none;
          Alcotest.test_case "unreadable reaction record is not a dispatch label"
            `Quick test_schedule_reaction_problem_is_not_a_dispatch_label;
          Alcotest.test_case "queue result shows before an untraced reaction"
            `Quick test_schedule_queue_result_shows_before_an_untraced_reaction;
          Alcotest.test_case "queue value labels a run with no reaction past stimulus"
            `Quick test_schedule_queue_value_labels_the_run;
          Alcotest.test_case "approval queue state survives snapshot decoding"
            `Quick test_gate_queue_state_roundtrip;
          Alcotest.test_case
            "goal transition body -> validate_expected_workspace" `Quick
            test_goal_transition_workspace_roundtrip;
          Alcotest.test_case "goal proof -> decode_standing -> confirmGoal"
            `Quick test_goal_confirmation_roundtrip;
          Alcotest.test_case
            "prompt list -> savePromptOverride, deletePromptOverride" `Quick
            test_prompt_write_roundtrip;
          Alcotest.test_case "operator Task receipt distinguishes cancellation, a retry and a link"
            `Quick test_task_cancel_roundtrip;
          Alcotest.test_case "operator verdict matches the submitted Task and workspace"
            `Quick test_verification_verdict_roundtrip;
          Alcotest.test_case "verification evidence query -> decode_verification_evidence"
            `Quick test_verification_evidence_roundtrip;
          Alcotest.test_case "schedule create body -> masc_schedule_create"
            `Quick test_schedule_create_roundtrip;
          Alcotest.test_case "verification requests query -> decode_verification_snapshot"
            `Quick test_verification_requests_roundtrip;
        ] );
      ( "runtime",
        [
          Alcotest.test_case "Query.dashboardTools -> decode_tools_dashboard" `Quick
            test_tools_catalog_roundtrip;
          Alcotest.test_case
            "Tool inventory -> declared visibility and permission only"
            `Quick test_tools_access_fields_roundtrip;
          Alcotest.test_case "declared inventory groups reach the TUI" `Quick
            test_tools_declared_groups_roundtrip;
          Alcotest.test_case "lane run rows -> decode_exact_lane_runs" `Quick
            test_lane_run_statuses_roundtrip;
        ] );
      ( "fleet",
        [
          Alcotest.test_case
            "encode_chat_submit_request -> parse_keeper_chat_stream_request"
            `Quick test_chat_submit_admission_roundtrip;
          Alcotest.test_case
            "context projection and error row -> decode_keepers_roster" `Quick
            test_keepers_roster_roundtrip;
          Alcotest.test_case
            "Keeper_declared_roster.to_json -> decode_keepers_roster" `Quick
            test_declared_keepers_roster_roundtrip;
          Alcotest.test_case
            "Turn_record.to_json entries -> decode_keeper_turn_records" `Quick
            test_turn_records_roundtrip;
          Alcotest.test_case
            "Candle_observation.to_json -> decode_keepers_roster_extras" `Quick
            test_candle_observation_roundtrip;
          Alcotest.test_case
            "chat events route pages -> Wire_chat_journal and Cut_reply"
            `Quick test_cut_reply_journal_roundtrip;
          Alcotest.test_case
            "live AG-UI chat stream projection -> Wire_chat_stream and Fleet_store ownership"
            `Quick test_live_chat_stream_ownership_roundtrip;
          Alcotest.test_case
            "Keeper_turn_preview.to_json -> decode_keeper_turns"
            `Quick test_keeper_turns_preview_roundtrip;
          Alcotest.test_case
            "encode_keeper_lifecycle_body -> validate_expected_workspace & parse_resume_request"
            `Quick test_keeper_lifecycle_directive_roundtrip;
        ] );
      ( "knowledge",
        [
          Alcotest.test_case
            "board comment dashboard row -> decode_board_thread" `Quick
            test_board_comment_votes_roundtrip;
          Alcotest.test_case
            "published artifact summary -> decode_artifacts_list" `Quick
            test_published_artifact_roundtrip;
          Alcotest.test_case "wiki page links -> decode_wiki_page"
            `Quick test_wiki_page_links_roundtrip;
          Alcotest.test_case "wiki page embeds -> decode_wiki_page"
            `Quick test_wiki_page_embeds_roundtrip;
          Alcotest.test_case "wiki page -> saveWikiPage -> decode_wiki_save" `Quick
            test_wiki_save_roundtrip;
          Alcotest.test_case "worldMemory query -> decode_world_memory" `Quick
            test_world_memory_roundtrip;
          Alcotest.test_case "worldMemoryDiff request -> decode_world_memory_diff"
            `Quick test_world_memory_diff_roundtrip;
        ] );
      ( "infra",
        [
          Alcotest.test_case "repositories rows -> decode_repositories" `Quick
            test_repositories_roundtrip;
          Alcotest.test_case
            "file change to_json -> decode_repository_activity" `Quick
            test_repository_activity_roundtrip;
          Alcotest.test_case
            "Server_lsp_symbol_lookup.result_to_json -> decode_symbol_lookup_answer"
            `Quick test_symbol_lookup_roundtrip;
          Alcotest.test_case "served image path prefixes = server routes"
            `Quick test_served_path_prefixes_match_server_routes;
        ] );
    ]
