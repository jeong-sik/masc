module B = Keeper_chat_blocks
module Chat = Keeper_chat_store
module Attention = Keeper_external_attention

(* Slack attention keeps a top-level message's absent thread_ts. The
   accepted chat row carries the reply destination, rooted at that ts. *)
let slack_root ~message_id = function
  | None -> message_id
  | Some _ as thread_ts -> thread_ts
;;

let context ~keeper ?message_id surface =
  let key service tenant channel root =
    let scope = match root with Some _ -> "thread" | None -> "conversation" in
    let arg = function None -> `Null | Some x -> `String x in
    let input = Yojson.Safe.to_string (`List [
      `String keeper; `String service; arg tenant; `String channel; `String scope; arg root ]) in
    let id = Agent_core_sha256.(to_hex (digest_string input)) in
    [ "context", `Assoc ["kind", `String scope; "id", `String id] ]
  in
  match surface with
  | Surface_ref.Slack { team_id; channel_id; thread_ts; _ } ->
    key "slack" team_id channel_id (slack_root ~message_id thread_ts)
  | Discord { guild_id; channel_id; thread_id; _ } ->
    key "discord" guild_id channel_id thread_id
  | Dashboard _ | Webhook _ | Agent | Broadcast | Gate _ -> []
;;

(* Render all text as text. Never hand control payloads, operator traces,
   HTML/SVG markup, signed CDN addresses or playback tokens to the renderer. *)
let reference url =
  Option.bind (B.redacted_http_url_opt url) (fun url ->
    let uri = Uri.of_string url in
    if Uri.query uri = [] && Uri.fragment uri = None then Some url else None)
;;

let public_block = function
  | (B.Chart _ | B.Table _ | B.Unordered_list _) as block ->
    Some (true, B.block_to_yojson block)
  | Callout { severity; html } ->
    Some (true, `Assoc (["t", `String "callout"; "text", `String html]
          @ Json_util.string_field_if_present "severity"
              (Option.map B.callout_severity_to_string severity)))
  | Text { html } -> Some (false, `Assoc ["t", `String "p"; "text", `String html])
  | Heading { html } -> Some (true, `Assoc ["t", `String "h4"; "text", `String html])
  | Code { source = Some text; cap; _ } ->
    Some (true, `Assoc (["t", `String "code"; "text", `String text]
                @ Json_util.string_field_if_present "label" cap))
  | Mermaid { source; _ } ->
    Some (true, `Assoc ["t", `String "code"; "text", `String source; "label", `String "mermaid"])
  | Link { title; url; _ } ->
    Option.map (fun url ->
      true, `Assoc ["t", `String "link"; "url", `String url; "label", `String title])
      (reference url)
  | Image { src; cap; _ } ->
    Option.map (fun url ->
      true, `Assoc (["t", `String "image"; "url", `String url]
        @ Json_util.string_field_if_present "label" cap)) (reference src)
  | Code { source = None; _ } | Voice _ | Attach _
  | Svg _ | Trace _ | Thinking _ | Status _ | Fusion _ -> None
;;

let document ~content blocks =
  let project body = List.filter_map public_block body in
  let from_content () = project (B.parse_text_to_blocks content) in
  let shown, explicit = match blocks with
    | Some (_ :: _ as body) -> project body, true
    | Some [] | None -> from_content (), false in
  if List.exists fst shown || (explicit && shown <> [] && shown <> from_content ())
  then [ "blocks", `List (List.map snd shown) ]
  else []
;;

(* An ID is usable only while the original file is still available to
   this Keeper with its recorded size and media type. *)
let media ~base_path ~keeper (row : Chat.chat_message) =
  let store = lazy (Attachment_store.create ~base_path) in
  (* Use the redacted name from the accepted message. A failed read never
     authorizes a download or discloses a path, reference or raw error. *)
  let entry ~id ~name ~mime_type ~size =
    if not (Result.is_ok (Attachment_store.parse_id id)) then None
    else
      let store = Lazy.force store in
      let unavailable status =
        Some (id, Error (`Assoc ["name", `String name; "status", `String status]))
      in
      let failed stage (error : Attachment_store.get_error) =
        let category =
          match error with
          | Invalid_id _ -> "invalid_id"
          | Integrity_mismatch _ -> "integrity_mismatch"
          | Corrupt_metadata _ -> "corrupt_metadata"
          | Read_failed _ -> "read_failed"
        in
        Log.Keeper.warn "activity attachment unavailable keeper=%s stage=%s cause=%s"
          keeper stage category;
        unavailable "read_failed"
      in
      match Attachment_store.can_keeper_read store ~keeper ~id_or_sha256:id with
      | Error error -> failed "access" error
      | Ok false -> unavailable "unavailable"
      | Ok true ->
        match Attachment_store.get_meta store ~id with
        | Error error -> failed "metadata" error
        | Ok (Some meta) when meta.bytes = size && String.equal meta.mime_type mime_type ->
          (* A zero-length range checks the blob without loading its bytes. *)
          (match Attachment_store.get_byte_range store ~id ~start:0 ~length:0 with
           | Error error -> failed "blob" error
           | Ok None -> unavailable "unavailable"
           | Ok (Some _) ->
             Some (id, Ok (`Assoc [
               "id", `String id; "name", `String name; "media_type", `String mime_type; "bytes", `Int size ])))
        | Ok (Some _ | None) -> unavailable "unavailable"
  in
  let uploaded = Option.value row.attachments ~default:[]
    |> List.filter_map (fun (att : Chat.attachment) ->
      entry ~id:att.id ~name:att.name ~mime_type:att.mime_type ~size:att.size) in
  let posted = Option.value row.blocks ~default:[]
    |> List.filter_map (function
      | B.Attach { name; mime_type = Some mime_type; size_bytes = Some size; src = Some src; _ } ->
        Option.bind (Attachment_store.id_of_reference src)
          (fun id -> entry ~id ~name ~mime_type ~size)
      | Attach _ | Text _ | Heading _ | Table _ | Chart _ | Image _ | Link _ | Voice _
      | Code _ | Mermaid _ | Unordered_list _ | Callout _ | Svg _ | Status _ | Trace _
      | Thinking _ | Fusion _ -> None) in
  let rec unique seen = function
    | [] -> []
    | (id, _) :: rest when List.mem id seen -> unique seen rest
    | (id, value) :: rest -> value :: unique (id :: seen) rest
  in
  let available, unavailable =
    List.partition_map (function Ok file -> Either.Left file | Error issue -> Either.Right issue)
      (unique [] (uploaded @ posted))
  in
  let field key = function [] -> [] | entries -> [ key, `List entries ] in
  field "media" available @ field "unavailable_media" unavailable
;;

let same_surface ~message_id expected actual =
  match (expected : Surface_ref.t), (actual : Surface_ref.t) with
  | Slack a, Slack b ->
    let root = slack_root ~message_id:(Some message_id) in
    a.team_id = b.team_id && String.equal a.channel_id b.channel_id
    && root a.thread_ts = root b.thread_ts
  | Discord a, Discord b ->
    a.guild_id = b.guild_id && String.equal a.channel_id b.channel_id && a.thread_id = b.thread_id
  | (Slack _ | Discord _ | Dashboard _ | Agent | Broadcast | Gate _ | Webhook _),
    (Slack _ | Discord _ | Dashboard _ | Agent | Broadcast | Gate _ | Webhook _) -> false
;;

let origin_matches (item : Attention.item) (row : Chat.chat_message) =
  row.role = Chat.Role.User &&
  Option.fold ~none:false ~some:(fun proof ->
    proof.Keeper_chat_delivery_identity.transcript_slot = Keeper_chat_delivery_identity.Accepted_user)
    row.delivery_provenance &&
  match item.external_message, row.external_message_id, row.surface, row.speaker with
  | Some original, Some message_id, Some surface,
    Some { speaker_authority; speaker_id = Some actor; _ } ->
    item.actor.authority = Chat.External && speaker_authority = Chat.External
    && String.equal original.message_id message_id && item.actor.actor_id = Some actor
    && same_surface ~message_id item.conversation.surface surface
    && same_surface ~message_id original.surface surface
  | _ -> false
;;
