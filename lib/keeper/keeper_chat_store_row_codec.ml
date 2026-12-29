open Keeper_chat_types
open Keeper_chat_projection

(* R3: producer-assigned message id.  [encode_line] is the sole writer, so
   minting here makes it impossible to persist a row without an id.  The
   process-monotonic counter disambiguates the user/tool/assistant rows of
   one turn (they share a timestamp); the microsecond timestamp orders ids
   across processes.  Minted ids are persisted, so reads are deterministic
   even though the mint itself is not. *)
let message_id_counter = Atomic.make 0

let mint_message_id ~ts =
  let n = Atomic.fetch_and_add message_id_counter 1 in
  Printf.sprintf "msg-%016.0f-%d" (ts *. 1_000_000.) n

let is_allowed_row_field = function
  | "id"
  | "role"
  | "content"
  | "ts"
  | "attachments"
  | "mentions"
  | "tool_call_id"
  | "execution_id"
  | "tool_call_name"
  | "surface"
  | "conversation_id"
  | "external_message_id"
  | "workspace_id"
  | "sender_workspace_id"
  | "slack_secondary_content"
  | "dashboard_sender"
  | "speaker_id"
  | "speaker_name"
  | "speaker_authority"
  | "audio"
  | "blocks"
  | "turn_ref"
  | "reply_capture"
  | "failure_kind"
  | "stream_lifecycle"
  | "approval_lifecycle"
  | "delivery_key"
  | "transcript_slot"
  | "disposition"
  | "passive_quote"
  | "source" -> true
  | _ -> false
;;

let rec validate_row_fields = function
  (* [encode_line] does not write the label-only [source] field, but older
     rows still carry it, so the strict reader must tolerate it: a retired
     label never restores a typed surface, but it must not delete the row
     either — [surface] reads as [None] and the row stays
     (test/test_surface_ref.ml, "source-only row does not restore surface").

     The retired row-level [kind] label is absent from this list on purpose,
     and unlike [source] it stays refused.  The row shape is closed with no
     compatibility or migration path: a row
     still carrying [kind] is unknown row metadata, not assistant speech, so
     it is dropped with [unknown chat row field "kind"] rather than read.
     test/test_keeper_chat_store.ml, "retired kind row dropped
     (kind-contract)" pins the drop. *)
  | [] -> Ok ()
  | (key, _) :: rest ->
    if is_allowed_row_field key
    then validate_row_fields rest
    else Error (Printf.sprintf "unknown chat row field %S" key)
;;

let reaction_to_json (reaction : reaction) : Yojson.Safe.t =
  `Assoc
    [ "kind", `String "reaction"
    ; "emoji", `String reaction.emoji
    ; "message_id", `String reaction.reacted_message_id
    ]
;;

let check_reaction (reaction : reaction) =
  if String.trim reaction.emoji = "" || String.trim reaction.reacted_message_id = ""
  then Error "a reaction row names an emoji and the message it was put on"
  else Ok ()
;;

let reaction_of_json (json : Yojson.Safe.t) : (reaction, string) result =
  let invalid = Error "disposition is not a valid reaction" in
  match json with
  | `Assoc fields ->
    (match
       ( List.sort String.compare (List.map fst fields)
       , List.assoc_opt "kind" fields
       , List.assoc_opt "emoji" fields
       , List.assoc_opt "message_id" fields )
     with
     | ( [ "emoji"; "kind"; "message_id" ]
       , Some (`String "reaction")
       , Some (`String emoji)
       , Some (`String reacted_message_id) ) ->
       let reaction = { emoji; reacted_message_id } in
       Result.map (fun () -> reaction) (check_reaction reaction)
     | _ -> invalid)
  | _ -> invalid
;;

let passive_quote_to_json (quote : passive_quote) : Yojson.Safe.t =
  `Assoc
    [ "through_row_id", `String quote.through_row_id
    ; "earlier_row_ids", `List (List.map (fun id -> `String id) quote.earlier_row_ids)
    ; "omitted_older", `Int quote.omitted_older
    ]
;;

let passive_quote_of_json (json : Yojson.Safe.t) : (passive_quote, string) result =
  let invalid = Error "passive_quote is not a valid quote of passive rows" in
  let row_id = function
    | `String id when String.trim id <> "" -> Some id
    | _ -> None
  in
  match json with
  | `Assoc fields ->
    (match
       ( List.sort String.compare (List.map fst fields)
       , List.assoc_opt "through_row_id" fields
       , List.assoc_opt "earlier_row_ids" fields
       , List.assoc_opt "omitted_older" fields )
     with
     | ( [ "earlier_row_ids"; "omitted_older"; "through_row_id" ]
       , Some through
       , Some (`List earlier)
       , Some (`Int omitted_older) )
       when omitted_older >= 0 ->
       let earlier_ids = List.filter_map row_id earlier in
       (match row_id through with
        | Some through_row_id
          when List.length earlier_ids = List.length earlier
               && List.length
                    (List.sort_uniq String.compare (through_row_id :: earlier_ids))
                  = 1 + List.length earlier_ids ->
          Ok { earlier_row_ids = earlier_ids; through_row_id; omitted_older }
        | Some _ | None -> invalid)
     | _ -> invalid)
  | _ -> invalid
;;

let check_passive_quote quote =
  Result.map
    (fun (_ : passive_quote) -> ())
    (passive_quote_of_json (passive_quote_to_json quote))
;;

(* Slack's message envelope can name a bot as well as a member. Keep the
   bot on that envelope, outside the location used for routing and equality.
   Readers interested only in Surface_ref still see the same destination. *)
let bot_field = "bot_id"

let message_surface_json ~slack_bot_id surface =
  let location = Surface_ref.to_json surface in
  match slack_bot_id, location with
  | None, _ -> location
  | Some id, `Assoc fields ->
    `Assoc ((bot_field, `String (Authz_types.Slack_bot_id.to_string id)) :: fields)
  | Some _, _ -> invalid_arg "Slack message location must be an object"
;;

let slack_bot_id_of_surface json =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    (match List.filter (fun (name, _) -> String.equal name bot_field) fields with
     | [] -> Ok None
     | [_, `String raw] ->
       let+ id = Result.map_error Authz_id.error_to_string (Authz_types.Slack_bot_id.of_string raw) in
       Some id
     | [_] | _ :: _ :: _ -> Error "invalid or duplicate Slack bot ID")
  | _ -> Error "message location must be an object"
;;

let check_slack_bot ~role ~surface ~speaker ~external_message_id = function
  | None -> Ok ()
  | Some _ ->
    let slack = match surface with
      | Some (Surface_ref.Slack _) -> true
      | Some (Dashboard _ | Discord _ | Webhook _ | Agent | Broadcast | Gate _) | None -> false in
    let identified = Option.exists (fun s -> not (String.equal (String.trim s) "")) in
    let member = Option.exists (fun s ->
      s.speaker_authority = External && identified s.speaker_id) speaker in
    if role = Some Role.User && slack && member && identified external_message_id then Ok ()
    else Error "Slack bot ID requires a Slack user message with an external sender"
;;

let encode_line ~(role : Role.t) ~content ~ts ?message_id ?attachments ?tool_call_id
    ?execution_id ?tool_call_name ?surface ?conversation_id ?external_message_id ?workspace_id
    ?sender_workspace_id ?slack_bot_id ?slack_secondary_content ?dashboard_sender ?speaker
    ?audio ?blocks ?mentions ?turn_ref ?reply_capture ?failure_kind
    ?stream_lifecycle ?approval_lifecycle ?provenance ?(disposition = Conversation)
    ?passive_quote ()
    : string =
  let surface_field =
    match surface with
    | None -> []
    | Some s -> [ ("surface", message_surface_json ~slack_bot_id s) ]
  in
  let message_id =
    match message_id with
    | Some value -> value
    | None -> mint_message_id ~ts
  in
  let base_fields = [
    ("id", `String message_id);
    ("role", `String (Role.to_label role));
    ("content", `String content);
    ("ts", `Float ts);
  ] in
  (* Only Keeper speech has a default rich-text projection. The diagnostic
     on a failed-request row is server-owned text; completed blocks supplied
     by the producer are retained independently of that failure. *)
  let blocks =
    match blocks, role with
    | Some _, _ -> blocks
    | None, Role.Assistant when String.trim content <> "" ->
      Some (Keeper_chat_blocks.parse_text_to_blocks content)
    | None, (Role.User | Role.Assistant | Role.System | Role.Tool | Role.Request_failure) -> None
  in
  (* Some [] records the writer's explicit no-mention decision. None is used
     only where this row has no mention metadata supplied by its writer. *)
  let mention_fields =
    match mentions with
    | None -> []
    | Some ids ->
        [ "mentions", Keeper_lane_mentions.ids_to_json ids ]
  in
  let attachment_fields =
    match attachments with
    | None | Some [] -> []
    | Some atts ->
        let att_json = List.map (fun (att : attachment) ->
          `Assoc ([
            ("id", `String att.id);
            ("type", `String (Attachment_store.media_kind_to_string att.att_type));
            ("name", `String att.name);
            ("size", `Int att.size);
            ("mime_type", `String att.mime_type);
            ("data", `String att.data);
          ]
          @ (match (att.width, att.height) with
             | Some width, Some height ->
               [ ("width", `Int width); ("height", `Int height) ]
             | _ -> []))
        ) atts in
        [("attachments", `List att_json)]
  in
  let all_fields =
    base_fields
    @ attachment_fields
    @ mention_fields
    @ Json_util.string_field_if_present "tool_call_id" tool_call_id
    @ Json_util.string_field_if_present "execution_id"
        (Option.map Ids.Execution_id.to_string execution_id)
    @ Json_util.string_field_if_present "tool_call_name" tool_call_name
    @ surface_field
    @ Json_util.string_field_if_present "conversation_id" conversation_id
    @ Json_util.string_field_if_present "external_message_id" external_message_id
    @ Json_util.string_field_if_present "workspace_id" workspace_id
    @ Json_util.string_field_if_present "sender_workspace_id" sender_workspace_id
    @ (match slack_secondary_content with
       | Some present -> [ "slack_secondary_content", `Bool present ]
       | None -> [])
    @ Json_util.string_field_if_present "dashboard_sender"
        (Option.map Authz_types.User_id.to_string dashboard_sender)
    @ speaker_fields speaker
    @ audio_fields audio
    @ blocks_fields blocks
    @ Json_util.string_field_if_present "turn_ref" (Option.map Ids.Turn_ref.to_string turn_ref)
    @ (match reply_capture with
       | None -> []
       | Some receipt -> [ ("reply_capture", Keeper_reply_capture.availability_to_json receipt) ])
    @ (match role, failure_kind with
       | Role.Request_failure, Some kind ->
         [ ("failure_kind", `String (Keeper_request_failure.Failure_kind.to_wire kind)) ]
       | (Role.User | Role.Assistant | Role.System | Role.Tool), _
       | Role.Request_failure, None -> [])
    @ stream_lifecycle_fields stream_lifecycle
    @ approval_lifecycle_fields approval_lifecycle
    @ (match disposition with
       | Conversation -> []
       | Passive_row -> [ ("disposition", `String "passive") ]
       | Fork_exchange -> [ ("disposition", `String "fork_exchange") ]
       | Reaction_row reaction -> [ ("disposition", reaction_to_json reaction) ])
    @ (match passive_quote with
       | None -> []
       | Some quote -> [ ("passive_quote", passive_quote_to_json quote) ])
    @ (match provenance with
       | None -> []
       | Some value ->
         Keeper_chat_delivery_identity.delivery_provenance_fields value)
  in
  Yojson.Safe.to_string (`Assoc all_fields)
