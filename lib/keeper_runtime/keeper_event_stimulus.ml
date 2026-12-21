(** Keeper stimuli and the conversation channels they address. *)

type urgency =
  | Immediate
  | Normal
  | Low

let urgency_rank = function
  | Immediate -> 0
  | Normal -> 1
  | Low -> 2

type post_id = string

type board_stimulus_kind =
  | Post_created
  | Post_updated of { content_updated_at : float }
  | Comment_added of { comment_id : string; parent_id : string option }
  | Reaction_changed of board_reaction_change
  | Vote_cast of board_vote_change

and board_reaction_target_type =
  | Reaction_post
  | Reaction_comment

and board_reaction_change = {
  target_type : board_reaction_target_type;
  target_id : string;
  user_id : string;
  emoji : string;
  reacted : bool;
}

and board_vote_target =
  | Vote_on_post of string
  | Vote_on_comment of string

and board_vote_direction =
  | Vote_up
  | Vote_down

and board_vote_change = {
  target : board_vote_target;
  target_author : string;
  voter : string;
  direction : board_vote_direction;
}

type board_audience =
  | Audience_targets of string list
  | Audience_broadcast
  | Audience_thread_participants
  | Audience_discoverable

type board_stimulus = {
  kind : board_stimulus_kind;
  author : string;
  title : string;
  content : string;
  hearth : string option;
  updated_at : float option;
  audience : board_audience;
}

type stimulus_payload =
  | Board_signal of board_stimulus
  | Board_routing_pending of board_stimulus
  | Board_attention of board_attention
  | Bootstrap
  | Tool_result_ready of tool_result_ready
  | Fusion_completed of fusion_completion
      (* An async [masc_fusion] deliberation finished. Wakes the
         calling keeper so the resolved answer arrives as actionable turn
         input on its next cycle, instead of being discovered passively. *)
  | Schedule_due of scheduled_wake
      (* A scheduled automation request reached its due time and explicitly
         targets this keeper. The scheduler/consumer side owns timing,
         approval, and payload validation; this queue payload only carries the
         typed wake and operator-authored message. *)
  | Connector_attention of connector_attention
      (* An ambient connector message recorded as external attention. Carries
         the [event_id] pointer (not content). *)
  | Hitl_resolved of hitl_resolution
  | Ask_answered of ask_answered
      (* A nonblocking HITL approval this keeper enqueued was resolved. Wakes
         the keeper so it re-evaluates and proceeds on its next independent
         cycle instead of waiting for unrelated stimulus or no-progress
         recovery. Blocking approvals resume their resolver directly and do
         not emit this duplicate wake. Mirrors
         [Fusion_completed]: a HITL decision is an async completion the
         waiting keeper must be notified of. *)
  | Completion_authority_rejected of completion_authority_rejection
  (* Cancellation is the one terminal outcome with no Board projection. This
     carries the cancellation to the Task's author. *)
  | Task_cancelled of task_cancellation
  (* A committed workspace message named this Keeper. The transcript row is the
     content SSOT; this payload carries the workspace request identity so the
     message is an entry in the linear drain rather than only a row a scan may
     or may not reach. *)
  | Workspace_message of workspace_message
  (* One Keeper asked another to run a turn and did not wait. This carries the
     answer back to the asker. Without it the answer is written down where
     only a screen reads it, and the asking Keeper has to remember to go
     looking — measured over 2026-08-17..24, nobody did: 4 delegations
     started, 0 status reads, 10 cancels. *)
  | Delegate_completed of delegate_completion
  (* An async composition the Keeper submitted has finished. The tool returns
     a request id and does not wait, so before this payload the result reached
     the submitter only if it remembered to read that id back -- measured over
     2026-08-18..26, 22 submissions produced 12 reads, and a result sat unread
     for a median of 21.9s against a median 2.7ms of work. One waited 47
     minutes. *)
  | Composition_completed of composition_completion
  | Fork_completed of fork_completion
  | Owned_job_completed of owned_job_completion
  (* A group check this Keeper started has ended. Like [Patchbay_event] the
     row carries the one sentence the Keeper reads; the run's record keeps the
     whole result. *)
  | Check_run_finished of check_run_finish
  (* A completion authority approved this Keeper's submitted evidence. The
     rejection twin ([Completion_authority_rejected]) has always woken the
     producer; the approval ended the loop in silence — the Board receipt is
     Unlisted ("approval wakes nobody") and the producer learned its task
     closed only by noticing its current-task projection empty on some later
     cycle (#25868). Pointer-only like the twins: the verdict record and the
     Board receipt stay the content stores, this carries the correlation keys
     so the producer's next turn can act without a scan. *)
  | Task_outcome of task_outcome
  (* A patchbay cable delivered an event to this Keeper. The row carries the
     event id, which is its identity, and the one sentence the Keeper reads
     about the Work. The cable's wake rides in the row's urgency. No cable,
     jack, patch or fact is carried: the queue and its readers do not follow
     the patchbay's event kinds. A [steer] cable adds the add-on output it
     carried, so a running turn is shown the row. *)
  | Patchbay_event of patchbay_event

and patchbay_event = {
  pe_event_id : string;
  (* The routed event's id. One Keeper holds one row per event. *)
  pe_sentence : string;
  (* What happened to which Task or Goal and who did it, as written when the
     event was routed. Not part of the row's identity. *)
  pe_operator_summary : string option;
  (* Natural Korean operator summary for waiting inventory display, kept apart
     from the English [pe_sentence] the Keeper reads. [None] for rows written
     before this field existed or constructed without one. Not part of the
     row's identity. *)
  pe_outcome : string option;
  (* What a deliberation concluded, or the reason a check ended with, when
     the event is that end. Not part of the row's identity. *)
  pe_receiver_admitted : bool;
  (* The patch whose cable delivered the row had authority at this Keeper:
     an operator patch, or a person's patch at that person's own Keeper. A
     person's Keeper opens an autonomous turn for a patchbay row only when
     this holds. The wire key stays [operator_authority]. Not part of the
     row's identity. *)
  pe_cue : patchbay_cue option;
  (* The add-on output a [steer] cable delivered. A turn that runs when the
     row arrives is shown it at its next tool boundary. [None] for a row any
     other cable delivered. Not part of the row's identity. *)
}

and patchbay_cue = {
  cue_installation_id : string;
  cue_output_id : string;
}

and task_outcome = {
  to_task_id : string;
  (* The task whose evidence was approved; identical to the producer's own
     submission key. *)
  to_verification_id : string;
  (* The verification the authority judged, so the producer can correlate the
     wake with its own submit record. *)
  to_producer : string;
  (* Which Keeper submitted the evidence — the recipient identity. Duplicated
     in the payload (beyond being the queue key) so a drained stimulus row can
     name its subject without a backlog read, matching
     [completion_authority_rejection]'s self-describing shape. *)
  to_authority : Masc_domain.completion_authority;
}

and board_attention = {
  candidate_id : string;
  signal : board_stimulus;
  admission : board_attention_admission;
}

and board_attention_admission =
  | Judged_relevant
  | Judgment_failed

and fusion_completion = {
  run_id : string;
  terminal : fusion_terminal;
  board_post_id : string;
  (* correlates to the sink's board evidence post; "" if none was created. *)
  channel : Keeper_continuation_channel.t;
  (* The connector conversation the deliberation was started
     from, captured at masc_fusion call time, so the woken keeper can deliver
     the resolved answer back into the originating channel.  [Unrouted] when
     the run was not started from a connector conversation. *)
}

and fusion_terminal =
  | Fusion_succeeded of string
  | Fusion_failed of string
  | Fusion_cancelled

and delegate_completion = {
  dc_operation_id : string;
  (* The id [masc_keeper_delegate] handed back, so the asker matches the
     answer to its own request without a second lookup. *)
  dc_keeper : string;
  (* Which Keeper ran the turn. *)
  dc_terminal : delegate_terminal;
}

and delegate_terminal =
  | Delegate_replied of string
  | Delegate_no_reply
  (* The turn ended without text to hand back — it either finished its work
     through a tool that posted elsewhere, or said nothing. Which of the two
     is not carried: neither gives the asker something to read, and one
     variant that says "no text" is the whole fact it acts on. *)
  | Delegate_failed of string


and composition_completion = {
  cc_request_id : string;
  (* The id the async composition tool handed back, so the submitter matches
     the result to its own request and can read it with
     [keeper_composition_status]. *)
  cc_tool : string;
  (* Which composition finished. A Keeper can have several in flight and the
     request id alone does not say which is which. *)
  cc_terminal : composition_terminal;
}

and fork_completion =
  { fk_id : string
  ; fk_receipt : string
  ; fk_channel : Keeper_continuation_channel.t
  }

and owned_job_completion =
  { oj_job_id : Keeper_owned_job_identity.Job_id.t
  ; oj_source : Keeper_owned_job_identity.source
  ; oj_channel : Keeper_continuation_channel.t
  }

and check_run_finish =
  { cr_run_id : string
  ; cr_sentence : string
    (* How the run ended, written from its record when the row was made. Not
       part of the row's identity. *)
  ; cr_channel : Keeper_continuation_channel.t
    (* Where the turn that started the check was. *)
  }

(* The channel is the receipt's [origin]: where the call that produced the
   result came from. The receipt is its only source, so a wake built from the
   same receipt is the same stimulus. *)
and tool_result_ready =
  { tr_receipt_id : string
  ; tr_channel : Keeper_continuation_channel.t
  }

and composition_terminal =
  | Composition_succeeded
  (* No body. The result is already durable in the async request record and
     [keeper_composition_status] already reads it; copying it here would put
     the same bytes in two durable stores that can then disagree. This is the
     same choice [Connector_attention] makes about ambient message content. *)
  | Composition_failed of string
  | Composition_cancelled of string

and ask_answered = {
  ask_id : string;
  (* The answered question. Only the pointer travels: the answer text lives in
     [Keeper_ask_store] and the woken keeper reads it there, the same choice
     [Connector_attention] makes about ambient message content. *)
  channel : Keeper_continuation_channel.t;
  (* Where the question was asked from, captured when the keeper asked and
     carried through so a woken keeper answers into that conversation rather
     than its own state. [Unrouted] when the ask named no channel. *)
}

and hitl_resolution_decision =
  | Hitl_approved
  | Hitl_rejected of string

and hitl_resolution = {
  approval_id : string;
  (* the resolved pending-approval id; correlates to the queue entry. *)
  decision : hitl_resolution_decision;
  (* resolved decision label carried for observability. *)
  channel : Keeper_continuation_channel.t;
  (* The connector the resolved conversation started on, captured at
     approval-submission time and carried through so a woken keeper can reply
     into it. [Unrouted] when no originating connector was captured. *)
}

and connector_attention = {
  event_id : string;
      (* Pointer into
         [Keeper_external_attention] for the ambient message; content/surface
         read from that store on the turn path. *)
  channel : Keeper_continuation_channel.t;
      (* The connector that raised this attention, so a woken keeper
         replies into the same channel. [Unrouted] when unknown. *)
}

and scheduled_wake = {
  occurrence_id : string;
  schedule_instance_id : string;
  schedule_id : string;
  due_at : float;
  payload_digest : string;
  title : string option;
  message : string;
  result_delivery : Keeper_continuation_channel.t option;
}

and completion_authority_rejection = {
  car_task_id : string;
  car_verification_id : string;
  car_reason : string;
  car_authority : Masc_domain.completion_authority;
}

and task_cancellation = {
  tc_task_id : string;
  tc_cancelled_by : string;
  tc_reason : string option;
}

and workspace_message = {
  wmsg_request_id : string;
  wmsg_from : string;
}

let workspace_message_post_id (message : workspace_message) =
  "workspace-message:" ^ message.wmsg_request_id

let fusion_completion_post_id (fc : fusion_completion) = "fusion-run:" ^ fc.run_id

let delegate_completion_post_id (dc : delegate_completion) =
  "keeper-delegate:" ^ dc.dc_operation_id

let composition_completion_post_id (cc : composition_completion) =
  "keeper-composition:" ^ cc.cc_request_id

let fork_completion_post_id completion =
  "keeper-fork:" ^ completion.fk_id ^ ":" ^ completion.fk_receipt

let owned_job_completion_post_id (completion : owned_job_completion) =
  "keeper-job:" ^ Keeper_owned_job_identity.Job_id.to_string completion.oj_job_id

(* A run ends once, so the run id alone is a complete key. *)
let check_run_finish_post_id (finish : check_run_finish) =
  "check-run:" ^ finish.cr_run_id

let hitl_resolution_post_id (r : hitl_resolution) = "hitl-approval:" ^ r.approval_id

let ask_answered_post_id (a : ask_answered) = "keeper-ask:" ^ a.ask_id

let completion_authority_rejection_post_id
      (rejection : completion_authority_rejection)
  =
  "completion-authority-rejected:" ^ rejection.car_task_id ^ ":"
  ^ rejection.car_verification_id

(* Cancellation is terminal, so the task id alone is a complete key: a second
   cancellation of the same task cannot occur. *)
let task_cancellation_post_id (cancellation : task_cancellation) =
  "task-cancelled:" ^ cancellation.tc_task_id

(* An approval is terminal and one task can be approved at most once, so the
   task id alone is a complete key — the verification id rides along for
   correlation, not identity. *)
let task_outcome_post_id (outcome : task_outcome) =
  "task-outcome:" ^ outcome.to_task_id

(* Queues are per Keeper, so the event id alone names the row: the same event
   delivered to one Keeper again, by another cable or a later pass, is the
   same row. *)
let patchbay_event_post_id (event : patchbay_event) =
  "patchbay-event:" ^ event.pe_event_id

let hitl_resolution_decision_to_string = function
  | Hitl_approved -> "approve"
  | Hitl_rejected _ -> "reject"

type stimulus = {
  post_id : post_id;
  urgency : urgency;
  arrived_at : float;
  payload : stimulus_payload;
}

let scheduled_wake (stimulus : stimulus) =
  match stimulus.payload with
  | Schedule_due wake -> Some wake
  | Board_signal _
  | Board_routing_pending _
  | Board_attention _
  | Bootstrap
  | Fusion_completed _
  | Connector_attention _
  | Hitl_resolved _
  | Ask_answered _
  | Completion_authority_rejected _
  | Task_outcome _
  | Task_cancelled _
  | Workspace_message _
  | Delegate_completed _
  | Composition_completed _
  | Tool_result_ready _ | Owned_job_completed _ | Check_run_finished _ | Fork_completed _ | Patchbay_event _ -> None
;;

let fork_completion (stimulus : stimulus) =
  match stimulus.payload with
  | Fork_completed c -> Some c
  | Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
  | Fusion_completed _ | Connector_attention _ | Hitl_resolved _ | Ask_answered _
  | Completion_authority_rejected _ | Task_outcome _ | Task_cancelled _
  | Workspace_message _ | Delegate_completed _ | Composition_completed _
  | Schedule_due _ | Tool_result_ready _ | Owned_job_completed _ | Check_run_finished _ | Patchbay_event _ -> None
;;

let validate_fork_completion stimulus =
  let digest value =
    String.length value = 64
    && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) value
  in
  match fork_completion stimulus with
  | Some c when not (digest c.fk_id && digest c.fk_receipt) ->
    Error "invalid fork digest"
  | Some c when not (String.equal stimulus.post_id (fork_completion_post_id c)) ->
    Error "fork result identity differs from queue post"
  | Some _ | None -> Ok ()
;;

let patchbay_event (stimulus : stimulus) =
  match stimulus.payload with
  | Patchbay_event event -> Some event
  | Board_signal _
  | Board_routing_pending _
  | Board_attention _
  | Bootstrap
  | Fusion_completed _
  | Connector_attention _
  | Hitl_resolved _
  | Ask_answered _
  | Completion_authority_rejected _
  | Task_outcome _
  | Task_cancelled _
  | Workspace_message _
  | Delegate_completed _
  | Composition_completed _
  | Schedule_due _ | Tool_result_ready _ | Owned_job_completed _ | Check_run_finished _ | Fork_completed _ -> None
;;

let payload_kind_label = function
  | Board_signal _ -> "board_signal"
  | Board_routing_pending _ -> "board_routing_pending"
  | Board_attention _ -> "board_attention"
  | Bootstrap -> "bootstrap"
  | Fusion_completed _ -> "fusion_completed"
  | Schedule_due _ -> "schedule_due"
  | Connector_attention _ -> "connector_attention"
  | Hitl_resolved _ -> "hitl_resolved"
  | Ask_answered _ -> "ask_answered"
  | Completion_authority_rejected _ -> "completion_authority_rejected"
  | Task_cancelled _ -> "task_cancelled"
  | Workspace_message _ -> "workspace_message"
  | Delegate_completed _ -> "keeper_delegate_completed"
  | Composition_completed _ -> "keeper_composition_completed"
  | Tool_result_ready _ -> "tool_result_ready"
  | Fork_completed _ -> "fork_completed"
  | Owned_job_completed _ -> "owned_job_completed"
  | Check_run_finished _ -> "check_run_finished"
  | Task_outcome _ -> "task_outcome"
  | Patchbay_event _ -> "patchbay_event"

(* The batch-intake predicate needs the routed channel without
   repeating the payload match at every call site. Exhaustive on purpose:
   a new payload kind must decide here at compile time whether it carries a
   conversation channel. *)
let connector_attention_channel = function
  | Connector_attention { channel; _ } -> Some channel
  (* [Ask_answered] carries a channel but answers [None] here on purpose. This
     predicate holds a stimulus back when another conversation has already
     claimed the batch; an answer to a question this keeper asked is not
     ambient conversation traffic and must not wait behind one. *)
  | Ask_answered _
  | Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap | Fusion_completed _
  | Schedule_due _ | Hitl_resolved _
  | Completion_authority_rejected _ | Task_cancelled _ | Workspace_message _
  | Delegate_completed _ | Composition_completed _ | Tool_result_ready _ | Owned_job_completed _ | Check_run_finished _
  | Fork_completed _ | Task_outcome _
  | Patchbay_event _ ->
    None

let urgency_to_string = function
  | Immediate -> "immediate"
  | Normal -> "normal"
  | Low -> "low"

let urgency_of_string = function
  | "immediate" -> Ok Immediate
  | "normal" -> Ok Normal
  | "low" -> Ok Low
  | value -> Error (Printf.sprintf "unknown urgency: %s" value)

let continuation_channel_of_payload = function
  | Fusion_completed completion -> Some completion.channel
  | Hitl_resolved resolution -> Some resolution.channel
  | Connector_attention attention -> Some attention.channel
  (* Where the question was asked. A keeper woken by an answer replies there
     rather than wherever its own state last left it. *)
  | Ask_answered answered -> Some answered.channel
  | Fork_completed completion -> Some completion.fk_channel
  | Owned_job_completed completion -> Some completion.oj_channel
  | Check_run_finished finish -> Some finish.cr_channel
  | Tool_result_ready ready -> Some ready.tr_channel
  | Schedule_due wake -> wake.result_delivery
  | Board_signal _
  | Board_routing_pending _
  | Board_attention _
  | Bootstrap
  | Completion_authority_rejected _
  | Task_cancelled _
  | Workspace_message _
  (* The answer arriving is itself the reply; there is nowhere further to
     route it. *)
  | Delegate_completed _
  (* The submitter is the one being woken; there is nowhere further to
     route it. *)
  | Composition_completed _
  (* The producer is the one being woken; there is nowhere further to route
     it. *)
  | Task_outcome _
  (* The cable named this Keeper; the event names no conversation. *)
  | Patchbay_event _ -> None
;;
