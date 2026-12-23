(* chat.postMessage recommends 4,000 characters and truncates above 40,000.
   An accessible fallback includes every table row, even for a short post.
   https://docs.slack.dev/reference/methods/chat.postMessage/ *)
let slack_post_text_limit = 40_000
let slack_status_limit = 4_000

let redact content = Observability_redact.redact_text content

let utf8_codepoint_count s =
  let len = String.length s in
  let rec walk pos count =
    if pos >= len then count
    else
      let dec = String.get_utf_8_uchar s pos in
      let step = min (max 1 (Uchar.utf_decode_length dec)) (len - pos) in
      walk (pos + step) (count + 1)
  in
  walk 0 0

let is_ascii_space = function
  | ' ' | '\n' | '\r' | '\t' -> true
  | _ -> false

let without_trailing_space content =
  let rec trim_end i =
    if i < 0 then 0
    else if is_ascii_space content.[i] then trim_end (i - 1)
    else i + 1
  in
  String.sub content 0 (trim_end (String.length content - 1))

let split_at_codepoint s ~limit =
  let len = String.length s in
  if limit <= 0 || len = 0 then ("", s)
  else
    let rec walk pos count =
      if pos >= len then (s, "")
      else if count >= limit then
        (String.sub s 0 pos, String.sub s pos (len - pos))
      else
        let dec = String.get_utf_8_uchar s pos in
        let step = max 1 (Uchar.utf_decode_length dec) in
        let step = min step (len - pos) in
        walk (pos + step) (count + 1)
    in
    walk 0 0

let truncate_to_limit s limit = fst (split_at_codepoint s ~limit)

let escape_mrkdwn_text = Slack_wire_text.escape

let truncate_block_text s = truncate_to_limit s Slack_limits.section_text_chars

let redacted_http_url_opt url =
  Keeper_chat_blocks.redacted_http_url_opt
    ~on_drop:(fun reason ->
      Log.Keeper.warn
        "keeper_chat_slack: dropped non-http(s) chat block URL reason=%s"
        (Keeper_chat_blocks.dropped_http_url_reason_to_string reason))
    url

let escaped_angle = "&lt;"

let mention_of_user_id = Printf.sprintf "<@%s>"

let mention_of_slack_id id =
  if Keeper_surface_post.valid_slack_subteam_id id
  then Printf.sprintf "<!subteam^%s>" id
  else mention_of_user_id id

(* Matches a strict Slack user-group wire token [<!subteam^S...>] or
   [<!subteam^S...|label>] at [pos]. Labels must be non-empty and free of
   whitespace, controls, [&], [<], and [>] so live word-boundary streaming
   never splits a mention across chunks and entities cannot smuggle markup. *)
let subteam_mention_len_at text pos =
  let prefix = "<!subteam^" in
  let prefix_len = String.length prefix in
  let len = String.length text in
  if pos + prefix_len >= len
     || not (String.equal (String.sub text pos prefix_len) prefix)
  then None
  else
    let is_id_char = function 'A' .. 'Z' | '0' .. '9' -> true | _ -> false in
    let is_label_char c =
      let code = Char.code c in
      code > 0x20 && code <> 0x7f && c <> '&' && c <> '<' && c <> '>' && c <> '|'
    in
    let rec scan_id i =
      if i >= len then None
      else if is_id_char text.[i] then scan_id (i + 1)
      else Some i
    in
    let id_start = pos + prefix_len in
    match scan_id id_start with
    | None -> None
    | Some id_end ->
      let id_len = id_end - id_start in
      if id_len < 2 || text.[id_start] <> 'S' then None
      else
        match text.[id_end] with
        | '>' -> Some (id_end + 1 - pos)
        | '|' ->
          let rec scan_label i =
            if i >= len then None
            else if text.[i] = '>' then
              if i > id_end + 1 then Some (i + 1 - pos) else None
            else if is_label_char text.[i] then scan_label (i + 1)
            else None
          in
          scan_label (id_end + 1)
        | _ -> None

(* [text] with [escape] applied to all of it but the people (and, when
   [allow_subteam] is true, Slack user-group tokens [<!subteam^S...>]) it may
   mention. [mentionable] holds allowed Slack user ids; non-user ids such as
   [S...] are excluded from [<@ID>] matching. Only bare [<@ID>] and strict
   whitespace-free [<!subteam^S...>] tokens are kept, so a live flush never
   carries half of one. *)
let escape_keeping_mentions ?(allow_subteam = false) ~mentionable ~escape text =
  let mentions =
    List.filter_map
      (fun id ->
         if Keeper_surface_post.valid_slack_user_id id
         then Some (mention_of_user_id id)
         else None)
      mentionable
  in
  let length = String.length text in
  let buffer = Buffer.create length in
  let mention_at pos mention =
    let width = String.length mention in
    pos + width <= length && String.equal (String.sub text pos width) mention
  in
  let add_escaped first stop =
    Buffer.add_string buffer (escape (String.sub text first (stop - first)))
  in
  let rec copy first pos =
    if pos >= length then add_escaped first length
    else
      let kept_len =
        if text.[pos] = '<' then
          match List.find_opt (mention_at pos) mentions with
          | Some mention -> Some (String.length mention)
          | None ->
            if allow_subteam then subteam_mention_len_at text pos else None
        else None
      in
      match kept_len with
      | None -> copy first (pos + 1)
      | Some width ->
        add_escaped first pos;
        Buffer.add_string buffer (String.sub text pos width);
        let next = pos + width in
        copy next next
  in
  copy 0 0;
  Buffer.contents buffer

let markdown_of_text ?(allow_subteam = false) ~mentionable text =
  redact text
  |> escape_keeping_mentions ~allow_subteam ~mentionable
       ~escape:Slack_wire_text.without_mentions

let fallback_chars text = utf8_codepoint_count (escape_mrkdwn_text text)

let draw_reply ?block_budget ~open_fence text =
  let fits prose =
    utf8_codepoint_count (markdown_of_text ~mentionable:[] prose) <= Slack_limits.markdown_text_chars
  in
  Keeper_chat_slack_chart.split ?block_budget ~fits ~open_fence text

let accessible_reply =
  Keeper_chat_slack_chart.fallback_text ~fits:(fun text -> fallback_chars text <= slack_post_text_limit)

let markdown_wire ?(allow_subteam = false) ~mentionable text =
  truncate_to_limit
    (markdown_of_text ~allow_subteam ~mentionable text)
    Slack_limits.markdown_text_chars

(* A notice masc wrote mentions nobody. *)
let notice_wire text = markdown_wire ~allow_subteam:false ~mentionable:[] text
