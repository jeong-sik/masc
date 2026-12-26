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
    let id = Agent_core_sha256.hex input in
    [ "context", `Assoc ["kind", `String scope; "id", `String id] ]
  in
  match surface with
  | Surface_ref.Slack { team_id; channel_id; thread_ts; _ } ->
    key "slack" team_id channel_id (slack_root ~message_id thread_ts)
  | Discord { guild_id; channel_id; thread_id; _ } ->
    key "discord" guild_id channel_id thread_id
  | Dashboard _ | Webhook _ | Agent | Broadcast | Gate _ -> []
;;

(* An HTTP query or fragment can carry a playback token. Stop at its
   delimiter, even if it is empty, so the renderer never makes a link. *)
let address_prefix url =
  match Seq.find (fun (_, c) -> c = '?' || c = '#') (String.to_seqi url) with
  | None -> None
  | Some (i, _) -> Some (String.sub url 0 (i + 1) ^ "…")
;;

(* The same address can be a reference, a line in the plain preview or
   part of a list, table or code sample. Only mask the display copy, after
   parsing: a query can itself contain Markdown punctuation. *)
let http_addresses =
  Re.compile Re.(seq [no_case (alt [str "http://"; str "https://"]);
                      rep1 (compl [space; set "<>\"|`"])])
;;

let display_text text =
  if not (String.contains text '?' || String.contains text '#') then text
  else
    Re.replace http_addresses text ~f:(fun group ->
      let url = Re.Group.get group 0 in
      Option.value (address_prefix url) ~default:url)
;;

(* Never hand control payloads, operator traces, HTML or SVG to the renderer. *)
let reference url ~link =
  Option.map (fun url ->
    match address_prefix url with
    | None -> true, link url
    | Some shown ->
      false, `Assoc ["t", `String "p"; "text", `String (B.escape_html shown)])
    (B.redacted_http_url_opt url)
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
    reference url ~link:(fun url ->
      `Assoc ["t", `String "link"; "url", `String url; "label", `String title])
  | Image { src; cap; _ } ->
    reference src ~link:(fun url ->
      `Assoc (["t", `String "image"; "url", `String url]
        @ Json_util.string_field_if_present "label" cap))
  | Code { source = None; _ } | Voice _ | Attach _
  | Svg _ | Trace _ | Thinking _ | Status _ -> None
;;

let rec after ~prefix body =
  match prefix, body with
  | [], rest -> Some rest
  | wanted :: prefix, block :: body when wanted = block -> after ~prefix body
  | _ :: _, ([] | _ :: _) -> None
;;

(* A stored body keeps the text's lines, which a chat renders as Markdown.
   Here they are only text, so its lists, headings and callouts are read
   from the same parse when those lines belong to the visible document. *)
let document ~content blocks =
  let project body = List.filter_map public_block body in
  let { B.written; outlined } = B.parse_document content in
  let body, explicit = match blocks with
    | Some (_ :: _ as body) -> body, true
    | Some [] | None -> written, false in
  let shown = project body in
  if List.exists fst shown || (explicit && shown <> [] && shown <> project written) then
    let shown = match after ~prefix:written body with
      | Some rest -> project (outlined () @ rest)
      | None -> shown in
    [ "blocks", Secret_patterns.redact_json_with ~on_string:display_text (`List (List.map snd shown)) ]
  else []
;;

(* An ID is usable only while the original file is still available to
   this Keeper with its recorded size and media type. *)
let media ~base_path ~keeper (row : Chat.chat_message) =
  let store = lazy (Attachment_store.create ~base_path) in
  (* Use the redacted name from the accepted message. A failed read never
     authorizes a download or discloses a path, reference or raw error. *)
  let entry ~sha256 ~name ~mime_type ~size =
    let store = Lazy.force store in
    let unavailable status =
      sha256, Error (`Assoc ["name", `String name; "status", `String status])
    in
    let failed stage (error : Attachment_store.get_error) =
      let category =
        match error with
        | Integrity_mismatch _ -> "integrity_mismatch"
        | Corrupt_metadata _ -> "corrupt_metadata"
        | Read_failed _ -> "read_failed"
      in
      Log.Keeper.warn "activity attachment unavailable keeper=%s stage=%s cause=%s"
        keeper stage category;
      unavailable "read_failed"
    in
    match Attachment_store.can_keeper_read store ~keeper ~sha256 with
    | Error error -> failed "access" error
    | Ok false -> unavailable "unavailable"
    | Ok true ->
      match Attachment_store.get_meta_by_sha256 store ~sha256 with
      | Error error -> failed "metadata" error
      | Ok (Some meta)
        when meta.bytes = size
             && String.equal (Attachment_store.mime_type_of_content meta.content) mime_type ->
        (* A zero-length range checks the blob without loading its bytes. *)
        (match Attachment_store.get_byte_range store ~sha256 ~start:0 ~length:0 with
         | Error error -> failed "blob" error
         | Ok None -> unavailable "unavailable"
         | Ok (Some _) ->
           sha256, Ok (`Assoc [
             "id", `String meta.id; "name", `String name; "media_type", `String mime_type; "bytes", `Int size ]))
      | Ok (Some _ | None) -> unavailable "unavailable"
  in
  let uploaded = Option.value row.attachments ~default:[]
    |> List.filter_map (fun (att : Chat.attachment) ->
      Attachment_store.parse_id att.id
      |> Result.to_option
      |> Option.map (fun sha256 ->
        entry ~sha256 ~name:att.name ~mime_type:att.mime_type ~size:att.size)) in
  let posted = Option.value row.blocks ~default:[]
    |> List.filter_map (function
      | B.Attach { name; mime_type = Some mime_type; size_bytes = Some size; src = Some src; _ } ->
        Attachment_store.sha256_of_reference src
        |> Option.map (fun sha256 -> entry ~sha256 ~name ~mime_type ~size)
      | Attach _ | Text _ | Heading _ | Table _ | Chart _ | Image _ | Link _ | Voice _
      | Code _ | Mermaid _ | Unordered_list _ | Callout _ | Svg _ | Status _ | Trace _
      | Thinking _ -> None) in
  let rec unique seen = function
    | [] -> []
    | (sha256, _) :: rest when List.exists (Agent_core_sha256.equal sha256) seen -> unique seen rest
    | (sha256, value) :: rest -> value :: unique (sha256 :: seen) rest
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
