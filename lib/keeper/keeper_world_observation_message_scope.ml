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

(* The direct-line role is a closed sum, not a string label.
   The projection has exactly three shapes (a tool row is shown as its call
   name); [to_label] is the single place the display vocabulary lives, so the
   renderer never re-derives semantics from a free string. *)
type assistant_line =
  | Own_line
  | Fusion_conclusion
  | Operator_reply of Outside_text_writer.identity

type direct_line_role =
  | User of Outside_text_writer.identity
  | Assistant of assistant_line
  | Tool_call

let direct_line_role_to_label = function
  | User (_ : Outside_text_writer.identity) -> "user"
  | Assistant (Own_line | Fusion_conclusion | Operator_reply _) -> "assistant"
  | Tool_call -> "tool_call"

(* A Fusion run's judgement is an assistant row the host writes into the
   Keeper's lane (Fusion_sink). An operator's reply is one the Discord reply
   route writes: the Keeper's account posted it and the operator wrote it, so
   its writer is on its row as on a user line. The others are the Keeper's own
   replies and posts. *)
let assistant_line (m : Keeper_chat_store.chat_message) =
  match m.delivery_provenance with
  | Some { Keeper_chat_delivery_identity.delivery_key = Fusion_run (_ : Keeper_chat_delivery_identity.Request_id.t); transcript_slot = _ } ->
    Fusion_conclusion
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
  | None -> Own_line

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
  | Fusion_run _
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

let recent_direct_conversation_of_messages
      ?current_input
      ?(limit = default_recent_direct_limit)
      (messages : Keeper_chat_store.chat_message list)
  : recent_direct_line list
  =
  messages
  |> List.filter (fun (m : Keeper_chat_store.chat_message) ->
    is_conversation_row m
    && not (is_current_user_input current_input m)
    && not (m.mentions <> []
            && Option.equal Surface_ref.equal m.surface (Some Surface_ref.Broadcast)))
  |> List.filter_map (fun (m : Keeper_chat_store.chat_message) ->
    let content = preview_text m.content in
    if content = "" then None
    else
      match m.role with
      | Keeper_chat_store.Role.User ->
        Some
          { role = User (Keeper_surface_read.user_line_writer m)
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
             | Own_line | Fusion_conclusion -> None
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
  |> List_util.take_last limit
;;

let collect_recent_direct_conversation
      ?current_input
      ?limit
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ()
  : recent_direct_line list
  =
  (* Select direct conversation before the limit. A burst of addressed copies
     or passive rows must not displace the last exchange. *)
  Keeper_chat_store.load_all ~base_dir:config.base_path ~keeper_name:meta.name
  |> recent_direct_conversation_of_messages ?current_input ?limit
;;

(* A user line's writer is on its row. A Fusion judgement keeps no record of
   what the deliberation read. The Keeper's own lines and tool names add
   none here: text this session wrote after its record started holds only
   writers the record has, and a line from before a history clear is the road
   RFC a-turn-that-read-others-text-asks-before-acting-outward §7 item 8
   holds back. *)
let writers lines =
  List.concat_map
    (fun (line : recent_direct_line) ->
      match line.role with
      | User writer -> Outside_text_laws.entry_writers (Outside_text_laws.Embedded [ writer ])
      | Assistant Fusion_conclusion -> Outside_text_laws.entry_writers (Outside_text_laws.Carried_row None)
      | Assistant (Operator_reply writer) ->
        Outside_text_laws.entry_writers (Outside_text_laws.Embedded [ writer ])
      | Assistant Own_line | Tool_call -> [])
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
      | Some header, Some intro -> [ header; intro ]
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
          | Fusion_run (_ : Keeper_chat_delivery_identity.Request_id.t)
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

let pending_rows_of_index
      ?ack_id
      ~(targets : string list)
      (index : Keeper_chat_observation_index.t)
  : (Keeper_chat_store.chat_message * pending_message) list
  =
  let target_ids = Keeper_lane_mentions.target_ids_of targets in
  Keeper_chat_observation_index.pending_users ?ack_id index
  |> List.filter_map (fun (m : Keeper_chat_store.chat_message) ->
    lane_of ~target_ids m
    |> Option.map (fun kind ->
      ( m
      , { message_id = m.id
        ; speaker = speaker_display m
        ; content = m.content
        ; kind
        ; skipped_before = 0
        } )))
;;

let pending_messages_of_index ?ack_id ~targets index =
  List.map snd (pending_rows_of_index ?ack_id ~targets index)
;;

let pending_messages_of_messages ?ack_id ~targets messages =
  pending_messages_of_index ?ack_id ~targets
    (Keeper_chat_observation_index.of_messages messages)
;;

let fleet_messages_of_index ~limit ~targets index =
  let target_ids = Keeper_lane_mentions.target_ids_of targets in
  let rec take remaining acc = function
    | [] -> acc
    | _ when remaining <= 0 -> acc
    | (message : Keeper_chat_store.chat_message) :: rest ->
      (match lane_of ~target_ids message with
       | Some (Mention | Scope) -> take remaining acc rest
       | None ->
         take (remaining - 1)
           ({ fleet_message_id = message.id
            ; fleet_speaker = speaker_display message
            ; fleet_content = message.content
            }
            :: acc)
           rest)
  in
  (* Candidates are newest first; prepending selected rows restores append order.
     The current targets are applied before the limit, independent of ack. *)
  take limit [] (Keeper_chat_observation_index.fleet_candidates_rev index)
;;

let fleet_messages_of_messages ~limit ~targets messages =
  fleet_messages_of_index ~limit ~targets (Keeper_chat_observation_index.of_messages messages)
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
  let index =
    Keeper_chat_store.load_observation ~base_dir:config.base_path ~keeper_name:meta.name
  in
  let targets = message_feed_targets meta in
  let pending =
    pending_rows_of_index
      ?ack_id:meta.runtime.message_scope_ack_id
      ~targets
      index
  in
  let fleet = fleet_messages_of_index ~limit:fleet_limit ~targets index in
  if Keeper_person_wake.owned_by_a_person ~keeper_name:meta.name
  then
    ( others_as_context ~limit:fleet_limit pending
    , List.map
        (fun message -> { message with fleet_content = preview_text message.fleet_content })
        fleet )
  else List.map snd pending, fleet
;;
