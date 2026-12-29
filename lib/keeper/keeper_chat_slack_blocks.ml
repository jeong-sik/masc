module Reply_media = Keeper_chat_reply_media

let slack_max_blocks = Tool_shard_types.max_rich_blocks

(* ── Rich block builders ─────────────────────────────────────────── *)

let link_block_json ~url ~title ~description =
  let url = Keeper_chat_slack_text.escape_mrkdwn_text url in
  let title = Keeper_chat_slack_text.redact title |> Keeper_chat_slack_text.escape_mrkdwn_text in
  let desc =
    match description with
    | None -> ""
    | Some d -> "\n" ^ (Keeper_chat_slack_text.redact d |> Keeper_chat_slack_text.escape_mrkdwn_text)
  in
  let text =
    Printf.sprintf "*<%s|%s>*%s" url title desc |> Keeper_chat_slack_text.truncate_block_text
  in
  `Assoc
    [ ("type", `String "section")
    ; ("text", `Assoc [ ("type", `String "mrkdwn"); ("text", `String text) ])
    ]

(* [None] for an address longer than Slack takes: Slack refuses the whole
   message for one block it cannot use, and the text beside it is lost. *)
let image_block ~url ~caption =
  if Slack_limits.utf_16_units url > Slack_limits.image_url_chars then None
  else
    let alt_text =
      match caption with
      | Some caption ->
        Keeper_chat_slack_text.redact caption |> Slack_limits.cut ~limit:Slack_limits.alt_text_chars
      | None -> ""
    in
    Some
      (`Assoc
          [ ("type", `String "image")
          ; ("image_url", `String url)
          ; ("alt_text", `String alt_text)
          ])

let code_block_json ~source ~caption =
  let language = Option.value caption ~default:"code" in
  let body =
    Printf.sprintf "```%s\n%s\n```" (Keeper_chat_slack_text.redact language) (Keeper_chat_slack_text.redact source)
    |> Keeper_chat_slack_text.truncate_block_text
  in
  `Assoc
    [ ("type", `String "section")
    ; ("text", `Assoc [ ("type", `String "mrkdwn"); ("text", `String body) ])
    ]

let mermaid_block_json ~source =
  let body = Printf.sprintf "```mermaid\n%s\n```" (Keeper_chat_slack_text.redact source) |> Keeper_chat_slack_text.truncate_block_text in
  `Assoc
    [ ("type", `String "section")
    ; ("text", `Assoc [ ("type", `String "mrkdwn"); ("text", `String body) ])
    ]

let status_block_json ({ Keeper_chat_blocks.kind } : Keeper_chat_blocks.status_block) =
  let body =
    Keeper_chat_blocks.status_kind_connector_text kind
    |> Keeper_chat_slack_text.redact
    |> Keeper_chat_slack_text.escape_mrkdwn_text
    |> Keeper_chat_slack_text.truncate_block_text
  in
  `Assoc
    [ ("type", `String "section")
    ; ("text", `Assoc [ ("type", `String "mrkdwn"); ("text", `String body) ])
    ]

let markdown_block text =
  `Assoc [ "type", `String "markdown"; "text", `String text ]

let markdown_block_json ?mask ?(allow_subteam = false) ~mentionable text =
  markdown_block (Keeper_chat_slack_text.markdown_of_text ?mask ~allow_subteam ~mentionable text)

let mention_block_json user_ids =
  let text =
    user_ids
    |> List.map Keeper_chat_slack_text.mention_of_slack_id
    |> String.concat " "
  in
  `Assoc
    [ "type", `String "section"
    ; "text", `Assoc [ "type", `String "mrkdwn"; "text", `String text ]
    ]

(* ── Content → Slack blocks ──────────────────────────────────────── *)

let slack_block_of_chat_block = function
  | Keeper_chat_blocks.Image { src; cap; mime_type = _ } ->
      Option.bind (Keeper_chat_slack_text.redacted_http_url_opt src) (fun url ->
        image_block ~url ~caption:cap)
  | Keeper_chat_blocks.Link { url; title; meta = _ } ->
      Option.map
        (fun url -> link_block_json ~url ~title ~description:None)
        (Keeper_chat_slack_text.redacted_http_url_opt url)
  | Keeper_chat_blocks.Code { cap; html; source } ->
    let source =
      match source with
      | Some source -> source
      | None -> html
    in
    if String.trim source = "" then None else Some (code_block_json ~source ~caption:cap)
  | Keeper_chat_blocks.Mermaid { source; caption = _ } -> Some (mermaid_block_json ~source)
  | Keeper_chat_blocks.Text _
  | Keeper_chat_blocks.Heading _
  | Keeper_chat_blocks.Unordered_list _
  | Keeper_chat_blocks.Callout _
  | Keeper_chat_blocks.Table _
  | Keeper_chat_blocks.Chart _
  | Keeper_chat_blocks.Svg _
  | Keeper_chat_blocks.Voice _
  | Keeper_chat_blocks.Attach _
  | Keeper_chat_blocks.Status _
  | Keeper_chat_blocks.Trace _
  | Keeper_chat_blocks.Thinking _ -> None

(* The images a reply's text names, as blocks of their own: a markdown block
   or chunk shows the link, not the picture. *)
let media_blocks_of_text ?base_url ?(expand_images = true) text =
  if not expand_images || String.trim text = "" then []
  else
    text
    |> Keeper_chat_blocks.parse_text_to_blocks
    |> List.filter_map (function
      | Keeper_chat_blocks.Image { src; _ } as block ->
        (match Reply_media.extract_local_media_token_from_url ?base_url src with
         | Some _ -> None
         | None -> slack_block_of_chat_block block)
      | Keeper_chat_blocks.Text _
      | Keeper_chat_blocks.Heading _
      | Keeper_chat_blocks.Unordered_list _
      | Keeper_chat_blocks.Callout _
      | Keeper_chat_blocks.Table _
      | Keeper_chat_blocks.Code _
      | Keeper_chat_blocks.Mermaid _
      | Keeper_chat_blocks.Chart _
      | Keeper_chat_blocks.Svg _
      | Keeper_chat_blocks.Voice _
      | Keeper_chat_blocks.Attach _
      | Keeper_chat_blocks.Link _
      | Keeper_chat_blocks.Status _
      | Keeper_chat_blocks.Trace _
      | Keeper_chat_blocks.Thinking _ -> None)

(* The answer's text, then its pictures, then the charts Slack draws
   (RFC a-keeper-uses-slack-to-the-full §3.6 R2). *)
let content_blocks_of_text ?mask ?base_url ?(expand_images = true) ?(allow_subteam = true)
    ?(reserved = 0) ~mentionable text =
  if String.trim text = "" then []
  else
    let media = media_blocks_of_text ?base_url ~expand_images text in
    let block_budget = slack_max_blocks - reserved - List.length media - 1 in
    let { Keeper_chat_slack_chart.text = drawn; visuals; _ } =
      Keeper_chat_slack_text.draw_reply ?mask ~block_budget ~open_fence:Keep text
    in
    let text_blocks =
      if String.trim drawn = "" then []
      else [ markdown_block_json ?mask ~allow_subteam ~mentionable drawn ]
    in
    text_blocks @ media @ visuals

let message_blocks_of_text ~mention_user_ids text =
  let mention_blocks =
    match Keeper_chat_slack_text.uncalled ~mention_user_ids text with
    | [] -> []
    | user_ids -> [ mention_block_json user_ids ]
  in
  mention_blocks @ content_blocks_of_text ~reserved:(List.length mention_blocks) ~mentionable:mention_user_ids text

let file_comment_text ~mention_user_ids content =
  let text =
    Keeper_chat_slack_text.escape_keeping_mentions ~allow_subteam:true ~mentionable:mention_user_ids
      ~escape:Keeper_chat_slack_text.escape_mrkdwn_text content
  in
  match Keeper_chat_slack_text.uncalled ~mention_user_ids content with
  | [] -> text
  | user_ids ->
    (user_ids |> List.map Keeper_chat_slack_text.mention_of_slack_id |> String.concat " ") ^ "\n" ^ text

let final_message_blocks ~base_url ~expand_images ~allow_subteam ~mentionable ~content ~event_blocks =
  content_blocks_of_text ?base_url ~expand_images ~allow_subteam
    ~reserved:(List.length event_blocks) ~mentionable content @ event_blocks

(* ── HTTP delivery ───────────────────────────────────────────────── *)

let notice_block text =
  `Assoc
    [ ("type", `String "section")
    ; ("text", `Assoc [ ("type", `String "mrkdwn"); ("text", `String text) ])
    ]

let omitted_blocks_notice omitted =
  notice_block
    (Printf.sprintf
       ":warning: %d Slack block(s) omitted because Slack allows at most %d \
        blocks per message."
       omitted slack_max_blocks)

let rec take n xs =
  if n <= 0 then []
  else
    match xs with
    | [] -> []
    | x :: rest -> x :: take (n - 1) rest

let limit_blocks_for_slack blocks =
  let count = List.length blocks in
  if count <= slack_max_blocks then blocks
  else
    let keep = max 0 (slack_max_blocks - 1) in
    take keep blocks @ [ omitted_blocks_notice (count - keep) ]

let shown_text ~render ~text blocks =
  (* Only [text] can redeem a code, and a message whose [text] holds one is
     no conversation. A code quoted in a block cannot enter it either. *)
  match
    Slack_block_text.shown ~render ~text blocks
    |> List.filter (fun part -> not (Slack_control_code.is_control part))
  with
  | [] -> render text
  | parts -> String.concat "\n\n" parts

let mentions_wire ~text blocks =
  let held = ref [] in
  let render wire =
    held := wire :: !held;
    wire
  in
  let (_ : string list) = Slack_block_text.shown ~render ~text:"" blocks in
  String.concat " " (text :: List.rev !held)

let posted_document blocks =
  let blocks = limit_blocks_for_slack blocks in
  (* Slack needs a separate image block for pictures in Markdown. Chat
     draws them inline. Match the generated picture including its caption
     so a second use of the URL with a different caption still survives. *)
  let inline_images = List.concat_map (fun block ->
    match Json_util.assoc_string_opt "type" block, Json_util.assoc_string_opt "text" block with
    | Some "markdown", Some text -> media_blocks_of_text text
    | _ -> []) blocks in
  blocks
  |> List.filter (fun block -> not (List.exists (Yojson.Safe.equal block) inline_images))
  |> Slack_block_text.document

let is_https_url url =
  let uri = Uri.of_string (String.trim url) in
  match Uri.scheme uri, Uri.host uri with
  | Some scheme, Some host ->
    String.equal (String.lowercase_ascii scheme) "https"
    && String.trim host <> ""
  | (Some _ | None), (Some _ | None) -> false

(* Retain both delivery and review views from the same selected event. *)
type described_block =
  { wire : Yojson.Safe.t
  ; shown : Keeper_chat_review.block
  }

let external_image_block ~url ~caption =
  match Keeper_chat_slack_text.redacted_http_url_opt url with
  | Some url when is_https_url url ->
    (* No text beside this picture carries its link. *)
    let wire =
      match image_block ~url ~caption with
      | Some block -> block
      | None ->
        notice_block ":warning: A picture is left out because its address is longer than Slack allows."
    in
    Some { wire; shown = Image { destination = Keeper_chat_review.destination url; caption } }
  | Some _ | None -> None
