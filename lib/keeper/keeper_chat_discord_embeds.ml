(* See [keeper_chat_discord_embeds.mli]. *)

module Rest = Discord_rest_client

let redacted_http_url_opt url =
  Keeper_chat_blocks.redacted_http_url_opt
    ~on_drop:(fun reason ->
      Log.Keeper.warn
        "keeper_chat_discord: dropped non-http(s) chat block URL reason=%s"
        (Keeper_chat_blocks.dropped_http_url_reason_to_string reason))
    url
;;

(* Reserve the closing fence in Discord's unit even for long non-ASCII
   sources. Neither the language nor the source bypasses redaction. *)
let fenced ~title ~language ~color source =
  let start = "```" ^ language ^ "\n" and stop = "\n```" in
  let room =
    Rest.embed_description_limit - String_util.utf8_length start - String.length stop
  in
  let body = Rest.fit_embed_text ~limit:room (Observability_redact.redact_text source) in
  { Rest.title = Rest.fit_embed_text ~limit:Rest.embed_title_limit title
  ; description = Some (start ^ body ^ stop)
  ; url = None
  ; color
  ; image = None
  ; fields = []
  }
;;

let code ~caption source =
  let language =
    Option.value caption ~default:"code"
    |> Observability_redact.redact_text
    |> Rest.fit_embed_text ~limit:Rest.embed_title_limit
  in
  fenced ~title:("Code (" ^ language ^ ")") ~language ~color:Rest.color_green source
;;

let of_block = function
  | Keeper_chat_blocks.Image { src; cap; mime_type = _ } ->
    let caption = Option.map Observability_redact.redact_text cap in
    Option.map (fun url -> Rest.image_embed ~url ~caption) (redacted_http_url_opt src)
  | Keeper_chat_blocks.Link { url; title; meta = _ } ->
    let title = Observability_redact.redact_text title in
    Option.map
      (fun url -> Rest.link_embed ~url ~title ~description:None ~image:None)
      (redacted_http_url_opt url)
  | Keeper_chat_blocks.Code { cap; html; source } ->
    Some (code ~caption:cap (Option.value source ~default:html))
  | Keeper_chat_blocks.Mermaid { source; caption = _ } ->
    Some (fenced ~title:"Mermaid Diagram" ~language:"mermaid" ~color:Rest.color_blue source)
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
;;

let of_text text = Keeper_chat_blocks.parse_text_to_blocks text |> List.filter_map of_block
