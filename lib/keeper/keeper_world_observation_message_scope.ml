(** See [keeper_world_observation_message_scope.mli] for the contract. *)

open Keeper_meta_contract
open Keeper_types_profile

let message_feed_targets (meta : keeper_meta) =
  Keeper_lane_mentions.effective_target_ids
    ~keeper_name:meta.name
    ~mention_targets:meta.mention_targets
  |> List.map Keeper_identity.Keeper_id.to_string
;;

(* Identities are minted once at the parse boundary by
   [Keeper_id.of_string]; the multi-form token-set expansion that used to
   live here moved inside it.  A keeper's self is the (≤2-element) id set
   minted from its name and agent name — they usually collapse to the
   same canonical id. *)
let self_ids (meta : keeper_meta) : Keeper_identity.Keeper_id.t list =
  List.filter_map
    Keeper_identity.Keeper_id.of_string
    [ meta.name ]
  |> List.sort_uniq Keeper_identity.Keeper_id.compare
;;

(* Single source of truth for "is this author one of us?". *)
let is_self_author ~self_ids (author : string) : bool =
  match Keeper_identity.Keeper_id.of_string author with
  | None -> false
  | Some author_id ->
    List.exists (Keeper_identity.Keeper_id.equal author_id) self_ids
;;

type pending_kind =
  | Mention
  | Scope

type pending_message =
  { message_id : string
  ; writers : Outside_text_writer.identity list
  ; sent_by : Keeper_identity.Keeper_id.t option
  ; speaker : string
  ; content : string
  ; kind : pending_kind
  ; skipped_before : int
  }

(* A keeper broadcast projected into this keeper's transcript. The layer has no
   watermark, but the row names [fleet_message_id]: a resumed session compares
   rows by their bytes, and two broadcasts with the same text are two rows. *)
type fleet_message =
  { fleet_message_id : string
  ; fleet_speaker : string
  ; fleet_content : string
  }

let kind_equal left right =
  match left, right with
  | Mention, Mention | Scope, Scope -> true
  | Mention, Scope | Scope, Mention -> false
;;

let pairs_of_kind kind messages =
  messages
  |> List.filter_map (fun message ->
    if kind_equal kind message.kind
    then Some (message.speaker, message.content)
    else None)
;;

let has_kind kind messages =
  List.exists (fun message -> kind_equal kind message.kind) messages
;;

(* Both tool variants have the same display role. A verified receipt
   carries a note in the header without parsing any transcript text. *)
type statement = Quoted | Before_approval

type assistant_line =
  | Own_line of statement
  | Operator_reply of Outside_text_writer.identity

type direct_line_role =
  | User of Outside_text_writer.identity list
  | Assistant of assistant_line
  | Previous_dashboard_user of Outside_text_writer.identity list
  | Previous_dashboard_assistant of statement
  | Tool_call
  | Delegation_receipt

let direct_line_role_to_label = function
  | User (_ : Outside_text_writer.identity list) -> "user"
  | Assistant (Own_line Quoted | Operator_reply _) -> "assistant"
  | Assistant (Own_line Before_approval) -> "assistant_before_approval"
  | Previous_dashboard_user _ -> "previous_dashboard_user"
  | Previous_dashboard_assistant Quoted -> "previous_dashboard_assistant"
  | Previous_dashboard_assistant Before_approval -> "previous_dashboard_assistant_before_approval"
  | Tool_call | Delegation_receipt -> "tool_call"

let statement (row : Keeper_chat_store.chat_message) =
  match row.surface with
  | Some (Surface_ref.Dashboard _) ->
      let waiting = Option.bind row.delivery_provenance
          Keeper_chat_delivery_identity.request_before_approval in
      if Option.is_some row.turn_ref && Option.is_some waiting then Before_approval else Quoted
  | Some (Slack _ | Discord _ | Agent | Broadcast | Webhook _ | Gate _) | None -> Quoted
;;

(* An operator's reply is an assistant row the Discord reply route writes: the
   Keeper's account posted it and the operator wrote it, so its writer is on
   its row as on a user line. The others are the Keeper's own replies and
   posts. *)
let assistant_line (m : Keeper_chat_store.chat_message) =
  match m.delivery_provenance with
  | Some { Keeper_chat_delivery_identity.delivery_key = Operator_reply (_ : Keeper_chat_delivery_identity.Request_id.t); transcript_slot = _ } ->
    Operator_reply (Keeper_surface_read.user_line_writer m)
  | Some
      { Keeper_chat_delivery_identity.delivery_key =
          ( Operation (_ : Keeper_chat_delivery_identity.Request_id.t)
          | Operation_checkpoint _ | Operation_native _
          | Workspace_message (_ : Keeper_chat_delivery_identity.Request_id.t)
          | Connector_message (_ : Keeper_chat_delivery_identity.Request_id.t)
          | Approval_lifecycle (_ : Keeper_chat_delivery_identity.Request_id.t)
          | Autonomous_turn _ )
      ; transcript_slot = _
      }
  | None -> Own_line (statement m)

type recent_direct_line = {
  role : direct_line_role;
  speaker_label : string option;
  content : string;
}

let speaker_display (m : Keeper_chat_store.chat_message) : string =
  let from_speaker =
    match m.speaker with
    | Some (s : Keeper_chat_store.speaker) -> s.speaker_name
    | None -> None
  in
  match from_speaker with
  | Some name when String.trim name <> "" -> name
  | _ ->
    (match m.surface with
     | Some surface when String.trim (Surface_ref.lane_label surface) <> "" ->
         Surface_ref.lane_label surface
     | _ -> "someone")
;;

(* A passive row is conversation the Keeper was not asked to answer: it is not
   a line the Keeper owes, and not part of its recent direct conversation. *)
let is_conversation_row (m : Keeper_chat_store.chat_message) : bool =
  match m.disposition with
  | Keeper_chat_store.Conversation -> true
  | Keeper_chat_store.Passive_row | Keeper_chat_store.Reaction_row _
  | Keeper_chat_store.Fork_exchange -> false
;;

let default_recent_direct_limit = 8

(* The speaker column of an operator's reply. The transcript intro in
   config/prompts/keeper.md says what the mark means. *)
let operator_reply_label = "operator"
let recent_direct_content_max_len = 600

let preview_text text =
  text
  |> Inference_utils.sanitize_text_utf8
  |> String.split_on_char '\n'
  |> List.map String.trim
  |> List.filter (fun line -> line <> "")
  |> String.concat " "
  |> short_preview ~max_len:recent_direct_content_max_len
;;

(* The admitted user input already has its own message. Only the exact
   Operation/Accepted_user slot is that input. Identical text in an older
   operation, unkeyed rows, and evidence from this operation still belong. *)
let operation_request_id :
    Keeper_chat_delivery_identity.delivery_key -> Keeper_chat_delivery_identity.Request_id.t option =
  function
  | Operation request_id -> Some request_id
  | Operation_checkpoint _
  | Operation_native _
  | Workspace_message _
  | Connector_message _
  | Approval_lifecycle _
  | Autonomous_turn _
  | Operator_reply _ -> None
;;

let is_current_user_input current_input (m : Keeper_chat_store.chat_message) =
  match current_input, m.delivery_provenance with
  | Some input, Some { Keeper_chat_delivery_identity.delivery_key; transcript_slot } ->
    (match operation_request_id delivery_key with
     | Some request_id ->
       Keeper_chat_delivery_identity.transcript_slot_equal transcript_slot Accepted_user
       && m.role = Keeper_chat_store.Role.User
       && Keeper_invocation_contract.direct_message_supplies_input
            input
            ~request_id
            ~content:m.content
     | None -> false)
  | None, _ | Some _, None -> false
;;

let recent_direct_line ?current_input (m : Keeper_chat_store.chat_message) =
  if not (is_conversation_row m)
     || is_current_user_input current_input m
     || (m.mentions <> []
         && Option.equal Surface_ref.equal m.surface (Some Surface_ref.Broadcast))
  then None
  else (
    let content = preview_text m.content in
    if content = "" then None
    else
      match m.role with
      | Keeper_chat_store.Role.User ->
        Some
          { role = User (Keeper_surface_read.user_line_writers m)
          ; speaker_label = Some (speaker_display m)
          ; content
          }
      | Keeper_chat_store.Role.Assistant ->
        (match m.audio with
         | Some _ -> None
         | None ->
           let role = assistant_line m in
           let speaker_label =
             match role with
             | Operator_reply _ -> Some operator_reply_label
             | Own_line _ -> None
           in
           Some { role = Assistant role; speaker_label; content })
      | Keeper_chat_store.Role.Tool ->
        (match m.tool_call_name with
         | None -> None
         | Some name ->
           let name = preview_text name in
           if name = "" then None
           else
             Some
               { role = Tool_call
               ; speaker_label = None
               ; content = name
               })
      | Keeper_chat_store.Role.System | Keeper_chat_store.Role.Request_failure -> None)
;;

module Executions = Map.Make (String)

(* The dashboard may also show connector conversations. Never carry their
   lookup handles into a direct prompt, even for the same Keeper. *)
let delegation_address (row : Keeper_chat_store.chat_message) =
  let in_dashboard = match row.surface with
    | Some (Surface_ref.Dashboard _) -> true
    | Some (Discord _ | Slack _ | Webhook _ | Agent | Broadcast | Gate _) | None -> false
  in
  if not in_dashboard || row.role <> Keeper_chat_store.Role.Tool
     || row.tool_call_name <> Some (Keeper_tool_name.to_string Keeper_delegate)
  then None
  else
    let open Option.Syntax in
    let* execution = row.execution_id in
    let* turn = row.turn_ref in
    Some (Ids.Execution_id.to_string execution, turn)
;;

module Sequence = Keeper_direct_tool_sequence

(* Both the in-memory view and the reverse store scan count the same
   lines. A sequence occupies its slot from the first call seen. Even
   when that was the final free slot, earlier calls can belong to it. *)
type selection = {
  left : int;
  pending : Sequence.t option;
  selected : (recent_direct_line * (string * Ids.Turn_ref.t) option) list;
}

let selection limit = { left = limit; pending = None; selected = [] }

let finish lines =
  match lines.pending with
  | None -> lines.selected
  | Some calls ->
      let line = { role = Tool_call; speaker_label = None; content = Sequence.content calls } in
      (line, None) :: lines.selected

(* An omitted or unreadable row still separates runs. *)
let separate lines =
  let selected = finish lines in
  if lines.left <= 0 then Private_jsonl_scan.Stop selected
  else Private_jsonl_scan.Continue { lines with selected; pending = None }
;;

let select lines ~row line =
  let open Private_jsonl_scan in
  match line with
  | None -> separate lines
  | Some (line : recent_direct_line) ->
      match Sequence.prepend ~max_bytes:recent_direct_content_max_len ~later:lines.pending
              ~name:line.content row with
      | Extended calls -> Continue { lines with pending = Some calls }
      | First _ | Separate when lines.left <= 0 -> Stop (finish lines)
      | First calls ->
          Continue { left = lines.left - 1; pending = Some calls; selected = finish lines }
      | Separate ->
          let selected = (line, delegation_address row) :: finish lines in
          if lines.left <= 1 then Stop selected
          else Continue { left = lines.left - 1; pending = None; selected }
;;

let recent_direct_conversation_of_messages
      ?current_input
      ?(limit = default_recent_direct_limit)
      messages
  =
  let rec take lines = function
    | [] -> finish lines
    | row :: older ->
        match select lines ~row (recent_direct_line ?current_input row) with
        | Stop selected -> selected
        | Continue next -> take next older
  in
  if limit <= 0 then [] else List.map fst (take (selection limit) (List.rev messages))
;;

(* Resolve one batch after the session boundary and transcript selection.
   Request ids and tool names can repeat. Even a second damaged ledger row
   with the same execution id invalidates the join. *)
let with_delegation_receipts ~config ~keeper_name ~conversation selected =
  let module History = Keeper_delegation_history in
  let execution_ids =
    List.fold_left (fun ids (_, address) ->
        match address with
        | None -> ids
        | Some (id, _) -> Executions.update id (fun seen -> Some (Option.is_none seen)) ids)
      Executions.empty selected
    |> Executions.bindings
    |> List.filter_map (fun (id, unique) -> if unique then Some id else None)
  in
  let reference row =
    let open Option.Syntax in
    let* keeper_turn_id = match Safe_ops.json_member_opt "keeper_turn_id" row with
      | Some (`Int n) -> Some n | _ -> None in
    let* turn = Keeper_tool_call_log_context.turn_ref_of_ids
        ~trace_id:(Safe_ops.json_string_opt "trace_id" row) ~keeper_turn_id:(Some keeper_turn_id) in
    match History.of_row row with
    | No_receipt -> None
    | Receipt _ as receipt -> Some (turn, receipt)
  in
  let collect found row =
    match Safe_ops.json_string_opt "execution_id" row with
    | None -> Error "no execution identity on selected tool call"
    | Some id ->
      Ok (Executions.update id (function None -> Some (reference row) | Some _ -> Some None) found)
  in
  let resolve found (line, address) =
    let open Option.Syntax in
    let selected =
      let* id, turn = address in
      match Executions.find_opt id found with
      | Some (Some (observed, _) as pair) when Ids.Turn_ref.equal observed turn -> pair
      | None | Some None | Some (Some _) -> None
    in
    line, selected
  in
  let attach notices ((line : recent_direct_line), selected) =
    let receipt = Option.bind selected (fun (turn, receipt) ->
      History.to_json (History.with_notice notices ~turn receipt)) in
    match receipt with
    | None -> line
    | Some receipt ->
      let identity = `Assoc
          [ "delegation_receipt", receipt
          ; "status_tool", `String (Keeper_tool_name.to_string Keeper_delegate_status) ] in
      { line with role = Delegation_receipt
                ; content = line.content ^ " " ^ Yojson.Safe.to_string identity }
  in
  match execution_ids with
  | [] -> List.map fst selected
  | _ :: _ ->
    let store = Dated_jsonl.open_store
        (Dated_jsonl.Store.at (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Tool_calls) in
    match Keeper_tool_call_index.fold_by_execution_ids ~store ~keeper_name ~execution_ids
            ~init:Executions.empty ~f:collect with
    | Ok found ->
      let resolved = List.map (resolve found) selected in
      let notices = History.read_notices ~config ~keeper_name ~conversation
          (List.filter_map snd resolved) in
      List.map (attach notices) resolved
    | Error detail ->
      Log.Keeper.warn ~keeper_name "recent conversation: delegation receipts unavailable: %s" detail;
      List.map fst selected
;;

module Previous = Keeper_previous_dashboard_exchange

let earlier_lines previous =
  match Previous.missing previous with
  | None -> []
  | Some (question, answer, shown) ->
      (* Both quotes pass the same visibility checks, even if one of them
         is already in the preview. An approval pause is still only what
         the Keeper said, never evidence of a tool result. *)
      match recent_direct_line question, recent_direct_line answer with
      | Some first, Some second ->
          let writers = Keeper_surface_read.user_line_writers question in
          let question = { first with role = Previous_dashboard_user writers } in
          if shown then [question]
          else [question; { second with role = Previous_dashboard_assistant (statement answer) }]
      | None, _ | Some _, None -> []
;;

let collect_recent_direct_conversation
      ?current_input
      ?(limit = default_recent_direct_limit)
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ()
  =
  (* Only a row of this conversation that is a direct line counts towards the
     limit. A burst of addressed copies or passive rows must not displace the
     last exchange. *)
  let supplied row = is_conversation_row row && is_current_user_input current_input row in
  let gap conversation (lines, previous) ~at =
    if at < Keeper_session_record.chat_start conversation
    then Private_jsonl_scan.Stop (finish lines, previous)
    else
      match separate lines with
      | Continue rest -> Private_jsonl_scan.Continue (rest, Previous.interrupted)
      | Stop selected -> Private_jsonl_scan.Stop (selected, Previous.interrupted)
  in
  let take conversation (lines, previous) ~at (row : Keeper_chat_store.chat_message) =
    if limit <= 0 || at < Keeper_session_record.chat_start conversation
    then Private_jsonl_scan.Stop (finish lines, previous)
    else
      let held = Keeper_session_record.holds_row conversation ~turn:row.turn_ref ~chat_at:(Some at) in
      let previous =
        if held && Option.is_some current_input then
          Previous.read previous ~supplied ~shown:(lines.left > 0) row
        else previous
      in
      (* Once the regular preview is full, skip rendering further rows.
         Only an identified dashboard input can extend the read. *)
      let step =
        if lines.left = 0 && Option.is_none lines.pending then Private_jsonl_scan.Stop lines.selected
        else select lines ~row (if held then recent_direct_line ?current_input row else None)
      in
      match step with
      | Continue next -> Private_jsonl_scan.Continue (next, previous)
      | Stop selected when Previous.seeking previous ->
          Private_jsonl_scan.Continue ({ left = 0; pending = None; selected }, previous)
      | Stop selected -> Private_jsonl_scan.Stop (selected, previous)
  in
  match
    Keeper_session_record.conversation ~trace_id:meta.runtime.trace_id
      (Keeper_session_record.place ~base_path:config.base_path ~keeper_name:meta.name)
  with
  | Error detail ->
    Log.Keeper.warn ~keeper_name:meta.name "the turn goes on without the recent chat: %s" detail;
    []
  | Ok conversation ->
    (match Keeper_chat_store.open_transcript ~base_dir:config.base_path ~keeper_name:meta.name with
     | Ok None -> []
     | Ok (Some transcript) ->
       let receipts = with_delegation_receipts ~config ~keeper_name:meta.name ~conversation in
       let project lines previous = earlier_lines previous @ receipts lines in
       let init = selection limit, Previous.start in
       (match Keeper_chat_store.fold_back ~on_unreadable:(gap conversation)
                transcript ~init ~f:(take conversation) with
        | Ok (Reached_end (lines, previous)) -> project (finish lines) previous
        | Ok (Stopped (lines, previous)) -> project lines previous
        (* The dropped read is reported, and the turn goes on without the lines. *)
        | Error (_ : string) -> [])
     | Error (_ : string) -> [])
;;

(* A user line's writer is on its row. The Keeper's own lines and tool names
   add none here: what this conversation wrote holds only writers the record
   has, and no line of an earlier one is among them
   ({!collect_recent_direct_conversation}). *)
let writers lines =
  List.concat_map
    (fun (line : recent_direct_line) ->
      match line.role with
      | User writers | Previous_dashboard_user writers ->
        Outside_text_laws.entry_writers (Outside_text_laws.Embedded writers)
      | Assistant (Operator_reply writer) ->
        Outside_text_laws.entry_writers (Outside_text_laws.Embedded [ writer ])
      | Assistant (Own_line _) | Previous_dashboard_assistant _ | Tool_call | Delegation_receipt -> [])
    lines
;;

let render_recent_direct_conversation_context
      (lines : recent_direct_line list)
  : string
  =
  match lines with
  | [] -> ""
  | _ ->
    let render_line line =
      let speaker =
        match line.speaker_label with
        | None -> ""
        | Some value -> Printf.sprintf "/%s" value
      in
      Printf.sprintf "- %s%s: %s"
        (direct_line_role_to_label line.role) speaker line.content
    in
    (* The header prose is the [world.transcript.*] slots of config/prompts/keeper.md; a
       slot that does not render is logged and the block degrades to the bare
       rows — the transcript is the data, the framing is the template's
       (#32848 fallback contract). *)
    let header_lines =
      let render key =
        match Prompt_registry.render_prompt_template key [] with
        | Ok text -> Some text
        | Error detail ->
          Log.Misc.error
            "keeper world transcript prompt %s did not render, falling back to the bare \
             transcript rows: %s"
            key
            detail;
          None
      in
      match
        ( render Prompt_names.keeper_world_transcript_header
        , render Prompt_names.keeper_world_transcript_intro )
      with
      | Some header, Some intro ->
        let note =
          if List.exists (fun line -> line.role = Delegation_receipt) lines then
            Option.to_list (render Prompt_names.keeper_world_delegation_receipt_note)
          else []
        in
        header :: intro :: note
      | _ -> []
    in
    String.concat "\n" (header_lines @ List.map render_line lines)
;;

(* The scope lane: an unmentioned line addressed to this Keeper that it owes
   an answer. Direct operator lines are. An operator broadcast is standing
   fleet context until it mentions this Keeper. An agent session's
   masc_keeper_msg / delegate is a direct line as well. A direct
   Keeper-to-Keeper message ([Surface_ref.Agent], written for
   masc_keeper_msg / delegate) is too: it was sent to this Keeper, and the
   watermarked lane is what re-raises it if its turn never answered. Another Keeper's broadcast is standing context
   for the fleet layer, and connector chatter is ignored. *)
let is_scope_line (m : Keeper_chat_store.chat_message) : bool =
  match m.speaker with
  | Some (s : Keeper_chat_store.speaker) ->
    (match s.speaker_authority with
     | Keeper_chat_store.Owner | Keeper_chat_store.Agent_session ->
       not (Option.equal Surface_ref.equal m.surface (Some Surface_ref.Broadcast))
     | Keeper_chat_store.External -> false
     | Keeper_chat_store.Keeper ->
       (match m.surface with
        | Some Surface_ref.Agent -> true
        | Some
            ( Surface_ref.Broadcast
            | Surface_ref.Dashboard _
            | Surface_ref.Discord _
            | Surface_ref.Slack _
            | Surface_ref.Webhook _
            | Surface_ref.Gate _ )
        | None -> false))
  | None -> false
;;

(* A line sent to this Keeper and nobody else, by somebody who may write to it.
   For a person's Keeper that is its owner or a Keeper of theirs, also where the
   line names the Keeper and is a [Mention]. A broadcast that names the Keeper
   is delivered to it under [Workspace_message]. *)
let sent_to_this_keeper_alone (m : Keeper_chat_store.chat_message) =
  is_scope_line m
  &&
  match m.delivery_provenance with
  | Some
      { Keeper_chat_delivery_identity.delivery_key =
          Workspace_message (_ : Keeper_chat_delivery_identity.Request_id.t)
      ; transcript_slot = _
      } -> false
  | Some
      { Keeper_chat_delivery_identity.delivery_key =
          ( Operation (_ : Keeper_chat_delivery_identity.Request_id.t)
          | Operation_checkpoint _ | Operation_native _
          | Connector_message (_ : Keeper_chat_delivery_identity.Request_id.t)
          | Operator_reply (_ : Keeper_chat_delivery_identity.Request_id.t)
          | Approval_lifecycle (_ : Keeper_chat_delivery_identity.Request_id.t)
          | Autonomous_turn _ )
      ; transcript_slot = _
      }
  | None -> true
;;

(* Which reactive lane a row belongs to, or [None] when it is addressed to
   nobody here. Both the reactive lanes and the fleet layer read this one
   function — the lanes on [Some], the fleet layer on [None] — so a row cannot
   reach both. Splitting the classification would leave disjointness as a
   property of two expressions staying complements, which nothing checks. *)
let lane_of ~target_ids (m : Keeper_chat_store.chat_message) : pending_kind option =
  if not (is_conversation_row m)
  then None
  else if Keeper_lane_mentions.ids_match ~target_ids m.mentions
  then Some Mention
  else if is_scope_line m
  then Some Scope
  else None
;;

(* ── The look back ─────────────────────────────────────────────────────
   A wake asks two things of the transcript: which lines it still owes an
   answer, and what the newest fleet rows are. *)

module Turn_refs = Set.Make (String)

module Delivery_keys = Set.Make (struct
    type t = Keeper_chat_delivery_identity.delivery_key

    let compare = Keeper_chat_delivery_identity.delivery_key_compare
  end)

(* An utterance answers a delivery only when it actually spoke. Checkpoint and
   defer boundaries persist an empty-content assistant row as the carrier for
   the typed status block, and a reasoning-only reply leaves no text either;
   counting those rows as answers dropped the user message they followed
   without it ever reaching a turn (2026-09-10 drain investigation). An audio
   reply speaks without text, and a media-only reply (empty content carrying
   Image/Attach/Voice blocks) is a delivered answer — the stream handler
   completes those as Delivered, so excluding them would park their delivery
   pending forever. [Status] blocks are the carrier itself, and [Thinking] /
   [Trace] blocks are observability, not user-facing answer content. *)
let block_is_answer_content = function
  | Keeper_chat_blocks.Status _ | Keeper_chat_blocks.Thinking _ | Keeper_chat_blocks.Trace _ ->
    false
  | Keeper_chat_blocks.Text _ | Keeper_chat_blocks.Heading _
  | Keeper_chat_blocks.Unordered_list _ | Keeper_chat_blocks.Callout _
  | Keeper_chat_blocks.Table _ | Keeper_chat_blocks.Code _
  | Keeper_chat_blocks.Mermaid _ | Keeper_chat_blocks.Chart _ | Keeper_chat_blocks.Svg _
  | Keeper_chat_blocks.Voice _ | Keeper_chat_blocks.Attach _
  | Keeper_chat_blocks.Image _ | Keeper_chat_blocks.Link _ ->
    true
;;

let utterance_spoke (message : Keeper_chat_store.chat_message) =
  String.trim message.content <> ""
  || Option.is_some message.audio
  || Option.fold ~none:false ~some:(List.exists block_is_answer_content) message.blocks
;;

(* The lines owed an answer, oldest first, and what the rows after them
   answered. A line is written before its answer, so going back the answer
   comes first. *)
type owed =
  { answered_turns : Turn_refs.t
  ; answered_deliveries : Delivery_keys.t
  ; lines : (Keeper_chat_store.chat_message * pending_message) list
  }

let nothing_owed =
  { answered_turns = Turn_refs.empty; answered_deliveries = Delivery_keys.empty; lines = [] }
;;

let turn_of (row : Keeper_chat_store.chat_message) =
  Option.map Ids.Turn_ref.to_string row.turn_ref
;;

(* A request can answer in more than one run. What the Keeper said before a run
   stopped for an approval has the key of that run, and it answers the line the
   request came from. *)
let answered_delivery (key : Keeper_chat_delivery_identity.delivery_key) =
  match key with
  | Operation_checkpoint { operation_id; checkpoint = _ }
  | Operation_native { operation_id; continuation_id = _ } ->
    Keeper_chat_delivery_identity.Operation operation_id
  | Operation _ | Workspace_message _ | Connector_message _ | Approval_lifecycle _
  | Autonomous_turn _ | Operator_reply _ -> key
;;

let delivery_of (row : Keeper_chat_store.chat_message) =
  Option.map
    (fun (provenance : Keeper_chat_delivery_identity.delivery_provenance) ->
      answered_delivery provenance.delivery_key)
    row.delivery_provenance
;;

let was_answered owed row =
  let among mem set = Option.fold ~none:false ~some:(fun key -> mem key set) in
  among Turn_refs.mem owed.answered_turns (turn_of row)
  || among Delivery_keys.mem owed.answered_deliveries (delivery_of row)
;;

let add_answer owed row =
  let with_key add set = Option.fold ~none:set ~some:(fun key -> add key set) in
  { owed with
    answered_turns = with_key Turn_refs.add owed.answered_turns (turn_of row)
  ; answered_deliveries = with_key Delivery_keys.add owed.answered_deliveries (delivery_of row)
  }
;;

let owed_with_earlier ~target_ids owed (row : Keeper_chat_store.chat_message) =
  match row.role with
  | Keeper_chat_store.Role.Assistant ->
    if utterance_spoke row then add_answer owed row else owed
  | Keeper_chat_store.Role.User ->
    (match lane_of ~target_ids row with
     | Some kind when not (was_answered owed row) ->
       let message =
         { message_id = row.id
         ; writers = Keeper_surface_read.user_line_writers row
         ; sent_by = Keeper_surface_read.sending_keeper row
         ; speaker = speaker_display row
         ; content = row.content
         ; kind
         ; skipped_before = 0
         }
       in
       { owed with lines = (row, message) :: owed.lines }
     | Some (Mention | Scope) | None -> owed)
  | Keeper_chat_store.Role.Tool | Keeper_chat_store.Role.System
  | Keeper_chat_store.Role.Request_failure -> owed
;;

(* A row that names nobody is in a lane or in none whoever reads it, so the
   fleet layer asks [lane_of] with no target, and a change of this Keeper's
   aliases never turns a message addressed to somebody else into standing fleet
   context. *)
let fleet_row (row : Keeper_chat_store.chat_message) =
  let on_a_fleet_surface =
    match row.surface with
    | Some (Surface_ref.Agent | Surface_ref.Broadcast) -> true
    | Some
        ( Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Slack _
        | Surface_ref.Webhook _ | Surface_ref.Gate _ )
    | None -> false
  in
  if row.role = Keeper_chat_store.Role.User
     && on_a_fleet_surface
     && row.mentions = []
     && Option.is_none (lane_of ~target_ids:[] row)
  then
    Some
      { fleet_message_id = row.id
      ; fleet_speaker = speaker_display row
      ; fleet_content = row.content
      }
  else None
;;

type look =
  { owed : owed
  ; acknowledged : bool  (** The acknowledged row was reached; no line before it is owed. *)
  ; fleet : fleet_message list  (** Oldest first. *)
  ; fleet_wanted : int
  }

(* One row further back. A question is open while its answer may still be in
   this row or before it, down to the place an earlier look answered it from.
   The look ends where neither is. *)
let look_further ?ack_id ~target_ids ~lines_from ~fleet_from look ~at
      (row : Keeper_chat_store.chat_message) =
  let lines_open = at >= lines_from && not look.acknowledged in
  let acknowledged =
    look.acknowledged || (lines_open && Option.equal String.equal ack_id (Some row.id))
  in
  let lines_open = lines_open && not acknowledged in
  let fleet_open = at >= fleet_from && look.fleet_wanted > 0 in
  let look = { look with acknowledged } in
  if not (lines_open || fleet_open)
  then Private_jsonl_scan.Stop look
  else (
    match row.disposition with
    (* The transcript owns both rows of a fork exchange, a half-written one
       included. They ask nothing of the parent, answer none of its lines and
       are no news of the fleet. *)
    | Keeper_chat_store.Fork_exchange -> Private_jsonl_scan.Continue look
    | Keeper_chat_store.Conversation | Keeper_chat_store.Passive_row
    | Keeper_chat_store.Reaction_row _ ->
      let owed = if lines_open then owed_with_earlier ~target_ids look.owed row else look.owed in
      let fleet, fleet_wanted =
        match if fleet_open then fleet_row row else None with
        | None -> look.fleet, look.fleet_wanted
        | Some message -> message :: look.fleet, look.fleet_wanted - 1
      in
      Private_jsonl_scan.Continue { look with owed; fleet; fleet_wanted })
;;

let looked_at_nothing ~fleet_limit =
  { owed = nothing_owed; acknowledged = false; fleet = []; fleet_wanted = fleet_limit }
;;

(* Over rows a caller holds, in file order. *)
let look_over ?ack_id ~targets ~fleet_limit messages =
  let target_ids = Keeper_lane_mentions.target_ids_of targets in
  let rec back look = function
    | [] -> look
    | row :: earlier ->
      (match look_further ?ack_id ~target_ids ~lines_from:0 ~fleet_from:0 look ~at:0 row with
       | Private_jsonl_scan.Continue look -> back look earlier
       | Private_jsonl_scan.Stop look -> look)
  in
  back (looked_at_nothing ~fleet_limit) (List.rev messages)
;;

(* A waiting line can be older than the running conversation: a clear leaves it
   owed, and the record it began has forgotten who wrote it. *)
let pending_writers messages =
  Outside_text_laws.entry_writers
    (Outside_text_laws.Embedded (List.concat_map (fun message -> message.writers) messages))
;;

let pending_messages_of_messages ?ack_id ~targets messages =
  List.map snd (look_over ?ack_id ~targets ~fleet_limit:0 messages).owed.lines
;;

let fleet_messages_of_messages ~limit messages =
  (look_over ~targets:[] ~fleet_limit:limit messages).fleet
;;

(* What a look found of the rows up to [transcript.rows_end]. Rows are only
   added after them, so it stays what those rows say, but for the lines that a
   later row answers. The next look starts from it: a Keeper that has
   acknowledged nothing would otherwise read its whole transcript on each wake,
   and on 2026-12-23 the ten newest fleet rows of the six largest reached 9 to
   13 MB back. *)
type found =
  { transcript : Keeper_chat_store.transcript
  ; ack_id : string option
  ; target_ids : Keeper_identity.Keeper_id.t list
  ; lines : (Keeper_chat_store.chat_message * pending_message) list
      (** Owed after the row [ack_id] names. Oldest first. *)
  ; fleet_limit : int
  ; fleet : fleet_message list  (** Oldest first. *)
  }

(* The lines behind the last one with this id. *)
let rec behind id = function
  | [] -> None
  | ((row : Keeper_chat_store.chat_message), _) :: later ->
    (match behind id later with
     | Some _ as lines -> lines
     | None -> if String.equal row.id id then Some later else None)
;;

(* The lines [found] has for a look that asks after [ack_id]. A wake
   acknowledges the last line it was shown, so the row is the one asked after
   then, or one of the lines. *)
let lines_after found ~ack_id ~target_ids =
  if not (List.equal Keeper_identity.Keeper_id.equal found.target_ids target_ids)
  then None
  else if Option.equal String.equal found.ack_id ack_id
  then Some found.lines
  else Option.bind ack_id (fun id -> behind id found.lines)
;;

module Paths = Map.Make (String)

let remembered : found Paths.t Atomic.t = Atomic.make Paths.empty

let rec update_remembered change =
  let before = Atomic.get remembered in
  if not (Atomic.compare_and_set remembered before (change before)) then update_remembered change
;;

let remember found = update_remembered (Paths.add found.transcript.path found)
let forget path = update_remembered (Paths.remove path)

let look_back ?ack_id ~targets ~fleet_limit ~base_dir ~keeper_name () =
  let open Result.Syntax in
  let* transcript = Keeper_chat_store.open_transcript ~base_dir ~keeper_name in
  match transcript with
  | None -> Ok None
  | Some transcript ->
    let target_ids = Keeper_lane_mentions.target_ids_of targets in
    let earlier =
      match Paths.find_opt transcript.path (Atomic.get remembered) with
      | Some found when Keeper_chat_store.continues transcript ~earlier:found.transcript ->
        Some found
      | Some _ | None -> None
    in
    let earlier_lines = Option.bind earlier (lines_after ~ack_id ~target_ids) in
    let earlier_fleet =
      Option.bind earlier (fun found ->
        if fleet_limit <= found.fleet_limit then Some found.fleet else None)
    in
    let looked_through =
      Option.fold ~none:0 ~some:(fun found -> found.transcript.rows_end) earlier
    in
    let after known = if Option.is_some known then looked_through else 0 in
    let lines_from = after earlier_lines and fleet_from = after earlier_fleet in
    let+ look =
      Keeper_chat_store.fold_back transcript
        ~from:(Int.min lines_from fleet_from)
        ~init:(looked_at_nothing ~fleet_limit)
        ~f:(look_further ?ack_id ~target_ids ~lines_from ~fleet_from)
    in
    let look : look =
      match look with
      | Private_jsonl_scan.Reached_end look | Private_jsonl_scan.Stopped look -> look
    in
    let still_owed =
      if look.acknowledged
      then []
      else
        Option.value ~default:[] earlier_lines
        |> List.filter (fun (row, _) -> not (was_answered look.owed row))
    in
    let fleet = Option.value ~default:[] earlier_fleet @ look.fleet in
    Some
      { transcript
      ; ack_id
      ; target_ids
      ; lines = still_owed @ look.owed.lines
      ; fleet_limit
      ; fleet = List.drop (Int.max 0 (List.length fleet - fleet_limit)) fleet
      }
;;

let owes ~base_dir ~(meta : keeper_meta) ~message_id =
  look_back
    ?ack_id:meta.runtime.message_scope_ack_id
    ~targets:(message_feed_targets meta)
    ~fleet_limit:0
    ~base_dir
    ~keeper_name:meta.name
    ()
  |> Result.map (fun found ->
    Option.fold ~none:[] ~some:(fun found -> found.lines) found
    |> List.exists (fun (_, message) -> String.equal message.message_id message_id))
;;

(* Nobody else's message opens a turn on a person's Runtime
   ([Keeper_person_wake]), so mentions gather until the Keeper runs for another
   reason, and their writers would decide how much that turn reads. They come
   in as standing context, like the fleet layer and with its limit: the newest,
   one preview line each. A row moves the cursor past the ones left out before
   it, so it carries their number. What the owner sent stays whole. *)
let others_as_context ~limit rows =
  let is_others (m, (_ : pending_message)) = not (sent_to_this_keeper_alone m) in
  let shown_from = List.length (List.filter is_others rows) - limit in
  let _, _, kept =
    List.fold_left
      (fun (others, skipped, kept) ((_, message) as row) ->
        if not (is_others row)
        then others, 0, { message with skipped_before = skipped } :: kept
        else if others >= shown_from
        then
          ( others + 1
          , 0
          , { message with content = preview_text message.content; skipped_before = skipped }
            :: kept )
        else others + 1, skipped + 1, kept)
      (0, 0, [])
      rows
  in
  List.rev kept
;;

let collect_message_scope_and_fleet
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(fleet_limit : int)
  : pending_message list * fleet_message list
  =
  let pending, fleet =
    match
      look_back
        ?ack_id:meta.runtime.message_scope_ack_id
        ~targets:(message_feed_targets meta)
        ~fleet_limit
        ~base_dir:config.base_path
        ~keeper_name:meta.name
        ()
    with
    | Ok None -> [], []
    | Ok (Some found) ->
      remember found;
      found.lines, found.fleet
    (* The dropped read is reported, and the wake goes on with what else it
       sees. Nothing was acknowledged, so the next one reads the lines. *)
    | Error (_ : string) -> [], []
  in
  if Keeper_person_wake.owned_by_a_person ~keeper_name:meta.name
  then
    ( others_as_context ~limit:fleet_limit pending
    , List.map
        (fun message -> { message with fleet_content = preview_text message.fleet_content })
        fleet )
  else List.map snd pending, fleet
;;
