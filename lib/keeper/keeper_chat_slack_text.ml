(* chat.postMessage recommends 4,000 characters and truncates above 40,000.
   An accessible fallback includes every table row, even for a short post.
   https://docs.slack.dev/reference/methods/chat.postMessage/ *)
let slack_post_text_limit = 40_000
let slack_status_limit = 4_000

let redact content = Observability_redact.redact_text content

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

let escape_mrkdwn_text = Slack_wire_text.escape

let truncate_block_text = Slack_limits.cut ~limit:Slack_limits.section_text_chars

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

(* The person a bare [<@ID>] at [pos] calls. What a post asks to mention and
   what the escape below keeps are both read here, so they cannot differ. *)
let user_mention_at text pos =
  let opening = "<@" in
  let length = String.length text in
  let id_start = pos + String.length opening in
  if id_start > length
     || not (String.equal (String.sub text pos (String.length opening)) opening)
  then None
  else
    let rec id_end i =
      if i >= length then None
      else
        match text.[i] with
        | 'A' .. 'Z' | '0' .. '9' -> id_end (i + 1)
        | '>' -> Some i
        | _ -> None
    in
    match id_end id_start with
    | None -> None
    | Some stop ->
      let id = String.sub text id_start (stop - id_start) in
      if Keeper_surface_post.valid_slack_user_id id then Some id else None

(* [text] with [escape] applied to all of it but the people (and, when
   [allow_subteam] is true, Slack user-group tokens [<!subteam^S...>]) it may
   mention. [mentionable] holds allowed Slack user ids; non-user ids such as
   [S...] are excluded from [<@ID>] matching. Only bare [<@ID>] and strict
   whitespace-free [<!subteam^S...>] tokens are kept, so a live flush never
   carries half of one. *)
let escape_keeping_mentions ?(allow_subteam = false) ~mentionable ~escape text =
  let length = String.length text in
  let buffer = Buffer.create length in
  let add_escaped first stop =
    Buffer.add_string buffer (escape (String.sub text first (stop - first)))
  in
  let rec copy first pos =
    if pos >= length then add_escaped first length
    else
      let kept_len =
        if text.[pos] = '<' then
          match user_mention_at text pos with
          | Some id when List.mem id mentionable ->
            Some (String.length (mention_of_user_id id))
          | Some _ | None ->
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

let markdown_of_text ?(mask = redact) ?(allow_subteam = false) ~mentionable text =
  mask text
  |> escape_keeping_mentions ~allow_subteam ~mentionable
       ~escape:Slack_wire_text.without_mentions

let fallback_chars text = Slack_limits.utf_16_units (escape_mrkdwn_text text)

let draw_reply ?mask ?block_budget ~open_fence text =
  let fits prose =
    Slack_limits.utf_16_units (markdown_of_text ?mask ~mentionable:[] prose)
    <= Slack_limits.markdown_text_chars
  in
  Keeper_chat_slack_chart.split ?block_budget ~fits ~open_fence text

(* A chart's labels leave the prose, so an id among them calls nobody. *)
let called_user_ids content =
  let prose = (draw_reply ~open_fence:Keep content).Keeper_chat_slack_chart.text in
  let rec scan called pos =
    match String.index_from_opt prose pos '<' with
    | None -> List.sort_uniq String.compare called
    | Some start ->
      let called =
        match user_mention_at prose start with
        | Some id -> id :: called
        | None -> called
      in
      scan called (start + 1)
  in
  scan [] 0

let uncalled ~mention_user_ids content =
  match mention_user_ids with
  | [] -> []
  | _ :: _ ->
    let called = called_user_ids content in
    List.filter (fun id -> not (List.mem id called)) mention_user_ids

let accessible_reply =
  Keeper_chat_slack_chart.fallback_text ~fits:(fun text -> fallback_chars text <= slack_post_text_limit)

(* A notice masc wrote mentions nobody. *)
let notice_wire text = markdown_of_text ~mentionable:[] text
