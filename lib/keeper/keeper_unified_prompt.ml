(** Keeper_unified_prompt — Build a single unified prompt from keeper identity
    and world observation.

    The [Own_board_posts] context layer lists the keeper's own published
    posts as raw observation rows (post_id, updated_at, title, preview) with
    no advisory wording. Board events are cursor-based and exclude
    self-authors, so a keeper sees its own published posts in the prompt
    through this layer.

    @since Unified Keeper Loop *)

open Keeper_unified_prompt_event_fields

type turn_prompt_parts = {
  world_state : string;
  world_partition : Keeper_context_layers.rendered;
  user_message : string;
}

module Layer_map = Map.Make (struct
  type t = Keeper_context_layers.layer_id

  let compare = Stdlib.compare
end)

type prepared_prompt =
  { common_layers : Keeper_context_layers.prepared_content option Layer_map.t
  ; board_with_references : Keeper_context_layers.prepared_content option
  ; frame : Keeper_context_layers.prepared_content
  ; user_message : string
  ; current_task_id : string option
  ; own_recent_actions : (Keeper_own_recent_actions.turn list, string) result
  ; workspace_memory : Workspace_memory_ledger.observation
  ; wiki_contents : Keeper_wiki_contents.t
  ; shared_storage : ((string * Keeper_storage.access) list, Keeper_storage.error) result
  }

(* Ordinary user input for an autonomous continuation. The durable checkpoint
   carries this cue and the assistant/tool suffix in normal conversation order;
   the fresh observation frame alone rides [world_state] and stays ephemeral.

   This is the last resort behind the fleet setting. Nothing classifies a
   turn by matching
   this string -- autonomy is a typed property of the turn -- and nothing may
   start, because the operator can change it. *)
let autonomous_wake_marker = Env_config_keeper.KeeperAutonomous.default_wake_prompt

(* Every line the keeper reads comes from a fragment under config/prompts, so
   an operator rewords it without an OCaml change. A render can only fail when a
   template and its call disagree about variables, which is a build-time
   mistake; the failure is placed in the line rather than dropped, because a
   silently missing line reads as an absent condition rather than a broken
   one. A slot paragraph is already trimmed by the loader (and an override at
   validation), so the rendered text is used raw and the call site owns the
   joining newlines — byte-identical to the [Printf.sprintf]/[String.concat]
   assembly it replaces. *)
let fragment_text key = function
  | Ok text -> text
  | Error detail -> key ^ ": " ^ detail
;;

let render_fragment key vars =
  fragment_text key (Prompt_registry.render_prompt_template key vars)
;;

(* An event row -- a pending mention or scope message, a fleet broadcast --
   names its source message id. A resumed session leaves out rows whose bytes
   it already holds, so without the id a new message with the same speaker and
   text would read as a row the session holds and never reach the keeper. The
   id is a required variable: an override template that drops it fails to
   render, and the failure is placed in the row as for any fragment. *)
let event_row_id_variable = "message_id"

let render_event_row key ~message_id vars =
  Prompt_registry.resolve_and_render_prompt_template
    ~required_variables:[ event_row_id_variable ]
    key
    ((event_row_id_variable, message_id) :: vars)
  |> Result.map snd
  |> fragment_text key
;;

let format_pending_messages_section
      (messages : Keeper_world_observation_message_scope.pending_message list)
  : Keeper_context_layers.prepared_content option
  =
  match messages with
  | [] -> None
  | _ :: _ ->
    let head =
      render_fragment
        Prompt_names.keeper_world_pending_messages_heading
        [ "count", string_of_int (List.length messages) ]
      ^ "\n"
      ^ render_fragment Prompt_names.keeper_world_pending_messages_intro []
      ^ "\n"
    in
    let rows =
      List.map
        (fun message ->
           let row =
             match message.Keeper_world_observation_message_scope.kind with
             | Keeper_world_observation_message_scope.Mention ->
               render_event_row
                 Prompt_names.keeper_world_pending_messages_mention_row
                 ~message_id:message.message_id
                 [ "speaker", message.speaker; "content", message.content ]
             | Keeper_world_observation_message_scope.Scope ->
               render_event_row
                 Prompt_names.keeper_world_pending_messages_scope_row
                 ~message_id:message.message_id
                 [ "speaker", message.speaker; "content", message.content ]
           in
           let skipped =
             if message.skipped_before = 0
             then ""
             else
               render_fragment
                 Prompt_names.keeper_world_pending_messages_skipped
                 [ "count", string_of_int message.skipped_before ]
               ^ "\n"
           in
           skipped ^ row ^ "\n")
        messages
    in
    Some (Keeper_context_layers.prepare_rows ~head ~rows ~tail:"\n")

let format_fleet_messages_section
      (messages : Keeper_world_observation_message_scope.fleet_message list)
  : Keeper_context_layers.prepared_content option
  =
  match messages with
  | [] -> None
  | _ :: _ ->
    let head =
      render_fragment
        Prompt_names.keeper_world_fleet_messages_heading
        [ "count", string_of_int (List.length messages) ]
      ^ "\n"
      ^ render_fragment Prompt_names.keeper_world_fleet_messages_intro []
      ^ "\n"
    in
    let rows =
      List.map
        (fun (message : Keeper_world_observation_message_scope.fleet_message) ->
           render_event_row
             Prompt_names.keeper_world_fleet_messages_row
             ~message_id:message.fleet_message_id
             [ "speaker", message.fleet_speaker; "content", message.fleet_content ]
           ^ "\n")
        messages
    in
    Some (Keeper_context_layers.prepare_rows ~head ~rows ~tail:"\n")

(* The argument object rides on a refusal and not on a success, for the reason
   this module already gives for outputs: a call that landed is a fact, and
   "the returned body is where the bytes are". The request body is the same
   kind of bulk. What a keeper must not repeat is a refused call, and to
   recognise that one it has to read what it sent.

   The two are not the same size. Keeper [analyst], 2026-08-23: 1,312 calls
   succeeded carrying 538,743 bytes of arguments, 20 were refused carrying
   6,417. Replaying the successes put 120,951 bytes of this section into a
   131,072-byte model input and the keeper refused every turn for eight hours.

   This is a narrower section, not a truncated one -- no call disappears and
   no argument is cut mid-string. A keeper that needs the arguments of a call
   that succeeded is asking what it did, which is what the board, the task and
   the goal sections answer. *)
(* The rejected-call digest is rendered ahead of the rows. A refused call
   replays its argument object, and an argument object has no size of its
   own: five refusals carrying a 4 KB body would put 20 KB into the digest.

   The digest exists to name the call so it is not repeated, which the tool
   name and the head of the arguments do. With at most eight digests
   (Keeper_own_recent_actions.digest_failures), bounding each one is what
   makes the digest's worst case a number: about 2 KB. *)
let rejected_digest_input_bytes = 240

let rejected_digest_input input =
  match Tool_output.decode_from_agent_core input with
  | Tool_output.Decoded _ -> input
  | Tool_output.Invalid_marker _ | Tool_output.Not_marker ->
    String_util.utf8_safe ~max_bytes:rejected_digest_input_bytes ~suffix:"…" input
    |> String_util.to_string
;;

(* A turn is rendered as rows in the recorded order. Successful calls that
   follow one another with the same attribution are one row: the attribution
   is stated once, and each tool is named once per run with the number of
   calls in it. A refusal, deferral, unrecorded call or explicit gap
   ends a run. The digest counts refusals before the display selection.

   One saved prompt stated the same attribution 216 times, once per
   successful call, and those repeats were 31% of its characters. *)
type own_recent_actions_ok_run =
  { run_provenance : Keeper_own_recent_actions.provenance
  ; run_tools_newest_first : (string * int) list
  }

(* The turn's rows so far: the finished rows newest first, and the run of
   successful calls that is still open. *)
type own_recent_actions_rows =
  { finished_newest_first : string list
  ; open_run : own_recent_actions_ok_run option
  ; details_visible : bool
  ; has_delegation_receipt : bool
  }

let same_provenance
    (a : Keeper_own_recent_actions.provenance)
    (b : Keeper_own_recent_actions.provenance)
  =
  Option.equal String.equal a.Keeper_own_recent_actions.task_id b.Keeper_own_recent_actions.task_id
  && Option.equal
       String.equal
       a.Keeper_own_recent_actions.trace_id
       b.Keeper_own_recent_actions.trace_id
;;

(* Two distinct argument objects can share a shortened preview. Leave the
   reason in their digest entries when the usual coordinates would no
   longer distinguish them. *)
let ambiguous_refusal_preview failures (digest : Keeper_own_recent_actions.failure_digest) preview =
  List.exists
    (fun (other : Keeper_own_recent_actions.failure_digest) ->
       other.failure_last_turn = digest.failure_last_turn
       && String.equal other.failure_tool digest.failure_tool
       && same_provenance other.failure_provenance digest.failure_provenance
       && other.failure_input <> digest.failure_input
       && match other.failure_input with
          | Arguments input -> String.equal (rejected_digest_input input) preview
          | Artifact_reference | Unstated_input -> false)
    failures
;;

let add_tool_to_run run tool =
  match run.run_tools_newest_first with
  | (last_tool, count) :: earlier when String.equal last_tool tool ->
    { run with run_tools_newest_first = (last_tool, count + 1) :: earlier }
  | tools -> { run with run_tools_newest_first = (tool, 1) :: tools }
;;

let format_own_recent_actions_turn ~limit ~current_task_id (turn : Keeper_own_recent_actions.turn) =
  let turn_id = string_of_int turn.turn_id in
  let provenance_json provenance =
    Keeper_own_recent_actions.provenance_to_json ~current_task_id provenance
    |> Yojson.Safe.to_string
  in
  let ok_run_row run =
    let tools =
      List.rev run.run_tools_newest_first
      |> List.map (fun (tool, count) ->
        if count = 1 then tool else Printf.sprintf "%s ×%d" tool count)
      |> String.concat ", "
    in
    render_fragment
      Prompt_names.keeper_world_own_recent_actions_turn_ok_row
      [ "provenance", provenance_json run.run_provenance
      ; "turn_id", turn_id
      ; "tools", tools
      ]
  in
  let close_run rows =
    match rows.open_run with
    | None -> rows.finished_newest_first
    | Some run -> ok_run_row run :: rows.finished_newest_first
  in
  let add_own_row rows row =
    { rows with finished_newest_first = row :: close_run rows; open_run = None }
  in
  let add_call rows (call : Keeper_own_recent_actions.call) =
    let provenance = provenance_json call.provenance in
    let add_success () =
      match rows.open_run with
      | Some run when same_provenance run.run_provenance call.provenance ->
        { rows with open_run = Some (add_tool_to_run run call.tool) }
      | Some _ | None ->
        { rows with finished_newest_first = close_run rows
        ; open_run =
            Some
              { run_provenance = call.provenance
              ; run_tools_newest_first = [ call.tool, 1 ]
              }
        }
    in
    let open Keeper_own_recent_actions in
    match call.outcome, call.input with
    | Delegate_call delegation, (Arguments _ | Artifact_reference | Unstated_input) ->
      let fields = [ "provenance", provenance; "turn_id", turn_id; "tool", call.tool ] in
      let receipt = Keeper_delegation_history.to_json delegation in
      let row = match receipt with
        | None ->
          render_fragment Prompt_names.keeper_world_own_recent_actions_turn_delegate_unconfirmed_row fields
        | Some receipt ->
          render_fragment Prompt_names.keeper_world_own_recent_actions_turn_delegate_row
            (fields @ [ "lookup", Keeper_tool_name.to_string Keeper_delegate_status
                      ; "receipt", Yojson.Safe.to_string receipt ])
      in
      add_own_row
        { rows with has_delegation_receipt = rows.has_delegation_receipt || Option.is_some receipt }
        row
    | Posted_call { post; recorded_at }, (Arguments _ | Artifact_reference | Unstated_input) ->
      let observation =
        `Assoc
          [ "service", `String (Keeper_surface_post_record.service_label post.service)
          ; "has_receipt", `Bool post.has_receipt
          ; "recorded_at", Json_encode.string_opt recorded_at
          ]
        |> Yojson.Safe.to_string
      in
      add_own_row rows
        (render_fragment
           Prompt_names.keeper_world_own_recent_actions_turn_post_row
           [ "provenance", provenance; "turn_id", turn_id; "tool", call.tool
           ; "post", observation ])
    | Ok_call, (Arguments _ | Artifact_reference | Unstated_input) -> add_success ()
    | Command_call { result; execution_id; reply_failed },
      (Arguments _ | Artifact_reference | Unstated_input) ->
      (match Keeper_tool_settlement.of_command result with
       | Succeeded when not reply_failed -> add_success ()
       | Succeeded | Failed | Unsettled ->
         add_own_row rows
           (render_fragment Prompt_names.keeper_world_own_recent_actions_command_row
              [ "provenance", provenance; "turn_id", turn_id; "tool", call.tool
              ; "reply_failed", string_of_bool reply_failed
              ; "execution_id", Yojson.Safe.to_string (Json_encode.string_opt execution_id)
              ; "result", Yojson.Safe.to_string (Keeper_command_result.to_json result) ]))
    (* The record does not say whether the input was arguments or a stored
       reference, so neither the input nor the refusal text that may print it
       back is shown; the row says that instead of guessing. *)
    | Failed_call (None | Some _), Unstated_input ->
      add_own_row
        rows
        (render_fragment
           Prompt_names.keeper_world_own_recent_actions_turn_rejected_unstated_input_row
           [ "provenance", provenance; "turn_id", turn_id; "tool", call.tool ])
    (* The refusal text is left off too, whichever stage refused. Before
       execution it prints the argument object back
       (Agent_core.Tool_input_validation.format_errors_inline), which would put
       the reference on this row again; after execution it is the tool's own
       text about input that was not arguments, and the row already names
       that cause. *)
    | Failed_call (None | Some _), Artifact_reference ->
      add_own_row
        rows
        (render_fragment
           Prompt_names.keeper_world_own_recent_actions_turn_rejected_artifact_reference_row
           [ "provenance", provenance; "turn_id", turn_id; "tool", call.tool ])
    | Failed_call None, Arguments input ->
      add_own_row
        rows
        (render_fragment
           Prompt_names.keeper_world_own_recent_actions_turn_rejected_row
           [ "provenance", provenance; "turn_id", turn_id; "tool", call.tool; "input", input ])
    | Failed_call (Some detail), Arguments input ->
      let key = Prompt_names.keeper_world_own_recent_actions_turn_rejected_detail_row in
      let vars =
        [ "provenance", provenance; "turn_id", turn_id; "tool", call.tool
        ; "input", input; "detail", detail ]
      in
      (* Check the template that actually rendered this row. An override
         may omit the reason or its attribution. In that case keep the
         digest's original detail, as on a failed render. *)
      (match Prompt_registry.resolve_and_render_prompt_template
               ~required_variables:(List.map fst vars) key vars with
       | Ok (_, row) -> add_own_row rows row
       | Error _ ->
         (* Respect a shorter override. Its row alone cannot replace the
            digest's reason, even if the template changes on the retry. *)
         add_own_row { rows with details_visible = false } (render_fragment key vars))
    | Deferred_call, (Arguments _ | Artifact_reference | Unstated_input) ->
      add_own_row
        rows
        (render_fragment
           Prompt_names.keeper_world_own_recent_actions_turn_deferred_row
           [ "provenance", provenance; "turn_id", turn_id; "tool", call.tool ])
    | Unrecorded_call, (Arguments _ | Artifact_reference | Unstated_input) ->
      add_own_row
        rows
        (render_fragment
           Prompt_names.keeper_world_own_recent_actions_turn_unrecorded_row
           [ "provenance", provenance; "turn_id", turn_id; "tool", call.tool ])
  in
  let initial =
    { finished_newest_first = []; open_run = None
    ; details_visible = true; has_delegation_receipt = false }
  in
  let add rows = function
    | Keeper_own_recent_actions.Detail call -> add_call rows call
    | Keeper_own_recent_actions.Omitted {first; last; count; commands} ->
      let omitted =
        render_fragment Prompt_names.keeper_world_own_recent_actions_omitted
          [ "turn_id", turn_id; "first", string_of_int first
          ; "last", string_of_int last; "count", string_of_int count ]
      in
      let rows = add_own_row {rows with details_visible=false} omitted in
      (match Keeper_own_recent_actions.command_counts_json commands with
       | None -> rows
       | Some counts ->
         add_own_row rows
           (render_fragment Prompt_names.keeper_world_own_recent_actions_omitted_commands
              [ "counts", Yojson.Safe.to_string counts ]))
  in
  let rows = List.fold_left add initial (Keeper_own_recent_actions.display_calls ~limit turn) in
  (close_run rows |> List.rev |> String.concat "\n"), (rows.details_visible, rows.has_delegation_receipt)
;;


(* Whether any task the keeper holds is linked to a goal.
   [Held_task_link_unreadable]: the backlog or the goal-task link registry
   could not be read authoritatively, so the answer is unknown and the row says
   so instead of reading as unlinked. *)
type held_task_link =
  | Served_by_held_task
  | Not_served_by_held_task
  | Held_task_link_unreadable

(* The latest proof verdict the verification ledger holds for a Goal, read
   against the Goal's current criterion. *)
type proof_verdict =
  | No_verdict_for_current_criterion
  | Verdict_for_current_criterion of Goal_verification.verdict
  | Proof_cannot_be_judged of Goal_verification.verifying_issue

(* What the prompt knows about one active goal. [phase] and [criterion] are
   options for a caller that states a summary directly;
   [active_goal_summaries] always fills both from the store. The summary
   carries the phase so a [Verifying] goal is named under proof rather than
   reading as ordinary open work — the gate must not make the goal disappear
   from the keeper's view. [priority] and [created_at] are the stored values
   the System orders the Goals by. *)
type goal_summary =
  { summary_goal_id : string
  ; summary_title : string
  ; summary_priority : int
  ; summary_created_at : string
  ; summary_phase : Goal_phase.t option
  ; summary_criterion : Goal_store.criterion option
  ; summary_review_note : string option
  ; summary_measurement : (Goal_measurement.t option, string) result
  ; summary_verdict : (proof_verdict, string) result
  ; summary_held_task_link : held_task_link
  }

(** Format active Goal rows: id and title. These change only when a Goal is
    created, renamed or closed, so the block can sit in the System prompt. What
    a Goal asks for and how far it is are {!goal_observation_rows}; the Goals
    in [Verifying] are {!format_goals_awaiting_proof}. Empty summaries supply no
    rows; the authoritative observation still carries its heading. Unobserved
    summaries do not authorize a fallback Goal list. *)
let format_goal_summaries (summaries : goal_summary list) : string =
  String.concat "\n"
    (List.map
       (fun summary ->
          if summary.summary_title = ""
          then
            render_fragment
              Prompt_names.keeper_world_active_goals_row_untitled
              [ "goal_id", summary.summary_goal_id ]
          else
            render_fragment
              Prompt_names.keeper_world_active_goals_row
              [ "goal_id", summary.summary_goal_id; "title", summary.summary_title ])
       summaries)

(* The System lists the Goals by (priority, created_at, id). A
   completion request, a refuted proof and a reopen each write [updated_at],
   the store's second sort key, and leave these three as they were. The
   System rows show no priority, so this order is where it still shows. *)
let compare_system_order left right =
  match Int.compare left.summary_priority right.summary_priority with
  | 0 ->
    (match String.compare left.summary_created_at right.summary_created_at with
     | 0 -> String.compare left.summary_goal_id right.summary_goal_id
     | order -> order)
  | order -> order
;;

let in_system_order summaries = List.stable_sort compare_system_order summaries

let is_awaiting_proof summary =
  match summary.summary_phase with
  | Some Goal_phase.Verifying -> true
  | Some
      ( Goal_phase.Awaiting_confirmation | Goal_phase.Executing | Goal_phase.Completed
      | Goal_phase.Dropped | Goal_phase.Paused _ | Goal_phase.Blocked _ )
  | None -> false
;;

(** The Goals in [Verifying], by id in the System's order: completion is
    requested and the proof is being judged out-of-band, so the keeper keeps
    working the linked tasks instead of re-requesting completion. [None] when
    no Goal is. These rows ride the turn's trailing context, which every round
    of the turn carries. *)
let format_goals_awaiting_proof (summaries : goal_summary list) : string option =
  match List.filter is_awaiting_proof (in_system_order summaries) with
  | [] -> None
  | awaiting ->
    Some
      (render_fragment Prompt_names.keeper_world_goals_awaiting_proof_heading
         [ "count", string_of_int (List.length awaiting) ]
       ^ "\n"
       ^ String.concat "\n"
           (List.map
              (fun summary ->
                 render_fragment Prompt_names.keeper_world_goals_awaiting_proof_row
                   [ "goal_id", summary.summary_goal_id ])
              awaiting)
       ^ "\n\n")
;;

let is_awaiting_confirmation summary =
  match summary.summary_phase with
  | Some Goal_phase.Awaiting_confirmation -> true
  | Some
      ( Goal_phase.Executing | Goal_phase.Verifying | Goal_phase.Completed
      | Goal_phase.Dropped | Goal_phase.Paused _ | Goal_phase.Blocked _ )
  | None -> false
;;

(* The proof state every keeper reads. A refuted proof names no reason here:
   the reason is as long as the verifier wrote it. *)
let goal_verdict_lines summary =
  match summary.summary_verdict with
  | Ok No_verdict_for_current_criterion -> []
  | Ok
      (Verdict_for_current_criterion
         { Goal_verification.outcome = Goal_verification.Proven; recorded_at; _ }) ->
    [ render_fragment Prompt_names.keeper_world_active_goals_verdict_passed
        [ "recorded_at", recorded_at ] ]
  | Ok
      (Verdict_for_current_criterion
         { Goal_verification.outcome = Goal_verification.Refuted _; recorded_at; _ }) ->
    [ render_fragment Prompt_names.keeper_world_active_goals_verdict_refuted
        [ "recorded_at", recorded_at ] ]
  | Ok (Proof_cannot_be_judged issue) ->
    [ render_fragment Prompt_names.keeper_world_active_goals_verdict_cannot_be_judged
        [ "issue", Goal_verification.verifying_issue_to_string issue ] ]
  | Error reason ->
    [ render_fragment Prompt_names.keeper_world_active_goals_verdict_unavailable
        [ "reason", reason ] ]
;;

(* What the keeper that holds a linked Task works from: the verifier's reason,
   the criterion, the latest note and the latest measurement. The reason and
   the note are free text. Quoted as a JSON string, each stays on one line and
   its end is visible. *)
let held_goal_lines summary =
  let refusal =
    match summary.summary_verdict with
    | Ok
        (Verdict_for_current_criterion
           { Goal_verification.outcome = Goal_verification.Refuted { reason }; _ }) ->
      [ render_fragment Prompt_names.keeper_world_active_goals_verdict_refuted_reason
          [ "reason", Yojson.Safe.to_string (`String reason) ] ]
    | Ok
        ( Verdict_for_current_criterion
            { Goal_verification.outcome = Goal_verification.Proven; _ }
        | No_verdict_for_current_criterion | Proof_cannot_be_judged _ )
    | Error _ -> []
  in
  let criterion =
    match summary.summary_criterion with
    | None -> []
    | Some criterion ->
      [ render_fragment Prompt_names.keeper_world_active_goals_criterion
          [ "criterion", Goal_store.criterion_to_yojson criterion |> Yojson.Safe.to_string ] ]
  in
  let note =
    match summary.summary_review_note with
    | None -> []
    | Some note ->
      [ render_fragment Prompt_names.keeper_world_active_goals_review
          [ "note", Yojson.Safe.to_string (`String note) ] ]
  in
  let measurement =
    match summary.summary_measurement with
    (* A Goal awaiting a person is not work for the keeper, so a missing
       measurement is not turned into a request to measure it. *)
    | Ok None when is_awaiting_confirmation summary -> []
    | Ok None ->
      [ render_fragment Prompt_names.keeper_world_active_goals_measurement_not_recorded [] ]
    | Ok (Some record) ->
      [ render_fragment Prompt_names.keeper_world_active_goals_measurement_reported
          [ "measurement", Goal_measurement.to_yojson record |> Yojson.Safe.to_string ] ]
    | Error reason ->
      [ render_fragment Prompt_names.keeper_world_active_goals_measurement_unavailable
          [ "reason", reason ] ]
  in
  refusal @ criterion @ note @ measurement
;;

(** One row per Goal that has something to say to this keeper, named by its id:
    a Goal a held Task is linked to, with what the work needs; a Goal awaiting
    a person, with its title, because Active Goals does not list it; and a Goal
    with a proof verdict. When the held-Task links cannot be read, every Goal
    has a row that says so. A measurement is recorded, a review lands or a Task
    is claimed without any Goal event, so these rows ride the turn's trailing
    context instead of the System prompt. *)
let goal_observation_rows (summaries : goal_summary list) : string list =
  List.filter_map
    (fun summary ->
       let mark, held =
         match summary.summary_held_task_link with
         | Served_by_held_task ->
           ( [ render_fragment Prompt_names.keeper_world_active_goals_yours_annotation [] ]
           , held_goal_lines summary )
         | Held_task_link_unreadable ->
           ( [ render_fragment
                 Prompt_names.keeper_world_active_goals_held_task_link_unreadable_annotation [] ]
           , [] )
         | Not_served_by_held_task -> [], []
       in
       let awaiting =
         if is_awaiting_confirmation summary
         then
           [ render_fragment Prompt_names.keeper_world_goal_observations_awaiting_confirmation
               [ "title", Yojson.Safe.to_string (`String summary.summary_title) ] ]
         else []
       in
       match mark, awaiting @ goal_verdict_lines summary @ held with
       | [], [] -> None
       | mark, lines ->
         let goal =
           render_fragment Prompt_names.keeper_world_goal_observations_row
             [ "goal_id", summary.summary_goal_id ]
         in
         Some (String.concat "\n" (String.concat " " (goal :: mark) :: lines)))
    summaries
;;

(* The quoted texts one block of a request brings: current Task requirements,
   webhooks in the turn input, Board posts and comments in the world frame.
   A text that does not fit is read by the ids its row names. Seven days to
   2026-12-24 held 11,691 turns with a Board text; in 90% of them every text fits. *)
let quoted_texts_max_bytes = 16_384

(* The contract is outside text. Keep one JSON value on one line, including
   when a criterion contains a newline or spells a closing prompt tag. *)
let format_completion_requirements requirements =
  let json = Yojson.Safe.to_string requirements in
  let omitted () =
    render_fragment Prompt_names.keeper_world_current_task_requirements_omitted []
  in
  if String.length json > quoted_texts_max_bytes
  then omitted ()
  else
    let quoted = Keeper_prompt.escape_json_tags json in
    let row =
      render_fragment Prompt_names.keeper_world_current_task_requirements
        [ "requirements", quoted ]
    in
    if String.length row <= quoted_texts_max_bytes then row else omitted ()
;;

(** Render the keeper's own claimed task as standing context.
    The scheduled cycle always runs when proactive lifecycle is enabled, and
    the model must see the work it is holding: id, title, status, and the prior
    owner's handoff summary when one exists. *)
let format_current_task_with_heading ~heading ?requirements ?(other_held_ids = [])
      (task : Masc_domain.task) : string =
  let status_line =
    match task.Masc_domain.task_status with
    | Masc_domain.Claimed { assignee; claimed_at } ->
      render_fragment
        Prompt_names.keeper_world_current_task_status_claimed
        [ "assignee", assignee; "claimed_at", claimed_at ]
    | Masc_domain.InProgress { assignee; started_at } ->
      render_fragment
        Prompt_names.keeper_world_current_task_status_in_progress
        [ "assignee", assignee; "started_at", started_at ]
    | Masc_domain.AwaitingVerification { submitted_at; _ } ->
      render_fragment
        Prompt_names.keeper_world_current_task_status_awaiting_verification
        [ "submitted_at", submitted_at ]
    | Masc_domain.Todo ->
      render_fragment Prompt_names.keeper_world_current_task_status_todo []
    | Masc_domain.Done _ ->
      render_fragment Prompt_names.keeper_world_current_task_status_done []
    | Masc_domain.Cancelled _ ->
      render_fragment Prompt_names.keeper_world_current_task_status_cancelled []
  in
  let buf = Buffer.create 256 in
  Buffer.add_string buf ("### " ^ heading ^ "\n");
  Buffer.add_string buf
    (render_fragment
       Prompt_names.keeper_world_current_task_row
       [ "task_id", task.Masc_domain.id
       ; "title", task.Masc_domain.title
       ; "status", status_line
       ]
     ^ "\n");
  Option.iter
    (fun value -> Buffer.add_string buf (format_completion_requirements value ^ "\n"))
    requirements;
  (match task.Masc_domain.handoff_context with
   | Some (Masc_domain.Handoff_unreadable { reason; raw = _ }) ->
     (* The stored note exists but cannot be read; saying so keeps the model
        from reading the task as one nobody left a note on (#38219). *)
     Buffer.add_string
       buf
       (render_fragment
          Prompt_names.keeper_world_current_task_handoff_unreadable
          [ "reason", reason ]
        ^ "\n")
   | Some (Masc_domain.Handoff_decoded h) ->
       (* A handoff can come from a previous owner, so the note
          must say whose it is. Without this the model reads another agent's
          first-person account ("I already verified the spec") as its own
          recollection, which is worse than not showing the note at all. The
          author is stated even when it is the current holder — a keeper that
          has to compare cannot do so from a line that is sometimes attributed
          and sometimes not. *)
     let attribution =
       match h.Masc_domain.updated_by, h.Masc_domain.updated_at with
       | Some who, Some at ->
         " "
         ^ render_fragment
             Prompt_names.keeper_world_current_task_attribution_full
             [ "who", who; "at", at ]
       | Some who, None ->
         " "
         ^ render_fragment
             Prompt_names.keeper_world_current_task_attribution_who
             [ "who", who ]
       | None, Some at ->
         " "
         ^ render_fragment
             Prompt_names.keeper_world_current_task_attribution_at
             [ "at", at ]
       | None, None ->
         " " ^ render_fragment Prompt_names.keeper_world_current_task_attribution_none []
     in
     if h.Masc_domain.summary <> "" then
       Buffer.add_string
         buf
         (render_fragment
            Prompt_names.keeper_world_current_task_handoff
            [ "attribution", attribution; "summary", h.Masc_domain.summary ]
          ^ "\n");
     (match h.Masc_domain.next_step with
      | Some step when step <> "" ->
        Buffer.add_string
          buf
          (render_fragment
             Prompt_names.keeper_world_current_task_handoff_next_step
             [ "attribution", attribution; "step", step ]
           ^ "\n")
      | Some _ | None -> ());
     (* The refs are where the previous owner's work actually is. Dropping
          them leaves prose that points at an address the model never receives,
          and the artifact/board readers that resolve them are already
          model-visible. *)
     (match h.Masc_domain.evidence_refs with
      | [] -> ()
      | refs ->
        Buffer.add_string
          buf
          (render_fragment
             Prompt_names.keeper_world_current_task_handoff_evidence
             [ "attribution", attribution; "refs", String.concat ", " refs ]
           ^ "\n"))
   | None -> ());
  (match other_held_ids with
   | [] -> ()
   | ids ->
     let task_ids = String.concat ", " (List.map Keeper_id.Task_id.to_string ids) in
     Buffer.add_string buf
       (render_fragment Prompt_names.keeper_world_current_task_other_held
          [ "task_ids", task_ids ] ^ "\n"));
  Buffer.add_char buf '\n';
  Buffer.contents buf

(* The selected ID can outlive the hold. Only an active assignment in this
   snapshot justifies a claim of ownership or a list of other held tasks. *)
let format_current_task ?other_held_ids (task : Masc_domain.task) =
  let heading, ids, requirements =
    match task.Masc_domain.task_status, other_held_ids with
    | Masc_domain.AwaitingVerification _, _ ->
      Prompt_names.keeper_world_current_task_heading_submitted, [], None
    | (Masc_domain.Claimed _ | Masc_domain.InProgress _), Some ids ->
      ( Prompt_names.keeper_world_current_task_heading_held
      , ids
      , Task.Completion_review.completion_requirements task.contract )
    | (Masc_domain.Claimed _ | Masc_domain.InProgress _), None
    | (Masc_domain.Todo | Masc_domain.Done _ | Masc_domain.Cancelled _), _ ->
      Prompt_names.keeper_world_current_task_heading_selected, [], None
  in
  format_current_task_with_heading
    ~heading:(render_fragment heading []) ?requirements ~other_held_ids:ids task

(** Format one conversation endpoint presence line. *)
let format_surface_presence (p : Gate_surface.surface_presence) : string =
  let endpoint =
    match p.surface with
    | Gate_surface.Dashboard -> "dashboard"
    | Gate_surface.Discord { channel_id = Some channel; _ } ->
        Printf.sprintf "discord #%s" channel
    | Gate_surface.Discord { workspace_id = Some guild_id; channel_id = None } ->
        Printf.sprintf "discord server %s" guild_id
    | Gate_surface.Discord { workspace_id = None; channel_id = None } -> "discord"
    | Gate_surface.Slack_app { workspace_id } ->
        Printf.sprintf "slack app %s" workspace_id
    | Gate_surface.Gate { channel; channel_id = Some channel_id } ->
        Printf.sprintf "%s #%s" channel channel_id
    | Gate_surface.Gate { channel; channel_id = None } -> channel
  in
  let state =
    render_fragment
      (if p.alive
       then Prompt_names.keeper_world_connected_surfaces_state_alive
       else Prompt_names.keeper_world_connected_surfaces_state_offline)
      []
  in
  Printf.sprintf "%s (%s)" endpoint state
;;

(* What a degraded observation permits the Keeper to conclude is prose, and it
   lives with the other prompt text under [config/prompts]. This module keeps
   the state detection and the task id.

   The data-only fallback is not a second source of truth: it exists because
   the fact that the current task is in a degraded state has to reach the
   prompt even if its sentence cannot be rendered, and losing the fact is worse
   than losing the wording. [test_prompt_templates_render] renders every
   registered key with its declared variables, so a broken template is a CI
   failure rather than something this branch quietly absorbs. *)
let observation_prose key vars ~fallback =
  match Prompt_registry.render_prompt_template key vars with
  | Ok text -> String.trim text ^ "\n\n"
  | Error detail ->
    Log.Misc.error
      "keeper observation prompt %s did not render, falling back to the bare \
       observation: %s"
      key
      detail;
    fallback
;;

let format_current_task_observation = function
  | Keeper_world_observation_inputs.No_current_task -> None
  | Keeper_world_observation_inputs.Current_task { task; other_held_ids } ->
    Some (format_current_task ?other_held_ids task)
  | Keeper_world_observation_inputs.Recovered_current_task { task; recovery } ->
    Some
      (format_current_task_with_heading
         ~heading:
           (render_fragment Prompt_names.keeper_world_current_task_heading_recovery [])
         task
       ^ observation_prose
           Prompt_names.keeper_observation_recovered_current_task
           []
           ~fallback:("- recovery_path=" ^ recovery.recovery_path ^ "\n\n"))
  | Keeper_world_observation_inputs.Current_task_missing { task_id; recovery = None } ->
    let task_id = Keeper_id.Task_id.to_string task_id in
    Some
      (observation_prose
         Prompt_names.keeper_observation_current_task_absent
         [ "task_id", task_id ]
         ~fallback:("### Current Task\n- task_id=" ^ task_id ^ "\n\n"))
  | Keeper_world_observation_inputs.Current_task_missing
      { task_id; recovery = Some recovery } ->
    let task_id = Keeper_id.Task_id.to_string task_id in
    Some
      (observation_prose
         Prompt_names.keeper_observation_current_task_absent_in_recovery
         [ "task_id", task_id ]
         ~fallback:
           ("### Current Task\n- task_id="
            ^ task_id
            ^ " recovery_path="
            ^ recovery.recovery_path
            ^ "\n\n"))
  | Keeper_world_observation_inputs.Current_task_unavailable { task_id; error = _ } ->
    let task_id = Keeper_id.Task_id.to_string task_id in
    Some
      (observation_prose
         Prompt_names.keeper_observation_current_task_unobservable
         [ "task_id", task_id ]
         ~fallback:("### Current Task\n- task_id=" ^ task_id ^ "\n\n"))
;;

let format_approval_authority_observation
      (observation : Keeper_world_observation.approval_authority_observation)
  =
  let buffer = Buffer.create 512 in
  let revision = string_of_int observation.revision in
  let pending_count = string_of_int (List.length observation.pending) in
  Buffer.add_string buffer
    (render_fragment Prompt_names.keeper_context_approval_authority_heading []);
  Buffer.add_char buffer '\n';
  (match observation.state with
   | Keeper_world_observation.Approval_authority_complete ->
     Buffer.add_string buffer
       (render_fragment
          Prompt_names.keeper_context_approval_authority_state_complete
          [ "revision", revision; "pending_count", pending_count ])
   | Keeper_world_observation.Approval_authority_partial { read_error_count } ->
     Buffer.add_string buffer
       (render_fragment
          Prompt_names.keeper_context_approval_authority_state_partial
          [ "revision", revision
          ; "pending_count", pending_count
          ; "read_error_count", string_of_int read_error_count
          ])
   | Keeper_world_observation.Approval_authority_unavailable ->
     Buffer.add_string buffer
       (render_fragment
          Prompt_names.keeper_context_approval_authority_state_unavailable
          [ "revision", revision ]));
  Buffer.add_char buffer '\n';
  List.iter
    (fun approval ->
       Buffer.add_string buffer
         (format_prompt_row (approval_observation_fields approval));
       Buffer.add_char buffer '\n')
    observation.pending;
  Buffer.add_string buffer
    (render_fragment Prompt_names.keeper_context_approval_authority_footer []);
  Buffer.add_string buffer "\n\n";
  Buffer.contents buffer
;;

type answered_ask_turn_input = {
  ask_id : string;
  evidence_fingerprint : string;
  text : string;
  answered_by : Keeper_input_speaker.person;
}

(* Fingerprint material: depends on [Keeper_ask.answer_to_json] and deterministic
   [Yojson.Safe.to_string] float serialization of [answered_at]. Bump the
   ["ask-answer-v1:"] prefix version if either serialization shape changes. *)
let answered_ask_evidence_fingerprint
    (input : Keeper_world_observation.answered_ask_input)
  =
  let canonical =
    `Assoc
      [ "ask_id", `String input.original_ask.ask_id
      ; "answered_at", `Float input.answered_at
      ; "answers", `List (List.map Keeper_ask.answer_to_json input.answers)
      ]
    |> Yojson.Safe.to_string
  in
  "ask-answer-v1:" ^ Agent_core_sha256.hex canonical
;;

let answered_ask_rows (observation : Keeper_world_observation.world_observation) =
  observation.pending_board_events
  |> List.filter_map (fun (event : Keeper_world_observation.pending_board_event) ->
    match event.event_kind with
    | Keeper_world_observation.Ask_answered_row { answered_by; input; _ } ->
      Some (event, answered_by, input)
    | Keeper_world_observation.Board_post_created _ | Keeper_world_observation.Board_post_updated _
    | Keeper_world_observation.Fork_completed _
    | Keeper_world_observation.Board_comment_added _
    | Keeper_world_observation.Board_reaction_changed _ | Keeper_world_observation.Board_vote_cast _
    | Keeper_world_observation.Delegate_completed _ | Keeper_world_observation.Schedule_due _
    | Keeper_world_observation.External_attention _
    | Keeper_world_observation.Completion_authority_rejected _
    | Keeper_world_observation.Task_outcome _ | Keeper_world_observation.Task_cancelled _
    | Keeper_world_observation.Work_event _ -> None)
;;

let answered_ask_inputs observation =
  answered_ask_rows observation
  |> List.map (fun (event, answered_by, input) ->
      { ask_id = event.Keeper_world_observation.post_id
      ; evidence_fingerprint = answered_ask_evidence_fingerprint input
      ; text = format_board_event_text event
      ; answered_by
      })
;;

(* The host writes the wake cue and quotes admitted scheduled work and answered
   Asks after it. Ask attribution names only its responders; a scheduled wake
   does not infer an operator identity or grant effect authority. *)
let autonomous_input_speaker observation =
  Keeper_input_speaker.Host_prompt
    (Keeper_input_speaker.Autonomous_wake
       { answered_asks =
           List.map
             (fun (_, answered_by, _) -> answered_by)
             (answered_ask_rows observation)
       })
;;

(* Whose words the row of one pending event carries. An Ask answer's
   [answered_by] is a kind of speaker ({!Keeper_input_speaker.person}) and names
   no workspace, so no account can be looked up by it; a schedule row names no
   writer at all. *)
let event_entry (event : Keeper_world_observation.pending_board_event) =
  match event.event_kind with
  | Keeper_world_observation.External_attention counterpart ->
    Outside_text_laws.Embedded counterpart.writers
  | Keeper_world_observation.Work_event { received = Some quoted; _ } ->
    Outside_text_laws.Embedded quoted.writers
  | Keeper_world_observation.Delegate_completed answer ->
    Outside_text_laws.Carried_row answer.dc_writers
  | Keeper_world_observation.Work_event
      { received = None; outcome = Some (Keeper_event_queue.Walk_answer { writers; text = _ }); _ }
    -> Outside_text_laws.Carried_row (Some writers)
  | Keeper_world_observation.Board_post_created _ | Keeper_world_observation.Board_post_updated _
  | Keeper_world_observation.Board_comment_added _
  | Keeper_world_observation.Board_reaction_changed _ | Keeper_world_observation.Board_vote_cast _
  | Keeper_world_observation.Ask_answered_row _
  | Keeper_world_observation.Fork_completed _
  | Keeper_world_observation.Schedule_due _
  | Keeper_world_observation.Completion_authority_rejected _
  | Keeper_world_observation.Task_outcome _ | Keeper_world_observation.Task_cancelled _
  | Keeper_world_observation.Work_event
      { received = None
      ; outcome =
          ( None
          | Some (Keeper_event_queue.Outcome_text _ | Keeper_event_queue.Deliberation _) )
      ; _
      } -> Outside_text_laws.Carried_row None
;;

let pending_event_writers (observation : Keeper_world_observation.world_observation) =
  List.concat_map
    (fun event -> Outside_text_laws.entry_writers (event_entry event))
    observation.pending_board_events
;;

module For_testing = struct
  let board_event_fields = board_event_fields
  let scheduled_wake_fields = scheduled_wake_fields
end

let format_scheduled_automation_summary
    (summary : Keeper_world_observation.scheduled_automation_observation)
  : string option
  =
  let actionable = summary.due_ready_count > 0 in
  if (not actionable) && summary.active_count = 0
  then None
  else (
    let ubuf = Buffer.create 256 in
    Buffer.add_string ubuf
      (render_fragment Prompt_names.keeper_world_scheduled_automation_heading [] ^ "\n");
    Buffer.add_string
      ubuf
      (render_fragment
         Prompt_names.keeper_world_scheduled_automation_counts
         [ "active", string_of_int summary.active_count
         ; "ready", string_of_int summary.due_ready_count
         ]
       ^ "\n");
    (match summary.next_due_at with
     | None -> ()
     | Some due_at ->
       Buffer.add_string ubuf
         (render_fragment
            Prompt_names.keeper_world_scheduled_automation_next_due
            [ "due_at", Masc_domain.iso8601_of_unix_seconds due_at ]
          ^ "\n"));
    if summary.items <> []
    then (
      Buffer.add_string
        ubuf
        (render_fragment
           Prompt_names.keeper_world_scheduled_automation_attention_heading
           []
         ^ "\n");
      List.iter
        (fun item ->
           Buffer.add_string ubuf (format_scheduled_automation_item item);
           Buffer.add_char ubuf '\n')
        summary.items;
      Buffer.add_string
        ubuf
        (render_fragment Prompt_names.keeper_world_scheduled_automation_attention_note []
         ^ "\n"));
    Buffer.add_char ubuf '\n';
    Some (Buffer.contents ubuf))
;;

(* RFC redelivered-wake-shows-its-prior-attempts D4: a wake the keeper already
   opened a turn for is shown with those turns, newest [max] only. The ledger
   read happens in the caller; this stays a pure rendering of what it found. *)
let wake_redelivery_max_attempts = 5

let format_scheduled_wake_redelivery ~subject (attempts : Keeper_reaction_ledger.turn_attempt list) =
  let total = List.length attempts in
  let shown =
    List.filteri (fun index _ -> index >= total - wake_redelivery_max_attempts) attempts
  in
  let attempt_line (attempt : Keeper_reaction_ledger.turn_attempt) =
    let disposition =
      match attempt.disposition with
      | None -> "none_recorded"
      | Some disposition -> Keeper_reaction_ledger.Turn_disposition.to_string disposition
    in
    let finished_at =
      match attempt.finished_at with
      | None -> ""
      | Some at -> " finished_at=" ^ Masc_domain.iso8601_of_unix_seconds at
    in
    "  " ^ render_fragment
      Prompt_names.keeper_world_scheduled_wake_redelivery_attempt
      [ "attempt", string_of_int attempt.attempt
      ; "started_at", Masc_domain.iso8601_of_unix_seconds attempt.started_at
      ; "disposition", disposition
      ; "finished_at", finished_at
      ]
  in
  let older =
    if total > wake_redelivery_max_attempts
    then
      [ "  "
        ^ render_fragment
            Prompt_names.keeper_world_scheduled_wake_redelivery_older
            [ "count", string_of_int (total - wake_redelivery_max_attempts) ]
      ]
    else []
  in
  render_fragment
    Prompt_names.keeper_world_scheduled_wake_redelivery_note
    [ "subject", subject
    ; "count", string_of_int total
    ; "attempts", String.concat "\n" (List.map attempt_line shown @ older)
    ]
;;

let format_scheduled_wake_observations
    ?(prior_attempts : (string * Keeper_reaction_ledger.turn_attempt list) list = [])
    (events : Keeper_world_observation.pending_board_event list) =
  if events = []
  then None
  else (
    let ubuf = Buffer.create 512 in
    let groups = group_scheduled_wake_events events in
    Buffer.add_string ubuf
      ((match events, groups with
        | [ _ ], [ _ ] ->
          render_fragment Prompt_names.keeper_world_scheduled_wake_heading_single []
        | _ ->
          render_fragment
            Prompt_names.keeper_world_scheduled_wake_heading_multi
            [ "events", string_of_int (List.length events)
            ; "series", string_of_int (List.length groups)
            ])
       ^ "\n");
    Buffer.add_string ubuf
      (render_fragment Prompt_names.keeper_world_scheduled_wake_intro [] ^ "\n");
    List.iter
      (fun group ->
         Buffer.add_string ubuf
           (format_prompt_row (scheduled_wake_group_fields group));
         Buffer.add_char ubuf '\n';
         let ids = scheduled_wake_group_occurrence_ids group in
         let merged = List.compare_length_with ids 1 > 0 in
         List.iter
           (fun id ->
              match List.assoc_opt id prior_attempts with
              | None | Some [] -> ()
              | Some attempts ->
                let subject =
                  if merged
                  then Printf.sprintf "occurrence_id=%S" id
                  else "this occurrence"
                in
                Buffer.add_string ubuf (format_scheduled_wake_redelivery ~subject attempts);
                Buffer.add_char ubuf '\n')
           ids)
      groups;
    Buffer.add_char ubuf '\n';
    Some (Buffer.contents ubuf))
;;

(* The ledger read for [format_scheduled_wake_observations]: only a turn that
   carries wake rows reads, once per occurrence. [not_before] is the clock
   reading taken before the scan; the turn's own [turn_started] row is written
   after prompt assembly, so it cannot be visible here, and the bound keeps it
   out should that order ever change. A read that fails, or rows the decoder
   refuses, leave the block as it renders without prior attempts and log one
   warning; what was decoded before a quarantine is still shown. *)
let scheduled_wake_prior_attempts ~base_path ~keeper_name ~not_before
    (events : Keeper_world_observation.pending_board_event list) =
  List.filter_map
    (fun (event : Keeper_world_observation.pending_board_event) ->
       if not (Keeper_world_observation.is_scheduled_automation_event event)
       then None
       else (
         match
           Keeper_reaction_ledger.event_queue_turn_attempts_result
             ~not_before:(Some not_before)
             ~base_path
             ~keeper_name
             ~stimulus_id:event.post_id
         with
         | Ok (Keeper_reaction_ledger.Attempts_complete attempts) ->
           Some (event.post_id, attempts)
         | Ok
             (Keeper_reaction_ledger.Attempts_quarantined
                { attempts; quarantined_record_count; first_reason }) ->
           Log.Keeper.warn
             "scheduled wake prior attempts: %d ledger row(s) refused keeper=%s \
              stimulus=%s first=%s"
             quarantined_record_count
             keeper_name
             event.post_id
             (Keeper_reaction_ledger.row_quarantine_reason_to_string first_reason);
           Some (event.post_id, attempts)
         | Error error ->
           Log.Keeper.warn
             "scheduled wake prior attempts unreadable keeper=%s stimulus=%s: %s"
             keeper_name
             event.post_id
             (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string
                error);
           None))
    events
;;

let format_completion_authority_rejection_observations
    (events : Keeper_world_observation.pending_board_event list) =
  let rows =
    List.filter_map
      (fun (event : Keeper_world_observation.pending_board_event) ->
         match event.event_kind with
         | Keeper_world_observation.Completion_authority_rejected rejection ->
           Some
             (format_prompt_row
                [ event_reference event
                ; "task_id", rejection.Keeper_event_queue.car_task_id
                ; "verification_id", rejection.car_verification_id
                ; ( "authority_kind"
                  , Masc_domain.completion_authority_kind rejection.car_authority )
                ; ( "authority_actor"
                  , Masc_domain.completion_authority_actor rejection.car_authority )
                ; "reason", rejection.car_reason
                ]
              ^ "\n")
         | Keeper_world_observation.Task_outcome _
         | Keeper_world_observation.Board_post_created _
  | Keeper_world_observation.Board_post_updated _
         | Keeper_world_observation.Board_comment_added _
         | Keeper_world_observation.Board_reaction_changed _
         | Keeper_world_observation.Board_vote_cast _
         | Keeper_world_observation.Schedule_due _
         | Keeper_world_observation.External_attention _
         | Keeper_world_observation.Task_cancelled _
         | Keeper_world_observation.Work_event _
         | Keeper_world_observation.Delegate_completed _
         | Keeper_world_observation.Ask_answered_row _
         | Keeper_world_observation.Fork_completed _ -> None)
      events
  in
  match rows with
  | [] -> None
  | _ ->
    Some
      (render_fragment
         Prompt_names.keeper_world_completion_authority_heading
         [ "count", string_of_int (List.length rows) ]
       ^ "\n"
       ^ render_fragment Prompt_names.keeper_world_completion_authority_intro []
       ^ "\n"
       ^ String.concat "" rows
       ^ "\n")
;;

(* The approval twin of the renderer above, joined with it under the same
   completion-authority layer. The outcome fields carry the correlation keys;
   there is no reason field because an approval carries none. *)
let format_task_outcome_observations
    (events : Keeper_world_observation.pending_board_event list) =
  let rows =
    List.filter_map
      (fun (event : Keeper_world_observation.pending_board_event) ->
         match event.event_kind with
         | Keeper_world_observation.Task_outcome outcome ->
           Some
             (format_prompt_row
                [ event_reference event
                ; "task_id", outcome.Keeper_event_queue.to_task_id
                ; "verification_id", outcome.to_verification_id
                ; ( "authority_kind"
                  , Masc_domain.completion_authority_kind outcome.to_authority )
                ; ( "authority_actor"
                  , Masc_domain.completion_authority_actor outcome.to_authority )
                ]
              ^ "\n")
         | Keeper_world_observation.Board_post_created _
  | Keeper_world_observation.Board_post_updated _
         | Keeper_world_observation.Board_comment_added _
         | Keeper_world_observation.Board_reaction_changed _
         | Keeper_world_observation.Board_vote_cast _
         | Keeper_world_observation.Schedule_due _
         | Keeper_world_observation.External_attention _
         | Keeper_world_observation.Completion_authority_rejected _
         | Keeper_world_observation.Task_cancelled _
         | Keeper_world_observation.Work_event _
         | Keeper_world_observation.Delegate_completed _
         | Keeper_world_observation.Ask_answered_row _
         | Keeper_world_observation.Fork_completed _ -> None)
      events
  in
  match rows with
  | [] -> None
  | _ ->
    Some
      (render_fragment
         Prompt_names.keeper_world_task_outcomes_heading
         [ "count", string_of_int (List.length rows) ]
       ^ "\n"
       ^ render_fragment Prompt_names.keeper_world_task_outcomes_intro []
       ^ "\n"
       ^ String.concat "" rows
       ^ "\n")
;;

(* Cancellations of Tasks this Keeper authored. Rendered in their own section
   rather than under Board Activity: no Board post exists to point at, and the
   canceller's reason is the only account of why work the Keeper asked for
   stopped. The [reason] field is emitted only when the canceller gave one:
   collapsing [None] to the empty string would render "no reason was given"
   and "the reason given was empty" as the same row. *)
let format_task_cancellation_observations
    (events : Keeper_world_observation.pending_board_event list) =
  let rows =
    List.filter_map
      (fun (event : Keeper_world_observation.pending_board_event) ->
         match event.event_kind with
         | Keeper_world_observation.Task_cancelled cancellation ->
           let identity =
             [ event_reference event
             ; "task_id", cancellation.Keeper_event_queue.tc_task_id
             ; "cancelled_by", cancellation.tc_cancelled_by
             ]
           in
           let fields =
             match cancellation.tc_reason with
             | None -> identity
             | Some reason -> identity @ [ "reason", reason ]
           in
           Some (format_prompt_row fields ^ "\n")
         | Keeper_world_observation.Board_post_created _
  | Keeper_world_observation.Board_post_updated _
         | Keeper_world_observation.Board_comment_added _
         | Keeper_world_observation.Board_reaction_changed _
         | Keeper_world_observation.Board_vote_cast _
         | Keeper_world_observation.Schedule_due _
         | Keeper_world_observation.External_attention _
         | Keeper_world_observation.Completion_authority_rejected _
         | Keeper_world_observation.Task_outcome _
         | Keeper_world_observation.Work_event _
         | Keeper_world_observation.Delegate_completed _
         | Keeper_world_observation.Ask_answered_row _
         | Keeper_world_observation.Fork_completed _ -> None)
      events
  in
  match rows with
  | [] -> None
  | _ ->
    Some
      (render_fragment
         Prompt_names.keeper_world_task_cancellations_heading
         [ "count", string_of_int (List.length rows) ]
       ^ "\n"
       (* "another actor", not "another Keeper": the wake is enqueued for any
          canceller, and an operator cancelling a Task is routine. Naming the
          canceller a Keeper would assign an operator's decision to a peer and
          change how the author follows it up. The cancelled_by field on each
          row carries who it actually was. *)
       ^ render_fragment Prompt_names.keeper_world_task_cancellations_intro []
       ^ "\n"
       ^ String.concat "" rows
       ^ "\n")
;;

let work_retry_fields (history : Keeper_work_event_retries.evidence) =
  let omitted = max 0 (List.length history.attempts - wake_redelivery_max_attempts) in
  let describe (attempt : Keeper_work_event_retries.attempt) =
    let label = Option.fold ~none:"none_recorded" ~some:Keeper_turn_log_codec.outcome_token attempt.outcome in
    Printf.sprintf "%d=%s" attempt.number label
  in
  let shown = List.filteri (fun index _ -> index >= omitted) history.attempts in
  (if shown = [] then [] else ["recent_turns", String.concat " " (List.map describe shown)])
  @ (if omitted > 0 then ["older_matches", string_of_int omitted] else [])
  @ (if history.read_incomplete then ["turn_history", "incomplete"] else [])
;;

(* Events patchbay cables delivered. A row is the event's one sentence, and
   an end that came with words adds them: what a deliberation concluded, or
   the reason a check ended with. The row's post id is not shown: it is the
   event id, and a Keeper that read it would be reading patchbay structure to
   do its work. The sentence names Tasks, Goals and actors as callers gave
   them, and a model or a check wrote the outcome, so both cross the same
   quoting as every other row field. *)
let format_work_event_observations ~retries
    (events : Keeper_world_observation.pending_board_event list) =
  let rows =
    List.filter_map
      (fun (event : Keeper_world_observation.pending_board_event) ->
         match event.event_kind with
         | Keeper_world_observation.Work_event { sentence; outcome; received = _; wake = _ } ->
           let outcome =
             match outcome with
             | None -> []
             | Some outcome -> work_outcome_fields outcome
           in
           let history = Keeper_work_event_retries.for_post retries ~post_id:event.post_id in
           let prior = Option.fold ~none:[] ~some:work_retry_fields history in
           Some (format_prompt_row (("event", sentence) :: (outcome @ prior)) ^ "\n", Option.is_some history)
         | Keeper_world_observation.Board_post_created _
         | Keeper_world_observation.Board_post_updated _
         | Keeper_world_observation.Board_comment_added _
         | Keeper_world_observation.Board_reaction_changed _
         | Keeper_world_observation.Board_vote_cast _
         | Keeper_world_observation.Schedule_due _
         | Keeper_world_observation.External_attention _
         | Keeper_world_observation.Completion_authority_rejected _
         | Keeper_world_observation.Task_outcome _
         | Keeper_world_observation.Task_cancelled _
         | Keeper_world_observation.Delegate_completed _
         | Keeper_world_observation.Ask_answered_row _
         | Keeper_world_observation.Fork_completed _ -> None)
      events
  in
  match rows with
  | [] -> None
  | _ ->
    Some
      (render_fragment
         Prompt_names.keeper_world_work_events_heading
         [ "count", string_of_int (List.length rows) ]
       ^ "\n"
       ^ render_fragment Prompt_names.keeper_world_work_events_intro []
       ^ "\n"
       ^ (if List.exists snd rows
          then render_fragment Prompt_names.keeper_world_work_events_retries [] ^ "\n"
          else "")
       ^ String.concat "" (List.map fst rows)
       ^ "\n")
;;

(* What arrived with the webhooks among these events. Their rows stay in the
   world frame, which marks the turn as holding text of an unknown writer; the
   bodies go into the turn input, which later tool rounds still hold. *)
let format_webhooks_received (events : Keeper_world_observation.pending_board_event list) =
  (* Only whole bodies compete for quoted body space. Operator-selected
     facts stay with each admitted event even after another body used it. *)
  let _, rows =
    List.fold_left
      (fun (used, rows) -> function
         | Lane_webhook_turn_input.Facts fields ->
             used, format_prompt_row ["webhook_context", Yojson.Safe.to_string fields] :: rows
         | Body text ->
             let row = format_prompt_row [ "webhook", text ] in
             let used_with_row = used + String.length row in
             if used_with_row <= quoted_texts_max_bytes
             then used_with_row, row :: rows
             else used, rows)
      (0, [])
      (List.filter_map Keeper_world_observation.webhook_received events)
  in
  match rows with
  | [] -> None
  | _ :: _ ->
    Some
      (String.concat "\n"
         (render_fragment Prompt_names.keeper_world_webhooks_received_intro []
          :: List.rev rows))
;;

let combine_prompt_sections sections =
  match List.filter_map Fun.id sections with
  | [] -> None
  | values -> Some (String.concat "" values)
;;

(* Every Board row crosses one neutral observation boundary. Author, post kind,
   and exact-mention state remain source/routing context only; none of them
   grants instruction authority. Relevance and action remain model decisions,
   while external effects still cross the Gate. *)
(* Claimable Tasks are a discovery list rather than already-admitted durable
   input. Keep that projection bounded. Board Activity renders every admitted
   row: all-ready Event Queue admission ACKs the whole batch on turn completion,
   so hiding a row would claim the Keeper saw input that never reached its
   prompt. Only the words of a Board post or comment can be left out, and the
   row then says how long they are. *)
let claimable_task_render_budget_rows = 10

let take n xs = List.filteri (fun i _ -> i < n) xs

let render_board_observations
      (events : Keeper_world_observation.pending_board_event list)
  : string
  =
  (* Only a Board text counts toward the budget: its row names the ids that
     read it again. A delegated answer, a connector message and a fork result
     have no such read that always answers, so they stay whole. *)
  let _, rows =
    List.fold_left
      (fun (used, rows) (event : Keeper_world_observation.pending_board_event) ->
         let row = format_board_event_text event in
         match event.event_kind, event.preview with
         | (Board_post_created _ | Board_post_updated _ | Board_comment_added _), Some content ->
           let used_with_row = used + String.length row in
           if used_with_row <= quoted_texts_max_bytes
           then used_with_row, row :: rows
           else
             ( used
             , format_prompt_row
                 (board_event_fields { event with preview = None }
                  @ [ "content_bytes", string_of_int (String.length content) ])
               :: rows )
         | (Board_post_created _ | Board_post_updated _ | Board_comment_added _), None
         | ( ( Board_reaction_changed _ | Board_vote_cast _ | Delegate_completed _
             | Ask_answered_row _ | Fork_completed _
             | Schedule_due _ | External_attention _ | Completion_authority_rejected _
             | Task_outcome _ | Task_cancelled _ | Work_event _ )
           , _ ) -> used, row :: rows)
      (0, [])
      events
  in
  render_fragment Prompt_names.keeper_world_board_activity_intro []
  ^ "\n"
  ^ String.concat "\n" (List.rev rows)
;;

let board_activity events =
  match events with
  | [] -> None
  | _ :: _ ->
    Some (render_fragment Prompt_names.keeper_world_board_activity_heading
            ["count", string_of_int (List.length events)] ^ "\n"
          ^ render_board_observations events ^ "\n\n")
;;

(* Keep the current event, its receipt and route whole. Only a typed fork
   event can contribute an optional preceding result. A Board post with
   lookalike content is ordinary text. *)
let board_references events =
  let reduce preview =
    let member = Yojson.Safe.Util.member in
    match Yojson.Safe.from_string preview with
    | `Assoc fields ->
      (match List.assoc_opt "previous_proposal" fields with
       | Some (`Assoc _ as prior) when member "basis" prior = `String "current"
                                      && member "result" prior <> `Null ->
         let link = `Assoc ["fork_id",member "fork_id" prior;
                            "sequence",member "sequence" prior; "basis",`String "current"] in
         let value = `Assoc (List.remove_assoc "previous_proposal" fields
                             @ ["previous_proposal",link; "previous_proposal_status",`String "capacity"]) in
         Some (Yojson.Safe.to_string value)
       | None | Some _ -> None)
    | _ -> None
    | exception Yojson.Json_error _ -> None in
  let changed = ref false in
  let events = List.map (fun (event:Keeper_world_observation.pending_board_event) ->
    match event.event_kind,event.preview with
    | Fork_completed _,Some preview ->
      (match reduce preview with
       | Some text when String.length text < String.length preview ->
         changed := true; {event with preview=Some text}
       | None | Some _ -> event)
    | (Fork_completed _ | Board_post_created _ | Board_post_updated _
      | Board_comment_added _ | Board_reaction_changed _ | Board_vote_cast _
      | Delegate_completed _ | Ask_answered_row _ | Schedule_due _ | External_attention _
      | Completion_authority_rejected _
      | Task_outcome _ | Task_cancelled _ | Work_event _),_ -> event) events in
  if !changed then Option.map Keeper_context_layers.prepare_content (board_activity events)
  else None
;;

(* The keeper's own published posts, rendered as neutral observation rows.
   post_id is included so the model can fetch the full body via board get and
   judge for itself whether a new post would repeat earlier content. No
   advisory wording: the rows are data, not instructions. *)
let format_own_board_post_text (post : Board.post) : string =
  format_prompt_row
    [ "post_id", Board.Post_id.to_string post.id
    ; "updated_at", Masc_domain.iso8601_of_unix_seconds post.updated_at
      (* What the Board did with it. The record carries these; the row dropped
         them, so a Keeper reading its own posts could not tell an answered one
         from an ignored one. A new vote also arrives as a [vote_cast] Board
         Activity row the moment it lands; this row is the running total.
         Counts, not advice: the rows stay data. *)
    ; "replies", string_of_int post.reply_count
    ; "votes", Printf.sprintf "+%d/-%d" post.votes_up post.votes_down
    ; "title", Keeper_types_profile.short_preview ~max_len:80 post.title
    ; "preview", Keeper_types_profile.short_preview ~max_len:80 post.body
    ]
;;

let autonomous_trigger_lines
    ~(decision : Keeper_world_observation.keeper_cycle_decision) : string list =
  match decision.channel, decision.should_run with
  | Keeper_world_observation.Scheduled_autonomous, true ->
    let lines =
      [ Some
          (render_fragment
             Prompt_names.keeper_world_autonomous_trigger_scheduler_scheduled
             [])
      ; (match Keeper_world_observation.verdict_reasons_to_strings decision.verdict with
         | [] -> None
         | reasons ->
           Some
             (render_fragment
                Prompt_names.keeper_world_autonomous_trigger_reasons
                [ "reasons", String.concat ", " reasons ]))
      ]
    in
    List.filter_map Fun.id lines
  | Keeper_world_observation.Reactive, true ->
      (* When the scheduler's real decision is threaded in, a
         stimulus-driven turn states its wake reasons instead of rendering
         nothing. Reactive payloads (mentions, board events, scope messages)
         still render in their own layers; event-queue stimuli (bootstrap,
         no-progress recovery, schedule-due, connector attention) surface
         ONLY here — before this arm the model had no trace of why it woke. *)
    render_fragment Prompt_names.keeper_world_autonomous_trigger_scheduler_reactive []
    ::
    (match Keeper_world_observation.verdict_reasons_to_strings decision.verdict with
     | [] -> []
     | reasons ->
       [ render_fragment
           Prompt_names.keeper_world_autonomous_trigger_reasons
           [ "reasons", String.concat ", " reasons ]
       ])
  | (Keeper_world_observation.Reactive, false)
  | (Keeper_world_observation.Scheduled_autonomous, false) -> []

let effective_instructions
    ~(meta : Keeper_meta_contract.keeper_meta)
    ?(profile_defaults : Keeper_types_profile.keeper_profile_defaults option)
    ()
  =
  (* DET-OK: total default between two known sources. *)
  match profile_defaults with
  | Some d -> Option.value d.instructions ~default:meta.instructions
  | None -> meta.instructions
;;

(* A verdict counts only when it judged the Goal's current criterion
   ([Goal_verification.relation_for_goal]); one on an earlier revision is not
   this criterion's verdict. A [Verifying] Goal reads its row through
   [Goal_verification.classify_verifying_record], the same reading the
   verifier binds against, which also names a row no verifier can judge. *)
let proof_verdict_of_record ~(goal : Goal_store.goal) record =
  match goal.phase with
  | Goal_phase.Verifying ->
    (match Goal_verification.classify_verifying_record ~goal record with
     | Goal_verification.Current_pending _ -> No_verdict_for_current_criterion
     | Goal_verification.Current_verdict (_, verdict) -> Verdict_for_current_criterion verdict
     | Goal_verification.Unavailable_request issue -> Proof_cannot_be_judged issue)
  | Goal_phase.Executing | Goal_phase.Awaiting_confirmation | Goal_phase.Completed
  | Goal_phase.Dropped | Goal_phase.Paused _ | Goal_phase.Blocked _ ->
    (match record with
     | None -> No_verdict_for_current_criterion
     | Some (record : Goal_verification.record) ->
       (match Goal_verification.relation_for_goal ~goal record with
        | Goal_verification.Stale_criterion -> No_verdict_for_current_criterion
        | Goal_verification.Current ->
          (match record.completion with
           | Goal_verification.Completion_idle | Goal_verification.Proof_pending _ ->
             No_verdict_for_current_criterion
           | Goal_verification.Proof_proven verdict
           | Goal_verification.Proof_refuted verdict
           | Goal_verification.Human_confirmed (verdict, _) ->
             Verdict_for_current_criterion verdict)))
;;

(* Titles, phases and stored criteria of Goals open to progress or awaiting
   human confirmation. Active-work selection remains in the world observation
   and Active Goals renderer. The phase rides along so the
   Goals_awaiting_proof layer can name a
   [Verifying] goal: the gate must not make the goal read as ordinary open
   work, nor disappear.

   A Goal is shared intent and names no keeper, so every turn carries the same
   list whether or not the keeper holds a task. The keeper chooses which Goal
   its work advances. The tasks the keeper holds ([Claimed] or [InProgress],
   any of them, not only the current task) mark the Goals their link registry
   entries name. The backlog and the link registry are read authoritatively,
   like the turn's task context, and only when an open Goal exists; when either
   read fails, every row is marked unknown rather than unlinked. *)
let active_goal_summaries ~(config : Workspace.config) ~(keeper_name : string) =
  Result.map
    (fun goals ->
       let open_goals =
         List.filter
           (fun (goal : Goal_store.goal) ->
              match goal.phase with
              | Goal_phase.Executing | Goal_phase.Verifying | Goal_phase.Awaiting_confirmation -> true
              | Goal_phase.Completed | Goal_phase.Dropped | Goal_phase.Paused _ | Goal_phase.Blocked _ -> false)
           goals
       in
       let served_goal_ids () =
         let open Result.Syntax in
         let* backlog = Workspace_backlog.read_backlog_r config in
         match
           Workspace_task.active_owned_task_ids_for_agent
             config ~agent_name:keeper_name backlog
         with
         | [] -> Ok Workspace_backlog.Task_id_set.empty
         | held_task_ids ->
           let+ goals_by_task =
             Workspace_goal_index.read_task_goal_map_authoritative_r config
           in
           List.concat_map
             (fun task_id -> Workspace_goal_index.goals_for_task goals_by_task ~task_id)
             held_task_ids
           |> Workspace_backlog.Task_id_set.of_list
       in
       let held_task_link =
         match open_goals with
         | [] -> fun _goal_id -> Not_served_by_held_task
         | _ :: _ ->
           (match served_goal_ids () with
            | Ok served_set ->
              fun goal_id ->
                if Workspace_backlog.Task_id_set.mem goal_id served_set
                then Served_by_held_task
                else Not_served_by_held_task
            | Error detail ->
              Log.Keeper.warn
                "active goals: held-task goal links unreadable keeper=%s: %s"
                keeper_name detail;
              fun _goal_id -> Held_task_link_unreadable)
       in
       let measurements =
         match open_goals with
         | [] -> Ok []
         | _ :: _ -> Goal_measurement.load config
       in
       let verdict_records =
         match open_goals with
         | [] -> Ok Goal_store.Goal_id_map.empty
         | _ :: _ -> Goal_verification.load_records_by_goal_id_authoritative config
       in
       List.map
         (fun (goal : Goal_store.goal) ->
            { summary_goal_id = goal.id
            ; summary_title = goal.title
            ; summary_priority = goal.priority
            ; summary_created_at = goal.created_at
            ; summary_phase = Some goal.phase
            ; summary_criterion = Some (Goal_store.criterion_of_goal goal)
            ; summary_review_note = goal.last_review_note
            ; summary_measurement = Goal_measurement.latest_for_goal measurements goal
            ; summary_verdict =
                Result.map
                  (fun records ->
                     proof_verdict_of_record ~goal
                       (Goal_store.Goal_id_map.find_opt goal.id records))
                  verdict_records
            ; summary_held_task_link = held_task_link goal.id
            })
         open_goals)
    (Goal_store.list_goals_result config ())
;;

(* The one projection of an unreadable goal store onto
   the prompt. Each variable is the exhaustive renderer masc_types keeps
   beside the type, so a new reason, mirror state or reset step is a compile
   error there and never a silent blank here. The prompt is where the value
   becomes text; nothing reads the text back. *)
let goal_store_unavailable_fragment_vars
      ({ file; reason; mirror; reset_step } : Goal_store.unavailable)
  =
  [ "reason", Goal_store_unavailable.reason_to_string reason
  ; "file", file
  ; "mirror", Goal_store_unavailable.mirror_status_to_string mirror
  ; "reset", Goal_store_unavailable.reset_step_to_string reset_step
  ]
;;

(* The active-work selection over the observed Goals: a Goal awaiting a person
   is observed but not offered. A summary stated without a phase is kept. *)
let offered_as_active_work summary =
  match summary.summary_phase with
  | Some phase -> Goal_phase.admits_self_directed_progress phase
  | None -> true
;;

let active_work_goal_ids summaries =
  List.filter_map
    (fun summary ->
       match offered_as_active_work summary with
       | true -> Some summary.summary_goal_id
       | false -> None)
    summaries
;;

let format_active_goal_summaries = function
  | Error unavailable ->
    Some (render_fragment Prompt_names.keeper_world_active_goals_unavailable
            (goal_store_unavailable_fragment_vars unavailable) ^ "\n\n")
  | Ok summaries ->
    let summaries = List.filter offered_as_active_work summaries in
    Some
      (render_fragment Prompt_names.keeper_world_active_goals_heading
         [ "count", string_of_int (List.length summaries) ]
       ^ "\n" ^ format_goal_summaries (in_system_order summaries) ^ "\n\n")
;;

(* A notification can have been consumed or overtaken. The current primary
   assignment supplies the IDs for looking up the decision, never its prose.
   Count from the same rows, including a returned Task as in progress. *)
let format_assignments (assignments : Keeper_world_observation_inputs.assignments) =
  let module Inputs = Keeper_world_observation_inputs in
  match assignments with
  | Conflicting_rows ->
    render_fragment Prompt_names.keeper_world_namespace_state_assignment_conflict []
  | Assigned tasks ->
    let collect (claimed, working, waiting, reviews) (task_id, state) =
      let row review verification_id =
        let verification =
          match verification_id with
          | None -> []
          | Some id -> [ "verification_id", `String id ]
        in
        `Assoc
          ([ "task_id", `String (Keeper_id.Task_id.to_string task_id)
           ; "review", `String review ] @ verification)
        :: reviews
      in
      match state with
      | Inputs.Held_claim -> claimed + 1, working, waiting, reviews
      | Working -> claimed, working + 1, waiting, reviews
      | Awaiting_review id -> claimed, working, waiting + 1, row "pending" (Some id)
      | Returned_for_correction id -> claimed, working + 1, waiting, row "returned" (Some id)
      | Return_unconfirmed -> claimed, working + 1, waiting, row "unknown" None
    in
    let claimed, working, waiting, reviews = List.fold_left collect (0, 0, 0, []) tasks in
    let counts =
      render_fragment
        Prompt_names.keeper_world_namespace_state_assignments
        [ "claimed", string_of_int claimed
        ; "in_progress", string_of_int working
        ; "awaiting_verification", string_of_int waiting ]
    in
    match reviews with
    | [] -> counts
    | _ :: _ ->
      counts ^ "\n" ^
      render_fragment Prompt_names.keeper_world_namespace_state_reviews
        [ "reviews", Yojson.Safe.to_string (`List (List.rev reviews)) |> Keeper_prompt.escape_json_tags ]
;;

let format_goal_observation_summaries = function
  | Error (_ : Goal_store.unavailable) | Ok [] -> None
  | Ok (_ :: _ as summaries) ->
    let rows = goal_observation_rows summaries in
    Some
      (String.concat "\n"
         (render_fragment Prompt_names.keeper_world_goal_observations_heading
            [ "count", string_of_int (List.length rows) ]
          :: rows)
       ^ "\n\n")
;;

let format_goals_awaiting_proof_summaries = function
  | Error (_ : Goal_store.unavailable) -> None
  | Ok summaries -> format_goals_awaiting_proof summaries
;;

let render_system_prompt ~workspace_root ~(meta : Keeper_meta_contract.keeper_meta)
    ?(profile_defaults : Keeper_types_profile.keeper_profile_defaults option)
    ~group articles
  =
  let instructions = effective_instructions ~meta ?profile_defaults () in
  let constitution = World_constitution_render.articles articles in
  let base_system_prompt =
    Keeper_prompt.build_keeper_system_prompt
      ~instructions
      ~keeper_name:meta.name
      ~workspace_root
      ~constitution
      ?group
      ()
  in
  (* A second prompt asset used to be appended here as [## Turn Intent] on
     every turn. It restated the capability catalog, the Task-claim rule and
     the work-placement rule that [keeper] already carries, and its
     in-binary fallback had drifted to hold continuity statements the asset
     itself had dropped — so a keeper was told its checkpoint survives across
     cycles only when prompt config was degraded. The permanent content now
     lives in [keeper]; nothing in it varied per turn. *)
  base_system_prompt
;;

let build_system_prompt ~workspace_root ~(meta : Keeper_meta_contract.keeper_meta)
    ~(config : Workspace.config)
    ?(profile_defaults : Keeper_types_profile.keeper_profile_defaults option)
    ()
  =
  (* The world's own articles. A missing ledger is a world that has
     written no norms yet, and [load_articles] answers it as no articles. A
     ledger that exists but cannot be read is not that world: rendering it as
     no articles ran the turn without its norms and changed the prompt the
     vendor session was settled against (#38354). The read error goes back
     to the caller, which refuses the turn before dispatch. Articles only:
     the decoded history grows without bound and this turn renders just the
     held norms. *)
  let open Result.Syntax in
  let* resolve_subject = Keeper_constitution_roster.read ~config in
  let base_path = config.Workspace.base_path in
  let group =
    Option.bind profile_defaults (Keeper_declared_instructions.group ~base_path)
  in
  World_constitution_store.load_articles ~base_path ~resolve_subject
  |> Result.map (render_system_prompt ~workspace_root ~meta ?profile_defaults ~group)
;;

(* The backlog read produces three distinct facts, and the Namespace State
   section must be able to state each one. "Readable and empty" used to be
   encoded as an omitted section, which a reader of the rendered text cannot
   tell apart from "not observed": the keeper was handed nothing rather than
   an empty board. Typed here rather than left as a boolean disjunction so a
   further backlog outcome forces an arm at the render site. *)
type backlog_statement =
  | Backlog_unreadable
    (* Neither primary nor recovery was a valid current backlog. The
       accompanying zero counts are not an observation. *)
  | Backlog_readable_empty
    (* Authoritative read that returned no unclaimed or claimable rows. *)
  | Backlog_readable_with_rows
    (* Authoritative read with at least one counted row; the per-count lines
       carry the numbers. *)

let backlog_statement_of_observation
      (observation : Keeper_world_observation.world_observation)
  : backlog_statement
  =
  match observation.backlog_revision with
  | None -> Backlog_unreadable
  | Some _ ->
    let claimable_task_count =
      Keeper_world_observation.claimable_task_count observation
    in
    if observation.unclaimed_task_count = 0 && claimable_task_count = 0
    then Backlog_readable_empty
    else Backlog_readable_with_rows
;;

let format_workspace_memory_observation ?access = function
  | Workspace_memory_ledger.Missing -> None
  | Workspace_memory_ledger.Unavailable _ ->
    Some (render_fragment Prompt_names.keeper_context_workspace_memory_unavailable [] ^ "\n\n")
  | Workspace_memory_ledger.Available descriptor ->
    let briefing_status = match descriptor.briefing with
      | Some _ -> render_fragment Prompt_names.keeper_context_workspace_memory_briefing_current []
      | None -> render_fragment Prompt_names.keeper_context_workspace_memory_briefing_pending [] in
    let route = match access with
      | None -> Prompt_names.keeper_context_workspace_memory_retrieval_preview
      | Some access ->
        match Keeper_request_tool_access.route access ~name:"keeper_workspace_memory_read" with
        | Direct -> Prompt_names.keeper_context_workspace_memory_retrieval_direct
        | Discoverable -> Prompt_names.keeper_context_workspace_memory_retrieval_discoverable
        | Unavailable -> Prompt_names.keeper_context_workspace_memory_retrieval_unavailable in
    Some (render_fragment Prompt_names.keeper_context_workspace_memory_available
      [ "ledger_sha256", descriptor.ledger_sha256;
        "claim_count", string_of_int descriptor.claim_count;
        "conflict_count", string_of_int descriptor.conflict_count;
        "source", (match descriptor.source with
          | World_database -> "World Memory"
          | Curator_ledger -> "Curator");
        "briefing_status", briefing_status;
        "retrieval_route", render_fragment route [] ] ^ "\n\n")

(* The wiki's page names and how this request opens one. A name is what
   [keeper_wiki_read] takes as its topic, so the names go with the route: a
   request without the reader gets the page count alone. The names change when
   a page is added or removed, which is when the count changes too. A file put
   in the directory by hand can have any name, a line break or a comma in it
   as well, so only a name the wiki itself would give is written out and the
   rest are counted. *)
let format_wiki_observation ?access = function
  | Keeper_wiki_contents.Off | Keeper_wiki_contents.Listed [] -> None
  | Keeper_wiki_contents.Unlisted _ ->
    Some (render_fragment Prompt_names.keeper_context_wiki_unavailable [] ^ "\n\n")
  | Keeper_wiki_contents.Listed (_ :: _ as entries) ->
    let route = match access with
      | None -> Prompt_names.keeper_context_wiki_retrieval_preview
      | Some access ->
        match Keeper_request_tool_access.route access ~name:"keeper_wiki_read" with
        | Direct -> Prompt_names.keeper_context_wiki_retrieval_direct
        | Discoverable -> Prompt_names.keeper_context_wiki_retrieval_discoverable
        | Unavailable -> Prompt_names.keeper_context_wiki_retrieval_unavailable in
    let page_name = function
      | Wiki_journal.Page { file; _ } | Wiki_journal.Unreadable { file; _ } ->
        Result.to_option (Wiki_page_name.validate_page_name (Filename.remove_extension file)) in
    let names = List.filter_map page_name entries in
    let unnamed = match List.length entries - List.length names with
      | 0 -> []
      | count ->
        [ render_fragment Prompt_names.keeper_context_wiki_unnamed_files
            [ "count", string_of_int count ] ] in
    let named = match names with [] -> [] | _ :: _ -> [ String.concat ", " names ] in
    let page_names = String.concat "\n" (named @ unnamed) in
    Some (render_fragment Prompt_names.keeper_context_wiki_available
      [ "page_count", string_of_int (List.length entries);
        "retrieval_route", render_fragment route [ "page_names", page_names ] ] ^ "\n\n")

(* Assigned shared storages and request-scoped retrieval route only.
   Emits zero bytes when no storages are granted, when registry discovery
   failed, or when this request cannot call or discover
   [keeper_artifact_transfer]. Only portable names and access modes are shown;
   host paths, S3 endpoints, and credentials never enter the prompt. *)
let format_shared_storage_observation ?access = function
  | Ok [] | Error _ -> None
  | Ok (_ :: _ as folders) ->
    let route =
      match access with
      | None -> Some Prompt_names.keeper_context_shared_storage_retrieval_preview
      | Some access ->
        (match Keeper_request_tool_access.route access
                 ~name:Keeper_runtime_schemas_toml.peer_artifact.name with
         | Direct -> Some Prompt_names.keeper_context_shared_storage_retrieval_direct
         | Discoverable -> Some Prompt_names.keeper_context_shared_storage_retrieval_discoverable
         | Unavailable -> None)
    in
    (match route with
     | None -> None
     | Some route ->
       let sorted =
         List.sort (fun (a, _) (b, _) -> String.compare a b) folders
       in
       let storages =
         sorted
         |> List.map (fun (name, perm) ->
              Printf.sprintf "- %s (%s)" name (Keeper_storage.access_name perm))
         |> String.concat "\n"
       in
       Some
         (render_fragment Prompt_names.keeper_context_shared_storage_available
            [ "storages", storages
            ; "retrieval_route", render_fragment route []
            ]
          ^ "\n\n"))

let format_recent_work = function
  | Keeper_recent_work.Absent -> None
  | Evidence evidence ->
    Some (render_fragment Prompt_names.keeper_world_recent_work
            [ "evidence", evidence ] ^ "\n\n")
  | Unavailable detail ->
    Some (render_fragment Prompt_names.keeper_world_recent_work
            [ "evidence", Yojson.Safe.to_string (`Assoc ["unavailable", `String detail]) ] ^ "\n\n")
;;

(* A row is a whole turn, and the heading counts turns. The rows go out as the
   section's own rows ({!Keeper_context_layers.prepare_rows}): the window moves
   one turn at a time, so a resumed official-client session already holds all
   but the newest and is sent only the rows it lacks (#45131). *)
let format_recent_actions_section ~current_task_id own_recent_actions
  : Keeper_context_layers.prepared_content option =
  match own_recent_actions with
  | Ok [] -> None
  | Error detail ->
    (* The history could not be read. Saying so is the whole section: a
       silent absence reads as "no calls made", which is exactly the
       repeat-a-finished-task failure this layer exists to prevent. *)
    Some
      (Keeper_context_layers.prepare_content
         (render_fragment
            Prompt_names.keeper_world_own_recent_actions_unavailable
            [ "detail", detail ]
          ^ "\n\n"))
  | Ok turns ->
    let failures = Keeper_own_recent_actions.digest_failures turns in
    let limit = File_setting.(read own_calls_per_turn) in
    let rows, visibility =
      List.map (format_own_recent_actions_turn ~limit ~current_task_id) turns |> List.split
    in
    (* The digest points to the latest turn. Each row is sent with it or
       already held by the resumed session under that row's exact digest. *)
    let details_in_rows = List.for_all (fun (details, _) -> details) visibility in
    let has_receipt = List.exists (fun (_, receipt) -> receipt) visibility in
    let ubuf = Buffer.create 1024 in
    Buffer.add_string ubuf
      (render_fragment
         Prompt_names.keeper_world_own_recent_actions_heading
         [ "count", string_of_int (List.length rows) ]
       ^ "\n");
    Buffer.add_string ubuf
      (render_fragment Prompt_names.keeper_world_own_recent_actions_intro [] ^ "\n");
    if has_receipt then
      Buffer.add_string ubuf
        (render_fragment Prompt_names.keeper_world_delegation_receipt_note [] ^ "\n");
    (* The digest is the section's reason to exist: refusals buried in a
       hundred one-line rows below are the calls the keeper repeats
       (2026-08-28: same nonexistent paths re-read every turn while the
       refusals sat inside this very window). Rendered ahead of the rows. *)
    (match failures with
     | [] -> ()
     | failures ->
       (* Both lines are model-facing prose, so they live in
          config/prompts assets; a registry failure degrades to the bare data. *)
       let render key vars ~fallback =
         match Prompt_registry.render_prompt_template key vars with
         | Ok text -> String.trim text
         | Error detail ->
           Log.Misc.error
             "keeper rejected-call digest prompt %s did not render, falling back to \
              the bare data: %s"
             key
             detail;
           fallback
       in
       let heading =
         render Prompt_names.keeper_observation_rejected_digest_heading [] ~fallback:""
       in
       if not (String.equal heading "")
       then Buffer.add_string ubuf (heading ^ "\n");
       List.iter
         (fun (digest : Keeper_own_recent_actions.failure_digest) ->
           let provenance = Keeper_own_recent_actions.provenance_to_json
             ~current_task_id digest.failure_provenance |> Yojson.Safe.to_string in
           let count = string_of_int digest.failure_count in
           let last_turn = string_of_int digest.failure_last_turn in
           let row =
             match digest.failure_input with
             (* No input and no refusal text, for the reason the turn row
                gives: either one would print the reference back. *)
             | Keeper_own_recent_actions.Artifact_reference ->
               render
                 Prompt_names.keeper_observation_rejected_digest_artifact_reference_row
                 [ "provenance", provenance
                 ; "tool", digest.failure_tool
                 ; "count", count
                 ; "last_turn", last_turn
                 ]
                 ~fallback:
                   (String.concat
                      " "
                      [ "-"; digest.failure_tool; "×" ^ count; "@" ^ last_turn; provenance ])
             (* No input and no refusal text here either: the record does not
                say what the input was. *)
             | Keeper_own_recent_actions.Unstated_input ->
               render
                 Prompt_names.keeper_observation_rejected_digest_unstated_input_row
                 [ "provenance", provenance
                 ; "tool", digest.failure_tool
                 ; "count", count
                 ; "last_turn", last_turn
                 ]
                 ~fallback:
                   (String.concat
                      " "
                      [ "-"; digest.failure_tool; "×" ^ count; "@" ^ last_turn; provenance ])
             | Keeper_own_recent_actions.Arguments input ->
               let input = rejected_digest_input input in
               let detail_suffix =
                 match digest.failure_detail with
                 | None -> ""
                 | Some _ when details_in_rows
                               && not (ambiguous_refusal_preview failures digest input) -> ""
                 | Some detail -> " — " ^ detail
               in
               render
                 Prompt_names.keeper_observation_rejected_digest_row
                 [ "provenance", provenance
                 ; "tool", digest.failure_tool
                 ; "input", input
                 ; "count", count
                 ; "last_turn", last_turn
                 ; "detail_suffix", detail_suffix
                 ]
                 ~fallback:
                   (String.concat
                      " "
                      [ "-"
                      ; digest.failure_tool
                      ; input
                      ; "×" ^ count
                      ; "@" ^ last_turn ^ detail_suffix
                      ; provenance
                      ])
           in
           Buffer.add_string ubuf (row ^ "\n"))
         failures);
    (* Each row ends its own line, and the tail is the blank line that closes
       the section: the bytes are the rows joined by newlines and closed by a
       blank line, and the newest row reads the same once a newer one follows. *)
    Some
      (Keeper_context_layers.prepare_rows
         ~head:(Buffer.contents ubuf)
         ~rows:(List.map (fun row -> row ^ "\n") rows)
         ~tail:"\n")
;;

let prepare_prompt
    ~(turn_decision : Keeper_world_observation.keeper_cycle_decision)
    ~origin_channel
    ~(current_task : Keeper_world_observation_inputs.current_task_observation)
    ?(active_goal_summaries : (goal_summary list, Goal_store.unavailable) result option)
    ?(workspace_memory = Workspace_memory_ledger.Missing)
    ?(wiki_contents = Keeper_wiki_contents.Off)
    ?(shared_storage = Ok [])
    ?(lane_updates = Ok (`List []))
    ?scheduled_wake_prior_attempts
    ?(work_event_retries = Keeper_work_event_retries.empty)
    ?(continuation = Keeper_turn_log_store.No_rolled_over_turn)
    ~(observation : Keeper_world_observation.world_observation)
    () : prepared_prompt
  =
  (* No system prompt here. The turn sends the one
     [Keeper_run_context.prepare_run_context] built, so a second read of the
     constitution ledger cannot disagree with the first (#38354). *)
  (* User message: structured world observation — reactive triggers + resource state only.
     Runtime telemetry stays on its own observation paths.

     The body is an ordered fold of typed context layers (Keeper_context_layers).
     [content_of] below is an exhaustive match on [layer_id], so adding a
     world-state signal fails to compile until this match renders it, and the
     section order is the module's declared [ordered] SSOT rather than the
     implicit order of buffer writes. Byte-identical to the prior imperative
     buffer: each arm carries its own header and trailing separators, and
     [assemble] concatenates the present layers in [ordered] order. *)
  (* Prefix-cache ordering rationale and per-layer notes live on the matching
     arms of [content_of] and in Keeper_context_layers.ordered. *)
  let connector_presence =
    List.filter
      (fun (p : Gate_surface.surface_presence) ->
        match p.surface with
        | Gate_surface.Dashboard -> false
        | Gate_surface.Discord _ | Gate_surface.Slack_app _
        | Gate_surface.Gate _
          ->
            true)
      observation.connected_surfaces
  in
  let connector_presence_failures = observation.connected_surface_failures in
  let autonomous_trigger = autonomous_trigger_lines ~decision:turn_decision in
  let current_task_id =
    match current_task with
    | Keeper_world_observation_inputs.No_current_task -> None
    | Current_task { task; _ } | Recovered_current_task { task; _ } -> Some task.Masc_domain.id
    | Current_task_missing {task_id; _} | Current_task_unavailable {task_id; _} ->
      Some (Keeper_id.Task_id.to_string task_id)
  in
  let board_events = List.filter Keeper_world_observation.is_board_context_event
      observation.pending_board_events in
  let content_of : Keeper_context_layers.layer_id -> string option = function
    | Keeper_context_layers.Direct_input_source -> None
    (* 1. Active goals — stable turn context. Titles render when the caller
       resolved them. The count and the list are read off the same
       list, so the heading can never claim goals the body does not show. *)
    | Keeper_context_layers.Active_goals ->
      (match observation.active_goals, active_goal_summaries with
       | Error unavailable, _ | _, Some (Error unavailable) ->
         format_active_goal_summaries (Error unavailable)
       | Ok _, Some (Ok summaries) ->
         format_active_goal_summaries (Ok summaries)
       | Ok [], None -> format_active_goal_summaries (Ok [])
       | Ok (_ :: _), None -> None)
    (* 1a. What the Goals of this keeper's held Tasks ask for and how far they
       are, and the proof state of the others: observations that change without
       a Goal event, kept out of the System prompt the Active Goals layer
       becomes. *)
    | Keeper_context_layers.Goal_observations ->
      (match observation.active_goals, active_goal_summaries with
       | Error unavailable, _ | _, Some (Error unavailable) ->
         format_goal_observation_summaries (Error unavailable)
       | Ok _, Some (Ok summaries) -> format_goal_observation_summaries (Ok summaries)
       | Ok _, None -> None)
    (* 1a'. The Goals in [Verifying]. A completion request, a refuted proof and
       a reopen move a Goal in or out, so this is its own layer and request
       assembly turns it into the Goals_awaiting_proof block.
       An unreadable store is stated by the Active Goals layer. *)
    | Keeper_context_layers.Goals_awaiting_proof ->
      (match observation.active_goals, active_goal_summaries with
       | Ok _, Some summaries -> format_goals_awaiting_proof_summaries summaries
       | Error (_ : Goal_store.unavailable), _ | Ok _, None -> None)
    (* 1b. Current task — the claim that admitted this turn.
       Standing context: changes on claim/release, not per cycle. *)
    | Keeper_context_layers.Current_task ->
      format_current_task_observation current_task
    (* 1c. Current approval authority — a fresh typed Gate read on every turn.
       It is intentionally explicit when empty: omitting a readable zero lets
       a historical owner instruction keep an already-resolved approval alive
       in the conversation checkpoint. *)
    | Keeper_context_layers.Approval_authority ->
      Some
        (format_approval_authority_observation observation.approval_authority)
    (* 2. Connected surfaces — connector presence, changes only on bind/unbind
       or transport flaps. Omitted when only the implicit
       dashboard is attached: every keeper has the dashboard, so dashboard-only
       presence carries no signal. *)
    | Keeper_context_layers.Connected_surfaces ->
      if connector_presence <> [] || connector_presence_failures <> [] then (
        let ubuf = Buffer.create 256 in
        Buffer.add_string
          ubuf
          (render_fragment Prompt_names.keeper_world_connected_surfaces_heading [] ^ "\n");
        List.iter
          (fun p ->
            Buffer.add_string ubuf
              (Printf.sprintf "- %s\n" (format_surface_presence p)))
          observation.connected_surfaces;
        List.iter
          (fun (failure : Gate_surface.presence_failure) ->
             Buffer.add_string
               ubuf
               (render_fragment
                  Prompt_names.keeper_world_connected_surfaces_failure
                  [ "connector_id", failure.connector_id
                  ; ( "error"
                    , Channel_gate_binding_store.binding_store_error_to_string
                        failure.error )
                  ]
                ^ "\n"))
          connector_presence_failures;
        Buffer.add_char ubuf '\n';
        Buffer.add_char ubuf '\n';
        Some (Buffer.contents ubuf))
      else None
    (* 3. Namespace state — usually lower churn than inbox/board detail.
       Rendered on every turn: the backlog readability fact and the running
       fiber count are observed on every turn, and an omitted section states
       nothing about a backlog that was read and holds no rows. *)
    | Keeper_context_layers.Namespace_state ->
      Some
        (let ubuf = Buffer.create 256 in
         let claimable_task_count =
           Keeper_world_observation.claimable_task_count observation
         in
         Buffer.add_string
           ubuf
           (render_fragment Prompt_names.keeper_world_namespace_state_heading [] ^ "\n");
         (match backlog_statement_of_observation observation with
          | Backlog_unreadable ->
            Buffer.add_string
              ubuf
              (render_fragment
                 Prompt_names.keeper_world_namespace_state_backlog_unreadable
                 []
               ^ "\n")
          | Backlog_readable_empty ->
            Buffer.add_string
              ubuf
              (render_fragment Prompt_names.keeper_world_namespace_state_backlog_empty []
               ^ "\n")
          | Backlog_readable_with_rows -> ());
         (* The counts and ids below describe a set; they do not say whether it
           is the set the last turn described. A keeper that concluded "nothing
           actionable" reads "3 unclaimed" the same way whether those are the
           same three tasks or three different ones, so the conclusion outlives
           whatever made it true. A Keeper instructed to take
           unclaimed work on sight -- repeated one verbatim across every turn of
           a day while its stated reason, that the three were blocked, appeared
           nowhere in the backlog (#27629).

           The version and assignment counts come from that same primary
           read. The host section carries no task-authored text. *)
         (match observation.backlog_revision with
          | None -> ()
          | Some revision ->
            Buffer.add_string
              ubuf
              (render_fragment
                 Prompt_names.keeper_world_namespace_state_backlog_revision
                 [ "revision", string_of_int revision.version ]
               ^ "\n");
            Buffer.add_string ubuf (format_assignments revision.assignments ^ "\n"));
         if observation.unclaimed_task_count > 0
         then
           Buffer.add_string
             ubuf
             (render_fragment
                Prompt_names.keeper_world_namespace_state_unclaimed
                [ "count", string_of_int observation.unclaimed_task_count ]
              ^ "\n");
         if claimable_task_count > 0
         then (
           Buffer.add_string
             ubuf
             (render_fragment
                Prompt_names.keeper_world_namespace_state_claimable
                [ "count", string_of_int claimable_task_count ]
              ^ "\n");
           (* The count says work exists; these say which. Without them a keeper
             that wants to claim has to decide to spend a tool call first, and
             one spent 286 turns reasoning about which tasks were open from a
             12-hour-old memory rather than looking. The Goal blocks above name
             their rows for the same reason.

             Bounded like the Board activity render (#27369): a long backlog
             would otherwise push the rest of the frame out, and the heading
             says how many are shown against how many exist. *)
           match observation.claimable_tasks with
           | [] -> ()
           | summaries ->
             let row (summary : Keeper_world_observation_inputs.claimable_task_identity) =
               Printf.sprintf
                 "  - %s\n"
                 (Yojson.Safe.to_string
                    (`Assoc
                        [ ( "task_id"
                          , `String (Keeper_id.Task_id.to_string summary.task_id)
                          )
                        ; "priority", `Int summary.priority
                        ; ( "age_days"
                          , match summary.age with
                            | Keeper_world_observation_inputs.Age_days days -> `Int days
                            | Keeper_world_observation_inputs.Created_at_unreadable ->
                              `String "unreadable" )
                        ; "returns", `Int summary.returns
                        ; ( "goals"
                          , match summary.goal_links with
                            | Keeper_world_observation_inputs.Active_goals goal_ids ->
                              `List (List.map (fun goal_id -> `String goal_id) goal_ids)
                            | Keeper_world_observation_inputs.Goal_links_unread ->
                              `String "unread" )
                        ]))
             in
             (* One list in the order the observation carries: Tasks linked to
                an in-progress Goal first, then priority, then newest. Within
                one priority a Task just added is ahead of its older siblings
                (#29101). It can still fall past the budget behind Goal-linked
                or higher-priority rows; the line below counts the rows left
                out. *)
             let shown = take claimable_task_render_budget_rows summaries in
             Buffer.add_string
               ubuf
               ("  "
                ^ render_fragment
                    Prompt_names.keeper_world_namespace_state_claimable_rows
                    []
                ^ "\n");
             Buffer.add_string ubuf (String.concat "" (List.map row shown));
             if List.length summaries > List.length shown
             then
               Buffer.add_string
                 ubuf
                 (* The slot paragraph is trimmed at load, so the two-space
                   indent the budget line carries is re-added here. *)
                 ("  "
                  ^ render_fragment
                      Prompt_names.keeper_world_namespace_state_claimable_more
                      [ "count", string_of_int (List.length summaries - List.length shown)
                      ]
                  ^ "\n"));
         if observation.unclaimed_task_count > 0 && claimable_task_count = 0
         then
           Buffer.add_string
             ubuf
             (render_fragment
                Prompt_names.keeper_world_namespace_state_claimable
                [ "count", "0" ]
              ^ "\n");
         (* A Todo row whose ID is ambiguous is still present, but it
            cannot be the unique target of a claim. *)
         let unclaimed_not_offered =
           max 0 (observation.unclaimed_task_count - claimable_task_count)
         in
         if unclaimed_not_offered > 0
         then
           Buffer.add_string
             ubuf
             (render_fragment
                Prompt_names.keeper_world_namespace_state_unclaimed_not_offered
                [ "count", string_of_int unclaimed_not_offered ]
              ^ "\n");
         Buffer.add_char ubuf '\n';
         Buffer.contents ubuf)
    | Keeper_context_layers.Lane_updates -> Lane_addon_subscription.render lane_updates
    (* These five layers are assembled from the actual request projection. *)
    | Keeper_context_layers.Workspace_memory | Wiki | Shared_storage | Own_recent_actions | Recent_work -> None
    (* 4. Autonomous trigger — lower churn than reactive inboxes. *)
    | Keeper_context_layers.Autonomous_trigger ->
      if autonomous_trigger <> [] then
        Some
          ("\n"
           ^ render_fragment Prompt_names.keeper_world_autonomous_trigger_heading []
           ^ "\n"
           ^ String.concat "\n" autonomous_trigger
           ^ "\n")
      else None
    (* Standing schedule-store observations remain ephemeral. The exact admitted
       request is durable user input below, independent of discovery/tool rounds. *)
    | Keeper_context_layers.Scheduled_automation ->
      format_scheduled_automation_summary observation.scheduled_automation
    (* 5b. Completion-authority decisions — a distinct system LLM boundary.
       These rows are not Board activity and must not be routed through the
       scheduled-work renderer merely because they share the historical
       pending-event carrier. Both verdicts render here: the rejection with
       its reason, the approval with its correlation keys. *)
    | Keeper_context_layers.Completion_authority ->
      combine_prompt_sections
        [ format_completion_authority_rejection_observations
            observation.pending_board_events
        ; format_task_outcome_observations observation.pending_board_events
        ]
    (* 6b. Cancellations of Tasks this Keeper authored — the author's only
       in-prompt account of why work it filed stopped. Not Board activity: the
       cancellation produces no post. *)
    | Keeper_context_layers.Task_cancellations ->
      format_task_cancellation_observations observation.pending_board_events
    (* 6c. Events patchbay cables delivered to this Keeper, and the ends of
       the checks it started: one sentence a row about the Work, and beside
       the end of a deliberation or of a check the words it ended with. *)
    | Keeper_context_layers.Work_events ->
      format_work_event_observations ~retries:work_event_retries observation.pending_board_events
    (* Pending message rows are rendered once in exact source order as
       row-level [Head_and_rows] in [prepared_of] below so resumed sessions
       omit already-held mention rows (RFC §3.4). *)
    | Keeper_context_layers.Pending_mentions -> None
    (* 9b. Own recent board posts — the keeper's own published posts, newest
       first. Cursor-independent standing context: Board_activity only carries
       other authors' unseen posts, so this is the only in-prompt view of what
       the keeper itself has already said. Neutral rows, no advisory text. *)
    | Keeper_context_layers.Own_board_posts ->
      if observation.own_recent_board_posts <> [] then (
        let ubuf = Buffer.create 256 in
        Buffer.add_string ubuf
          (render_fragment
             Prompt_names.keeper_world_own_board_posts_heading
             [ "count", string_of_int (List.length observation.own_recent_board_posts) ]
           ^ "\n");
        Buffer.add_string ubuf
          (render_fragment Prompt_names.keeper_world_own_board_posts_intro [] ^ "\n");
        Buffer.add_string ubuf
          (observation.own_recent_board_posts
           |> List.map format_own_board_post_text
           |> String.concat "\n");
        Buffer.add_string ubuf "\n\n";
        Some (Buffer.contents ubuf))
      else None
    (* 10. Board activity — reactive trigger. All authors and post kinds share
       one neutral observation renderer. Exact mention remains routing context;
       it never promotes Board content to instruction authority. *)
    | Keeper_context_layers.Board_activity -> board_activity board_events
    (* 11. Fleet messages — rendered row-wise via [prepare_rows] in
       [prepared_of] below (RFC §4.2) so resumed sessions omit broadcasts
       already held in the window. *)
    | Keeper_context_layers.Fleet_messages -> None
  in
  let prepared_of : Keeper_context_layers.layer_id -> Keeper_context_layers.prepared_content option =
    function
    | Keeper_context_layers.Pending_mentions ->
      format_pending_messages_section observation.pending_messages
    | Keeper_context_layers.Fleet_messages ->
      format_fleet_messages_section observation.fleet_messages
    | ( Active_goals | Direct_input_source | Goal_observations | Goals_awaiting_proof
      | Current_task | Approval_authority | Connected_surfaces | Namespace_state
      | Workspace_memory | Wiki | Shared_storage | Lane_updates | Autonomous_trigger
      | Scheduled_automation | Completion_authority | Task_cancellations | Work_events
      | Own_board_posts | Board_activity | Own_recent_actions | Recent_work ) as layer ->
      Option.map Keeper_context_layers.prepare_content (content_of layer)
  in
  (* The frame is injected as ephemeral context. The turn call site passes an
     explicit [world_state_prompt] source to history persistence, so JSONL
     routing does not depend on any markdown wording below.

     The provenance line is what the sections underneath do not carry. A block
     headed "### Your Recent Board Posts" reads as something the keeper did,
     and nothing in the frame says the runtime assembled it, so a keeper that
     then reports "I checked the board" is misreading its own frame rather than
     inventing a tool call. Stating where the frame came from is what makes
     that distinction available to the model. *)
  let common_layers = List.fold_left (fun layers layer ->
    Layer_map.add layer (prepared_of layer) layers)
      Layer_map.empty Keeper_context_layers.ordered in
  (* A turn that takes up a rolled-over one reads that fact first: the inputs
     in the frame and the message are the ones the closed turn received (RFC
     turn-rolls-over-when-one-turn-overflows-the-window, D4). *)
  let continues_line =
    match continuation with
    | Keeper_turn_log_store.Continues_a_rolled_over_turn ->
      render_fragment Prompt_names.keeper_world_frame_continues_rolled_over_turn [] ^ "\n\n"
    | Keeper_turn_log_store.No_rolled_over_turn -> ""
  in
  let frame = Keeper_context_layers.prepare_content
      (render_fragment Prompt_names.keeper_world_frame_frame [] ^ "\n\n" ^ continues_line) in
  (* Delivered requests and answers are conversation input, not changing world
     observations. Dynamic context disappears after a tool round. Preserve only
     admitted typed stimuli here, never the standing schedule list or the full
     world frame. Gate and queue selection still own authority and lifecycle. *)
  let scheduled_requests =
    observation.pending_board_events
    |> List.filter Keeper_world_observation.is_scheduled_automation_event
    |> format_scheduled_wake_observations ?prior_attempts:scheduled_wake_prior_attempts
    |> Option.to_list
  in
  let answered_asks =
    List.map (fun (row : answered_ask_turn_input) -> row.text) (answered_ask_inputs observation)
  in
  let webhooks_received =
    Option.to_list (format_webhooks_received observation.pending_board_events)
  in
  (* The scheduler starts the turn this message opens, not a channel
     message, so its final text reaches no channel. The block that says so
     closes the message, the place a connector turn's [Reply delivery] takes.
     In the world frame the fact went unread after a session of connector
     turns whose final text was the reply, and a woken Keeper answered into
     the operator view (#57328). *)
  let user_message =
    String.concat "\n\n"
      (Env_config_keeper.KeeperAutonomous.wake_prompt ()
       :: (scheduled_requests @ answered_asks @ webhooks_received
           @ [ Keeper_wake_reply_delivery.render ~origin_channel ]))
  in
  { common_layers; board_with_references=board_references board_events; frame; user_message; current_task_id
  ; own_recent_actions=observation.own_recent_actions; workspace_memory; wiki_contents; shared_storage }
;;

let project_prompt prepared ?workspace_memory_access ?own_recent_actions
    ?(recent_work = Keeper_recent_work.Absent) () =
  let own_recent_actions = match own_recent_actions with
    | Some actions -> actions | None -> prepared.own_recent_actions in
  let own_recent_actions_section =
    format_recent_actions_section ~current_task_id:prepared.current_task_id own_recent_actions in
  let content_of layer = match layer with
    | Keeper_context_layers.Workspace_memory ->
      format_workspace_memory_observation ?access:workspace_memory_access prepared.workspace_memory
      |> Option.map Keeper_context_layers.prepare_content
    | Wiki -> format_wiki_observation ?access:workspace_memory_access prepared.wiki_contents
      |> Option.map Keeper_context_layers.prepare_content
    | Shared_storage ->
      format_shared_storage_observation ?access:workspace_memory_access prepared.shared_storage
      |> Option.map Keeper_context_layers.prepare_content
    | Own_recent_actions -> own_recent_actions_section
    | Recent_work -> Option.map Keeper_context_layers.prepare_content (format_recent_work recent_work)
    | Board_activity ->
      (match prepared.board_with_references,workspace_memory_access with
       | Some smaller, Some access when not (Keeper_request_tool_access.attach_previous access) ->
         Some smaller
       | (Some _ | None), (Some _ | None) -> Layer_map.find layer prepared.common_layers)
    | Active_goals | Direct_input_source | Goal_observations | Goals_awaiting_proof | Current_task | Approval_authority
    | Connected_surfaces
    | Namespace_state | Lane_updates | Autonomous_trigger | Scheduled_automation
    | Completion_authority | Task_cancellations | Work_events | Pending_mentions
    | Own_board_posts | Fleet_messages ->
      (* Captured and assembled through the same immutable [ordered] keys. *)
      Layer_map.find layer prepared.common_layers
  in
  let world_partition = Keeper_context_layers.assemble_prepared ~content_of
    |> Keeper_context_layers.prepend_prepared_unattributed World_frame prepared.frame in
  {world_state=Keeper_context_layers.text world_partition;world_partition;user_message=prepared.user_message}
;;

let emit_prompt_metrics
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~(system_prompt : string)
      { world_state; user_message; _ }
  =
  (* Tool names and availability come exclusively from the typed schemas sent
     with this turn. Prompt markdown describes behaviour rather than attempting
     to mirror that catalog. World-state observations remain byte-for-byte
     intact; unknown calls are rejected explicitly by typed dispatch. *)
  (* The only caller is the pre-request hook of [run_turn]
     (keeper_run_tools_hooks.ml, [prepare_request_dynamic_context]), for
     autonomous turns. Its [user_message] is the message [run_turn] sends. *)
  (* set_gauge only: a stray inc_counter here used to create this
     (name, labels) cell as Counter first, so the system_prompt series
     kept Counter kind, carried a non-monotonic byte length, and exported
     as masc_keeper_prompt_segment_bytes_total while user_message exported
     as the intended gauge. The store keys cells by (name, labels) and
     never retypes an existing cell. *)
  Otel_metric_store.set_gauge
    (Keeper_metrics.to_string PromptSegmentBytes)
    ~labels:[("keeper", meta.name); ("segment", "system_prompt")]
    (Float.of_int (String.length system_prompt));
  Otel_metric_store.set_gauge
    (Keeper_metrics.to_string PromptSegmentBytes)
    ~labels:[("keeper", meta.name); ("segment", "world_state")]
    (Float.of_int (String.length world_state));
  Otel_metric_store.set_gauge
    (Keeper_metrics.to_string PromptSegmentBytes)
    ~labels:[("keeper", meta.name); ("segment", "user_message")]
    (Float.of_int (String.length user_message));
  (* Instruction hash: emit a stable numeric fingerprint of the full prompt
     composition (system + user) so Grafana can detect when the instruction
     changes between turns without storing the prompt content itself.
     Uses first 8 hex chars of SHA-256 as an integer (32-bit). *)
  let prompt_hash =
    let combined = system_prompt ^ world_state ^ user_message in
    let hex =
      Agent_core_sha256.hex combined
    in
    Int32.to_float (Int32.of_string ("0x" ^ String.sub hex 0 8))
  in
  Otel_metric_store.set_gauge
    (Keeper_metrics.to_string KeeperTurnInstructionHash)
    ~labels:[("keeper", meta.name)]
    prompt_hash
;;

let build_prompt ~turn_decision ~origin_channel ~current_task
    ?active_goal_summaries ?workspace_memory ?workspace_memory_access ?wiki_contents
    ?shared_storage ?lane_updates ?scheduled_wake_prior_attempts ?work_event_retries ?recent_work ~observation () =
  let prepared = prepare_prompt ~turn_decision ~origin_channel ~current_task
    ?active_goal_summaries ?workspace_memory ?wiki_contents ?shared_storage
    ?lane_updates ?scheduled_wake_prior_attempts ?work_event_retries ~observation () in
  project_prompt prepared ?workspace_memory_access ?recent_work ()
;;
