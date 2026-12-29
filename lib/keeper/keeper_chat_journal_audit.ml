(** Consistency auditor. See the .mli for the contract; the comparison rules
    below encode the known dual-write skews explicitly. *)

module Events = Keeper_chat_events
module Store = Keeper_chat_store
module Journal = Keeper_chat_event_log
module Delivery = Keeper_chat_delivery_identity
module Runs = Keeper_chat_runs

type mismatch_kind =
  | Terminal_outcome
  | Assistant_text
  | Tool_rows
  | Seq_gap
  | Missing_terminal_row
[@@deriving show, eq]

type verdict =
  | Match
  | Results_cut_by_stop of string list
  | Mismatch of mismatch_kind list
  | Journal_missing
  | Journal_unreadable of string
  | Journal_truncated
  | Journal_unsupported_version of Keeper_chat_event_log.version_mismatch
  | Journal_corrupt of string
  | Store_unreadable of string
  | Store_corrupt of { location : string; fingerprint : string }
  | Liveness_unknown of string
[@@deriving show, eq]

(* Bounded constructor name for metric labels: [show_verdict] embeds exception
   strings (paths, Unix_errors), which would make the label cardinality
   unbounded. The full detail stays in the log line. *)
let verdict_label = function
  | Match -> "match"
  | Results_cut_by_stop _ -> "results_cut_by_stop"
  | Mismatch _ -> "mismatch"
  | Journal_missing -> "journal_missing"
  | Journal_unreadable _ -> "journal_unreadable"
  | Journal_truncated -> "journal_truncated"
  | Journal_corrupt _ -> "journal_corrupt"
  | Journal_unsupported_version _ -> "journal_unsupported_version"
  | Store_unreadable _ -> "store_unreadable"
  | Store_corrupt _ -> "store_corrupt"
  | Liveness_unknown _ -> "liveness_unknown"
;;

type retry_when = Next_pass | After_edit of string

let retry_when = function
  | Liveness_unknown _ | Journal_unreadable _ | Store_unreadable _ -> Some Next_pass
  | Store_corrupt {fingerprint; _} -> Some (After_edit fingerprint)
  | Match | Results_cut_by_stop _ | Mismatch _ | Journal_missing | Journal_truncated
  | Journal_unsupported_version _ | Journal_corrupt _ -> None
;;

let needs_retry verdict = Option.is_some (retry_when verdict)
;;

type operation_liveness =
  | Turn_running
  | Turn_settled
  | Turn_interrupted
  | Cancelled_in_queue
  | Registry_unanswered of string

module Key = struct
    type t = string * string

    let compare (left_keeper, left_operation) (right_keeper, right_operation) =
      match String.compare left_keeper right_keeper with
      | 0 -> String.compare left_operation right_operation
      | order -> order
    ;;
end
module Audited = Set.Make (Key)
module Retry = Map.Make (Key)

let is_surface_post_row ~first_ts ~last_ts (row : Store.chat_message) =
  Store.Role.equal row.role Store.Role.Assistant
  && row.turn_ref = None
  && row.delivery_provenance = None
  && Float.compare row.ts first_ts >= 0
  && Float.compare row.ts last_ts <= 0
;;

(* How the last terminal event of a journal ended the turn. *)
type terminal =
  | Ended
  | Errored

let terminal_of_event event =
  match Keeper_chat_run_signal.of_event event with
  | Keeper_chat_run_signal.Finished -> Some Ended
  | Keeper_chat_run_signal.Failed _ -> Some Errored
  | Keeper_chat_run_signal.Closed
  | Keeper_chat_run_signal.Reply _
  | Keeper_chat_run_signal.Progress -> None
;;

let last_terminal entries =
  entries
  |> List.filter_map (fun (entry : Journal.journaled_event) ->
       terminal_of_event entry.event)
  |> List.rev
  |> function
  | terminal :: _ -> Some terminal
  | [] -> None
;;

let last_reply_details entries =
  entries
  |> List.filter_map (fun (entry : Journal.journaled_event) ->
       match Keeper_chat_run_signal.of_event entry.event with
       | Keeper_chat_run_signal.Reply details -> Some details
       | Keeper_chat_run_signal.Closed
       | Keeper_chat_run_signal.Finished
       | Keeper_chat_run_signal.Failed _
       | Keeper_chat_run_signal.Progress -> None)
  |> List.rev
  |> function
  | details :: _ -> Some details
  | [] -> None
;;

(* The runs that the end of a process cut. A run that another follows has no end
   in the journal then. The last one can have one all the same, which the
   settlement of the failed request wrote, so the registry has to say it. *)
let cut_runs ~interrupted runs =
  let rec cut = function
    | [] -> []
    | [ last ] -> if interrupted then [ last ] else []
    | run :: later -> if Runs.has_end run then cut later else run :: cut later
  in
  cut runs
;;

(* Rule 1: the numbers inside a run have no gap, and the next run goes on with
   the number after the last one. The journals of a batch are appended one after
   another, so the end of the process can leave one shorter than the others, and
   their next run starts after the longest: a jump is right after a cut run.
   The first run starts at 0, or anywhere when its start is there: a message
   that joins a request whose earlier run was cut shares the numbers of the run
   that takes both. *)
let seqs_are_contiguous runs =
  let has_no_gap run =
    let rec check expected = function
      | [] -> true
      | (entry : Journal.journaled_event) :: rest ->
        entry.seq = expected && check (expected + 1) rest
    in
    check (Runs.first_seq run) (Runs.entries run)
  in
  let rec goes_on = function
    | run :: (next :: _ as later) ->
      let following = Runs.last_seq run + 1 in
      let start = Runs.first_seq next in
      (start = following || (start > following && not (Runs.has_end run)))
      && goes_on later
    | [ _ ] | [] -> true
  in
  let starts_right = function
    | [] -> true
    | first :: _ -> Runs.first_seq first = 0 || Runs.has_start first
  in
  starts_right runs && List.for_all has_no_gap runs && goes_on runs
;;

let lifecycle_terminal (row : Store.chat_message) =
  match row.stream_lifecycle with
  | Some events ->
    (match List.rev events with
     | last :: _ -> Some last
     | [] -> None)
  | None -> None
;;

let lifecycle_ends_run_error row =
  match lifecycle_terminal row with
  | Some Store.Run_error -> true
  | Some (Keeper_chat_types.Run_started | (Keeper_chat_types.Text_message_start | (Keeper_chat_types.Text_message_end | Keeper_chat_types.Run_finished)))
  | None -> false
;;

let is_terminal_result_slot (row : Store.chat_message) =
  match row.delivery_provenance with
  | Some { Delivery.transcript_slot = (Delivery.Terminal_result | Delivery.Settled_failure); _ } -> true
  | Some { transcript_slot = (Delivery.Accepted_user | Approval_request | Approval_resolution
      | Approval_replay | Approval_replay_correction | Approval_continuation | Tool_call _
      | Tool_delivery _ | Autonomous_input_binding _); _ }
  | None -> false
;;

let is_terminal_row (row : Store.chat_message) =
  Store.Role.equal row.role Store.Role.Assistant
  || Store.Role.equal row.role Store.Role.Request_failure
;;

(* The store half of a turn: the latest exact terminal slot when the
   append-once path persisted it, otherwise the last joined terminal row
   (Keeper speech or server-owned failed request). *)
let terminal_result_row rows =
  let terminal_rows = List.filter is_terminal_row rows in
  match List.rev (List.filter is_terminal_result_slot terminal_rows) with
  | row :: _ -> Some row
  | [] ->
    (match List.rev terminal_rows with
     | row :: _ -> Some row
     | [] -> None)
;;

(* A message the Keeper sent while its turn ran: a surface post, or a question
   shown in Slack. A turn's own answer is stored under its delivery key; these
   rows carry no provenance. *)
let is_sent_during_turn (row : Store.chat_message) =
  Store.Role.equal row.role Store.Role.Assistant
  && Option.is_none row.delivery_provenance
;;

(* The endings that store no answer row. A question posted to Slack leaves its
   turn running, so a turn can end this way with that post as its only
   assistant row, and the post is not the answer. Every other ending owes an
   answer row or a settled effect, so there a lone post is a divergence. *)
let ends_without_answer_row : Keeper_turn_outcome.t -> bool = function
  | No_visible_reply | Input_restart | Handed_to_next_turn -> true
  | Visible_reply | Continuation_checkpoint | Terminal_effect_settled
  | Awaiting_gate_approval -> false
;;

(* Rule 2: the journal's terminal event and the terminal row's durable
   lifecycle and row type must agree on how the turn ended. *)
let terminal_outcome_mismatch ~terminal rows =
  match terminal with
  | Ended ->
    (match terminal_result_row rows with
     | Some row ->
       Store.Role.equal row.role Store.Role.Request_failure
       || lifecycle_ends_run_error row
     (* No assistant row: visible-reply absence is the Assistant_text check's
        call; a tool-calls-only continuation legitimately persists none. *)
     | None -> false)
  | Errored ->
    let failure_recorded =
      List.exists
        (fun (row : Store.chat_message) ->
           is_terminal_row row
           && (Store.Role.equal row.role Store.Role.Request_failure
               || lifecycle_ends_run_error row))
        rows
    in
    not failure_recorded
;;

let surface_matches_delivery_target
      (target : Keeper_surface_post.delivery_target)
      (surface : Surface_ref.t option)
  =
  match target, surface with
  | Keeper_surface_post.Delivered_to_dashboard,
    Some (Surface_ref.Dashboard { session_id = None }) -> true
  | Keeper_surface_post.Delivered_to_discord { channel_id },
    Some (Surface_ref.Discord { channel_id = row_channel_id; _ }) ->
    String.equal channel_id row_channel_id
  | Keeper_surface_post.Delivered_to_slack { channel_id; thread_ts },
    Some (Surface_ref.Slack { channel_id = row_channel_id; thread_ts = row_thread_ts; _ }) ->
    String.equal channel_id row_channel_id
    && Option.equal String.equal thread_ts row_thread_ts
  | Keeper_surface_post.Delivered_to_native route, Some row_surface ->
    Surface_ref.equal row_surface (Keeper_native_origin_reply.surface route)
  | ( Keeper_surface_post.Delivered_to_dashboard
    | Keeper_surface_post.Delivered_to_discord _
    | Keeper_surface_post.Delivered_to_slack _
    | Keeper_surface_post.Delivered_to_native _ ),
    ( None
    | Some
        ( Surface_ref.Dashboard _
        | Surface_ref.Discord _
        | Surface_ref.Slack _
        | Surface_ref.Webhook _
        | Surface_ref.Agent
        | Surface_ref.Broadcast
        | Surface_ref.Gate _ ) ) -> false
;;

(* Rule 3: the persisted terminal text is [Reply_details.reply]; both sides
   are already the redacted view. An empty reply with no assistant row is the
   tool-calls-only / no-visible-reply shape, not a divergence. A typed settled
   surface-post effect instead owns the original-turn post body: the server
   suppresses a second assistant row for its diagnostic model reply. Without
   that matching effect event, the ordinary text comparison still applies. *)
let assistant_text_mismatch ~entries ~reply_details rows =
  (* Owner settlement records the accepted verdict, not provider reply text.
     Compare Reply_details with the earlier stream result it describes. *)
  let rows = List.filter (fun (row : Store.chat_message) ->
    match row.delivery_provenance with
    | Some { Delivery.transcript_slot = (Delivery.Settled_failure | Autonomous_input_binding _); _ } -> false
    | None
    | Some { Delivery.transcript_slot =
        (Delivery.Accepted_user | Terminal_result | Approval_request
        | Approval_resolution | Approval_replay | Approval_replay_correction
        | Approval_continuation | Tool_call _ | Tool_delivery _); _ } -> true) rows in
  match reply_details with
  | None -> false
  | Some (details : Events.reply_details) ->
    let settled_effect_targets =
      if Keeper_turn_outcome.equal details.turn_outcome Keeper_turn_outcome.Terminal_effect_settled
      then
        List.filter_map
          (fun (entry : Journal.journaled_event) ->
             match entry.event with
             | Events.External_effect_completed { target } -> Some target
             | Keeper_chat_events.Tool_result_ready _
             | Keeper_chat_events.Text_message_end | Keeper_chat_events.Agent_core_stream_connected
             | Keeper_chat_events.Agent_core_stream_ping | Keeper_chat_events.Run_started _
             | Keeper_chat_events.Batch_bound _ | Keeper_chat_events.Text_message_start _
             | Keeper_chat_events.Text_delta _
             | Keeper_chat_events.Run_finished _ | Keeper_chat_events.Event_error _
             | Keeper_chat_events.Reply_details _ | Keeper_chat_events.Continuation_checkpoint _
             | Keeper_chat_events.Provider_retry_observed _
             | Keeper_chat_events.Agent_core_runtime_attempt_started _
             | Keeper_chat_events.Agent_core_stream_message_start _
             | Keeper_chat_events.Agent_core_stream_message_delta _
             | Keeper_chat_events.Agent_core_stream_message_stop _
             | Keeper_chat_events.Agent_core_content_block_start _
             | Keeper_chat_events.Agent_core_content_block_stop _
             | Keeper_chat_events.Model_content_activity _
             | (Keeper_chat_events.Agent_core_thinking_delta _ | Keeper_chat_events.Agent_core_thinking_snapshot _)
             | Keeper_chat_events.Agent_core_thinking_signature_delta _
             | Keeper_chat_events.Agent_core_media_delta _
             | Keeper_chat_events.Agent_core_stream_protocol_error _
             | Keeper_chat_events.Tool_call_start _ | Keeper_chat_events.Tool_call_admitted _ | Keeper_chat_events.Tool_call_args _
             | Keeper_chat_events.Tool_call_args_snapshot _ | Keeper_chat_events.Tool_call_end _
             | Keeper_chat_events.Native_tool_start _ | Keeper_chat_events.Native_tool_end (_, _)
             | Keeper_chat_events.Native_tool_progress (_, _)
             | Keeper_chat_events.Tool_approval_requested _ | Keeper_chat_events.Tool_approval_settled _
             | Keeper_chat_events.Tool_transcript_committed _ | Keeper_chat_events.Link_block _
             | Keeper_chat_events.Attachment_emitted _ | Keeper_chat_events.Image_block _
             | Keeper_chat_events.Status_block _
             | Keeper_chat_events.Audio_block _ | Keeper_chat_events.Tool_context_block _ -> None)
          entries
      else []
    in
    let answer_rows =
      if ends_without_answer_row details.turn_outcome
      then List.filter (fun row -> not (is_sent_during_turn row)) rows
      else rows
    in
    (match terminal_result_row answer_rows, settled_effect_targets with
     | Some row, _ :: _ ->
         not (is_sent_during_turn row
           && Option.exists (Ids.Turn_ref.equal details.turn_ref) row.turn_ref
           && List.exists
                (fun target -> surface_matches_delivery_target target row.surface)
                settled_effect_targets)
     | Some row, [] -> not (String.equal row.content details.reply)
     | None, _ :: _ -> true
     | None, [] -> not (String.equal (String.trim details.reply) ""))
;;

(* What an event says about the tool rows of its run. *)
type tool_row_event =
  | Ran of Ids.Execution_id.t  (* A call ran, so it has a row. *)
  | Bound of
      { operation_id : Keeper_chat_operation.Operation_id.t
      ; execution_id : Keeper_chat_operation.Operation_id.t
      }  (* The run is one of the batch that [execution_id] heads. *)
  | Committed of Delivery.delivery_key  (* The key of its rows. *)

let tool_row_event (entry : Journal.journaled_event) =
  match entry.event with
  | Events.Tool_result_ready { execution_id; _ } -> Some (Ran execution_id)
  | Events.Batch_bound { operation_id; execution_id } ->
    Some (Bound { operation_id; execution_id })
  | Events.Tool_transcript_committed { delivery_key; _ } -> Some (Committed delivery_key)
  | Events.Text_message_end | Events.Agent_core_stream_connected
  | Events.Agent_core_stream_ping | Events.Run_started _
  | Events.Text_message_start _
  | Events.Text_delta _ | Events.External_effect_completed _
  | Events.Run_finished _ | Events.Event_error _
  | Events.Reply_details _ | Events.Continuation_checkpoint _
  | Events.Provider_retry_observed _
  | Events.Agent_core_runtime_attempt_started _
  | Events.Agent_core_stream_message_start _
  | Events.Agent_core_stream_message_delta _
  | Events.Agent_core_stream_message_stop _
  | Events.Agent_core_content_block_start _
  | Events.Agent_core_content_block_stop _
  | Events.Model_content_activity _
  | Events.Agent_core_thinking_delta _ | Events.Agent_core_thinking_snapshot _
  | Events.Agent_core_thinking_signature_delta _
  | Events.Agent_core_media_delta _
  | Events.Agent_core_stream_protocol_error _
  | Events.Tool_call_start _ | Events.Tool_call_admitted _ | Events.Tool_call_args _
  | Events.Tool_call_args_snapshot _ | Events.Tool_call_end _
  | Events.Native_tool_start _ | Events.Native_tool_end (_, _)
  | Events.Native_tool_progress (_, _)
  | Events.Tool_approval_requested _ | Events.Tool_approval_settled _
  | Events.Link_block _
  | Events.Attachment_emitted _ | Events.Image_block _
  | Events.Status_block _ | Events.Audio_block _ | Events.Tool_context_block _ -> None
;;

let journaled_executions entries =
  List.filter_map
    (fun entry ->
       match tool_row_event entry with
       | Some (Ran execution_id) -> Some (Ids.Execution_id.to_string execution_id)
       | Some (Bound _ | Committed _) | None -> None)
    entries
;;

type tool_rows =
  | Same_executions
  | Rows_beyond_journal of (string * Store.chat_message) list
  | Different_executions

(* Rule 4: the sorted execution_id multisets of Tool_result_ready events and
   joined tool rows must be equal. A multiset, not subset-both-ways: a
   duplicated execution_id (the dual-write bug class this auditor exists to
   catch) must not pass silently. A row for every journaled result and more
   rows, each for an execution of its own, is told apart, because a stop
   leaves exactly that. *)
let compare_tool_rows entries rows =
  let journal_ids = List.sort String.compare (journaled_executions entries) in
  let executed =
    List.filter_map
      (fun (row : Store.chat_message) ->
         Option.map (fun id -> Ids.Execution_id.to_string id, row) row.execution_id)
      rows
    |> List.stable_sort (fun (left, _) (right, _) -> String.compare left right)
  in
  let journaled, beyond =
    List.partition (fun (id, _) -> List.mem id journal_ids) executed
  in
  let beyond_ids = List.map fst beyond in
  if not (List.equal String.equal journal_ids (List.map fst journaled))
  then Different_executions
  else if List.is_empty beyond
  then Same_executions
  else if List.equal String.equal beyond_ids (List.sort_uniq String.compare beyond_ids)
  then Rows_beyond_journal beyond
  else Different_executions
;;

let is_row_of_a_run runs (row : Store.chat_message) =
  match row.delivery_provenance with
  | None -> false
  | Some { Delivery.delivery_key; _ } ->
    List.exists (fun run -> Runs.owns_key run delivery_key) runs
;;

let compare ?(interrupted = false) entries rows =
  match entries with
  | [] -> Journal_truncated
  | _ ->
    let first_ts = (List.hd entries).Journal.ts in
    let last_ts =
      (List.fold_left (fun _ e -> e) (List.hd entries) entries).Journal.ts in
    let joined =
      List.filter
        (fun row -> not (is_surface_post_row ~first_ts ~last_ts row))
        rows
    in
    (match last_terminal entries with
     | None -> Journal_truncated
     | Some terminal ->
       let runs = Runs.of_journal entries in
       let cut_runs = cut_runs ~interrupted runs in
       let cut_by_stop, tool_rows_mismatch =
         match compare_tool_rows entries joined with
         | Same_executions -> [], []
         | Rows_beyond_journal rows
           when List.for_all (fun (_, row) -> is_row_of_a_run cut_runs row) rows ->
           List.map fst rows, []
         | Rows_beyond_journal _ | Different_executions -> [], [ Tool_rows ]
       in
       let mismatches =
         (if seqs_are_contiguous runs then [] else [ Seq_gap ])
         @
         match joined with
         | [] -> [ Missing_terminal_row ]
         | _ ->
           (if terminal_outcome_mismatch ~terminal joined
            then [ Terminal_outcome ]
            else [])
           @ (if assistant_text_mismatch
                     ~entries
                     ~reply_details:(last_reply_details entries)
                     joined
              then [ Assistant_text ]
              else [])
           @ tool_rows_mismatch
       in
       (match mismatches, cut_by_stop with
        | [], [] -> Match
        | [], _ :: _ -> Results_cut_by_stop cut_by_stop
        | _ :: _, _ -> Mismatch mismatches))
;;

(** {1 IO shell} *)

let operation_delivery_key operation_id =
  match Delivery.Request_id.of_string operation_id with
  | Ok request_id -> Some (Delivery.Operation request_id)
  | Error _ -> None
;;

let turn_ref_matches turn_ref (row : Store.chat_message) =
  match turn_ref, row.turn_ref with
  | Some turn_ref, Some row_ref -> Ids.Turn_ref.equal turn_ref row_ref
  | _ -> false
;;

let delivery_key_matches delivery_key (row : Store.chat_message) =
  match delivery_key, row.delivery_provenance with
  | Some delivery_key, Some provenance ->
    Delivery.delivery_key_equal provenance.delivery_key delivery_key
  | _ -> false
;;

let delivery_key_operation_id = function
  | Delivery.Operation id -> Some id
  | Delivery.Operation_checkpoint { operation_id; _ } -> Some operation_id
  | Delivery.Operation_native { operation_id; _ } -> Some operation_id
  | Delivery.Workspace_message _
  | Delivery.Connector_message _
  | Delivery.Approval_lifecycle _
  | Delivery.Autonomous_turn _
  | Delivery.Operator_reply _ -> None
;;

(* The heads of the batches that a run of this operation was bound to. *)
let batch_heads ~operation_id run =
  List.filter_map
    (fun entry ->
       match tool_row_event entry with
       | Some (Bound bound)
         when String.equal
                (Keeper_chat_operation.Operation_id.to_string bound.operation_id)
                operation_id ->
         Keeper_chat_operation.Operation_id.to_string bound.execution_id
         |> Delivery.Request_id.of_string
         |> Result.to_option
       | Some (Bound _ | Ran _ | Committed _) | None -> None)
    (Runs.entries run)
;;

let committed_keys entries =
  List.filter_map
    (fun entry ->
       match tool_row_event entry with
       | Some (Committed delivery_key) -> Some delivery_key
       | Some (Bound _ | Ran _) | None -> None)
    entries
  |> List.sort_uniq Delivery.delivery_key_compare
;;

(* A run writes its tool rows once, under the request it was claimed for: the
   head of a batch, not every member. So the rows of this operation are the ones
   that carry its id, and of the rows of a batch head the ones that a run they
   shared wrote or that this journal has the result of. The head can have run
   before the batch was made, and the rows of that run are not this
   operation's. [Keeper_chat_runs] says under which key a run writes, and
   [Tool_transcript_committed] records the exact one.

   Only tool rows are joined this way: terminal rows (assistant /
   request_failure) remain bound to [operation_id], so a batch leader's terminal
   row can never hide a missing member row. *)
let tool_row_matches ~operation_id entries =
  let own_id = Result.to_option (Delivery.Request_id.of_string operation_id) in
  let committed_keys = committed_keys entries in
  let journaled = journaled_executions entries in
  let shared_runs =
    List.concat_map
      (fun run -> List.map (fun head -> head, run) (batch_heads ~operation_id run))
      (Runs.of_journal entries)
  in
  let has_journaled_result (row : Store.chat_message) =
    Option.exists (fun id -> List.mem (Ids.Execution_id.to_string id) journaled) row.execution_id
  in
  fun (row : Store.chat_message) ->
    Store.Role.equal row.role Store.Role.Tool
    &&
    match row.delivery_provenance with
    | None -> false
    | Some { Delivery.delivery_key; _ } ->
      List.exists (Delivery.delivery_key_equal delivery_key) committed_keys
      ||
      (match delivery_key_operation_id delivery_key with
       | None -> false
       | Some row_operation ->
         let is_of = Delivery.Request_id.equal row_operation in
         Option.exists is_of own_id
         || List.exists
              (fun (head, run) ->
                 is_of head && (Runs.owns_key run delivery_key || has_journaled_result row))
              shared_runs)
;;

let dedupe_by_id rows =
  let rec loop seen acc = function
    | [] -> List.rev acc
    | (row : Store.chat_message) :: rest ->
      if List.mem row.id seen then loop seen acc rest else loop (row.id :: seen) (row :: acc) rest
  in
  loop [] [] rows
;;

(* Join the store rows that belong to this operation: the transcript join on
   [turn_ref] (user + assistant), any row carrying the operation's delivery
   key or [turn_ref] directly, the tool rows of its runs ({!tool_row_matches}),
   and the in-window key-less assistant rows so [compare] can apply the
   surface-post exclusion on the exact same window. *)
let join_rows ~operation_id entries all =
  let turn_ref =
    Option.map
      (fun (details : Events.reply_details) -> details.turn_ref)
      (last_reply_details entries)
  in
  let delivery_key = operation_delivery_key operation_id in
  let is_tool_row = tool_row_matches ~operation_id entries in
  let transcript_rows =
    match turn_ref with
    | Some turn_ref ->
      let transcript = Store.transcript_of_messages all ~turn_ref in
      transcript.user @ transcript.assistant
    | None -> []
  in
  let key_or_ref_rows =
    List.filter
      (fun row ->
         turn_ref_matches turn_ref row
         || delivery_key_matches delivery_key row
         || is_tool_row row)
      all
  in
  let window_rows =
    match entries with
    | [] -> []
    | _ ->
      let first_ts = (List.hd entries).Journal.ts in
      let last_ts =
        (List.fold_left (fun _ e -> e) (List.hd entries) entries).Journal.ts in
      List.filter (fun row -> is_surface_post_row ~first_ts ~last_ts row) all
  in
  dedupe_by_id (transcript_rows @ key_or_ref_rows @ window_rows)
;;

(* A dropped row can explain an absence. A broken journal sequence, two
   different texts actually present, and excess executions can still be
   compared on the surviving rows. Never assert a missing row on a partial
   transcript. *)
let audit_entries ~interrupted ~operation_id ~entries ~rows ~gap =
  let joined = join_rows ~operation_id entries rows in
  let result = compare ~interrupted entries joined in
  match gap, result with
  | Some (location, fingerprint), Mismatch issues ->
    let proven = function
      | Missing_terminal_row -> false
      | Seq_gap -> true
      | Terminal_outcome | Assistant_text -> Option.is_some (terminal_result_row joined)
      | Tool_rows ->
        let expected = journaled_executions entries in
        let actual = List.filter_map (fun (row : Store.chat_message) ->
          Option.map Ids.Execution_id.to_string row.execution_id) joined in
        let count id = List.fold_left (fun n x -> if String.equal id x then n+1 else n) 0 in
        List.exists (fun id -> count id actual > count id expected) actual in
    (match List.filter proven issues with
     | [] -> Store_corrupt { location; fingerprint }
     | confirmed -> Mismatch confirmed)
  | None, Mismatch _
  | (None | Some _), (Match | Results_cut_by_stop _ | Journal_missing | Journal_unreadable _
    | Journal_truncated | Journal_unsupported_version _ | Journal_corrupt _
    | Store_unreadable _ | Store_corrupt _ | Liveness_unknown _) -> result
;;

let audit_loaded ~interrupted ~operation_id ~rows entries =
  match last_terminal entries with
  | None -> Journal_truncated
  | Some _ ->
    match Lazy.force rows with
    | Ok (rows, gap) -> audit_entries ~interrupted ~operation_id ~entries ~rows ~gap
    | Error error -> Store_unreadable (Store.strict_decode_error_to_string error)
;;

(* Read-only: [read_journal_path_result] creates nothing on disk, unlike
   [Journal.open_journal] whose mkdir would mint junk directories for ids
   whose sanitized path does not exist. *)
let audit_operation ~base_dir ~keeper_name ~operation_id =
  let path = Journal.journal_path ~base_dir ~keeper_name ~operation_id in
  match Journal.read_journal_path_result path with
  | Error Journal.Journal_missing -> Journal_missing
  | Error (Journal.Journal_unreadable detail) -> Journal_unreadable detail
  | Error (Journal.Journal_corrupt detail) -> Journal_corrupt detail
  | Error (Journal.Journal_unsupported_version version) -> Journal_unsupported_version version
  | Ok entries ->
    let rows = lazy (Store.load_for_audit ~base_dir ~keeper_name) in
    audit_loaded ~interrupted:false ~operation_id ~rows entries
;;

let stem_is_canonical stem =
  String.equal (Workspace_utils_backend_setup.sanitize_namespace_segment stem) stem
;;

(* What the sweep does with one journal file. [Leave] keeps it out of this
   pass without a verdict: still running, vanished under us, or outside the
   audit for good. Only conclusive verdicts mark the operation audited. *)
type sweep_step =
  | Leave
  | Report of verdict

let sweep_file ~operation_id ~path ~liveness ~rows =
  let interrupted =
    match liveness with
    | Turn_interrupted -> true
    | Turn_running | Turn_settled | Cancelled_in_queue | Registry_unanswered _ -> false
  in
  match liveness with
  | Turn_running | Cancelled_in_queue -> Leave
  | Registry_unanswered detail -> Report (Liveness_unknown detail)
  | Turn_settled | Turn_interrupted ->
    (try
       match Journal.read_journal_path_result path with
       | Error Journal.Journal_missing ->
         (* Vanished between readdir and read (the retention sweep raced us):
            never report [Journal_missing] for a file that was visible on
            disk. *)
         Leave
       | Error (Journal.Journal_unreadable detail) -> Report (Journal_unreadable detail)
       | Error (Journal.Journal_corrupt detail) -> Report (Journal_corrupt detail)
       | Error (Journal.Journal_unsupported_version version) -> Report (Journal_unsupported_version version)
       | Ok entries ->
         Report (audit_loaded ~interrupted ~operation_id ~rows entries)
     with
     | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
     | exn -> Report (Journal_corrupt (Printexc.to_string exn)))
;;

(* One journal file that passed every filter needing no registry answer. *)
type candidate =
  { keeper_name : string
  ; operation_id : string
  ; path : string
  }

type unlisted_folder =
  { folder : string
  ; reason : string
  }

(* Files can sit beside Keeper folders. A file in place of the events root
   prevents the whole pass from seeing any Keeper. *)
let folder_names ~kind folder =
  let unlisted code = Error { folder; reason = Unix.error_message code } in
  match Unix.opendir folder with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
  | exception Unix.Unix_error (Unix.ENOTDIR, _, _) ->
    (match kind with
     | `Events_root -> unlisted Unix.ENOTDIR
     | `Root_entry -> Ok [])
  | exception Unix.Unix_error (code, _, _) -> unlisted code
  | handle ->
    let rec read names =
      match Unix.readdir handle with
      | exception End_of_file -> Ok names
      | exception Unix.Unix_error (code, _, _) -> unlisted code
      | "." | ".." -> read names
      | name -> read (name :: names)
    in
    Fun.protect ~finally:(fun () -> Unix.closedir handle) (fun () -> read [])
;;

let candidates ~base_dir ~lookback_sec ~audited ~retry =
  let root = Journal.events_dir ~base_dir in
  match folder_names ~kind:`Events_root root with
  | Error root -> [], [ root ], retry
  | Ok keeper_names ->
    let waiting = ref Retry.empty in
    let now = Unix.gettimeofday () in
    (* The lookback selects files, never verdicts: [audited] lives in process
       memory, so without it the first pass after a restart would re-read
       every journal under retention (days of reasoning text). A file whose
       mtime is older than the lookback was last appended before it, and its
       settled verdict, if any, was reported by an earlier process life.
       Whether a turn may still append is the registry's answer, [liveness],
       never the file's age. *)
    let within_lookback path =
      match Unix.stat path with
      | { Unix.st_mtime; _ } -> now -. st_mtime <= lookback_sec
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
      (* Its age is unknown; reading it says why. *)
      | exception Unix.Unix_error _ -> true
    in
    let candidate ~keeper_name ~dir ~source file =
      let operation_id = Filename.remove_extension file in
      let path = Filename.concat dir file in
      (* [sanitize_namespace_segment] is not idempotent for
         non-canonical stems (a second pass appends another digest),
         so the filename stem cannot be re-derived into a path.
         Non-canonical ids are outside the audit. *)
      if (not (Filename.check_suffix file ".jsonl"))
         || (not (stem_is_canonical operation_id))
         || Audited.mem (keeper_name, operation_id) audited
      then None
      else
        let key = keeper_name, operation_id in
        match Retry.find_opt key retry with
        | None when not (within_lookback path) -> None
        | Some (After_edit fingerprint as watch) when Lazy.force source = Some fingerprint ->
          waiting := Retry.add key watch !waiting;
          None
        | None | Some Next_pass | Some (After_edit _) -> Some { keeper_name; operation_id; path }
    in
    let candidates, unlisted =
      List.partition_map
        (fun keeper_name ->
           let dir = Filename.concat root keeper_name in
           match folder_names ~kind:`Root_entry dir with
           | Ok files ->
             let source = lazy (
               let path = Store.chat_path ~base_dir ~keeper_name in
               match Keeper_chat_history_page.inspect_source ~path with
               | Error _ -> None
               | Ok source -> Some (Keeper_chat_history_page.source_fingerprint source)) in
             Either.Left (List.filter_map (candidate ~keeper_name ~dir ~source) files)
           | Error unlisted -> Either.Right unlisted)
        keeper_names
    in
    List.concat candidates, unlisted, !waiting
;;

module Keeper_store_map = Map.Make (String)

let audit_answered ~base_dir ~audited answered =
  (* One store load per keeper per pass, and only when that keeper has an
     auditable journal; auditing each file against its own load was
     O(files x store size). *)
  let _, results, audited =
    List.fold_left
      (fun (stores, results, audited) ({ keeper_name; operation_id; path }, liveness) ->
         let stores, rows =
           match Keeper_store_map.find_opt keeper_name stores with
           | Some rows -> stores, rows
           | None ->
             let rows = lazy (Store.load_for_audit ~base_dir ~keeper_name) in
             Keeper_store_map.add keeper_name rows stores, rows
         in
         match
           sweep_file ~operation_id ~path ~liveness ~rows
         with
         | Leave -> stores, results, audited
         | Report verdict ->
           let audited =
             if needs_retry verdict then audited
             else Audited.add (keeper_name, operation_id) audited
           in
           stores, (keeper_name, operation_id, verdict) :: results, audited)
      (Keeper_store_map.empty, [], audited)
      answered
  in
  List.rev results, audited
;;

(* Issue #46816. The hourly maintenance pass ran this whole sweep on the main
   domain: one [Unix.stat] per journal under retention (8,133 files under 50
   keepers on 2026-10-30), [Sys.readdir] per keeper, then journal and store
   reads and their parse, all blocking calls outside Eio. A thread sample of
   one such pass found the main thread 2.9 s of 10 s in [stat] under
   [within_lookback], and [/health] took 3.3 s: nothing else on that domain,
   HTTP accept included, ran meanwhile.

   The walk and the reads now run as pool jobs. [liveness] is still asked
   between them, on the caller's domain, because the chat operation registry
   it consults is not shown to be safe from a pool worker. An answer is a
   point-in-time reading either way: a settled operation stays settled, and a
   running one is left for a later pass. *)
type pass =
  { verdicts : (string * string * verdict) list
  ; unlisted : unlisted_folder list
  ; audited : Audited.t
  ; retry : retry_when Retry.t
  }

let sweep ?(retry=Retry.empty) ~base_dir ~lookback_sec ~liveness ~audited () =
  let candidates, unlisted, waiting =
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      candidates ~base_dir ~lookback_sec ~audited ~retry)
  in
  let answered =
    List.map
      (fun ({ keeper_name; operation_id; _ } as candidate) ->
         candidate, liveness ~keeper_name ~operation_id)
      candidates
  in
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let verdicts, audited = audit_answered ~base_dir ~audited answered in
    (* Keep unanswered reads across discovery windows. A successfully listed
       folder with no matching journal ends the retry when retention removes it. *)
    let root = Journal.events_dir ~base_dir in
    let blocked = Retry.fold (fun ((keeper, _) as key) watch acc ->
      if List.exists (fun {folder; _} ->
        String.equal folder root || String.equal folder (Filename.concat root keeper)) unlisted
      then Retry.add key watch acc else acc) retry waiting in
    let running = List.fold_left (fun waiting ({keeper_name; operation_id; _}, live) ->
      match live with
      | Turn_running when Retry.mem (keeper_name, operation_id) retry ->
        Retry.add (keeper_name, operation_id) Next_pass waiting
      | Turn_running | Turn_settled | Turn_interrupted | Cancelled_in_queue | Registry_unanswered _ ->
        waiting) blocked answered in
    let retry = List.fold_left (fun waiting (keeper, op, verdict) ->
      match retry_when verdict with
      | Some watch -> Retry.add (keeper, op) watch waiting
      | None -> waiting) running verdicts in
    { verdicts; unlisted; audited; retry })
;;
