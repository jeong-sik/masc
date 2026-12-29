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
  if Slack_wire_text.valid_subteam_id id
  then Printf.sprintf "<!subteam^%s>" id
  else mention_of_user_id id

(* Read each kept token once. A post's prefix contains only approved ids
   absent from the actual wire text. Live replies have no prefix. *)
let escape_keeping_mentions ~keep ~prefix ~escape text =
  if not (String.contains text '<') then escape text, prefix
  else
    let buffer = Buffer.create (String.length text) in
    let add first stop =
      if first < stop then
        Buffer.add_string buffer (escape (String.sub text first (stop - first))) in
    let copy ((first, remaining) as state) ~start ~stop id =
      if not (keep id) then state
      else (
        add first start;
        Buffer.add_substring buffer text start (stop - start);
        stop, List.filter (fun other -> not (String.equal id other)) remaining)
    in
    let first, remaining =
      Slack_wire_text.fold_direct_mentions copy (0, prefix) text in
    add first (String.length text);
    Buffer.contents buffer, remaining

let markdown_of_text ?(mask = redact) ?(allow_subteam = false) ~mentionable text =
  let keep id =
    if Slack_wire_text.valid_subteam_id id then allow_subteam else List.mem id mentionable in
  fst (escape_keeping_mentions ~keep ~prefix:[] ~escape:Slack_wire_text.without_mentions (mask text))

let notification_text ?mention_user_ids ~allow_subteam ~mentionable ~chart content =
  let prefix = Option.value ~default:[] mention_user_ids in
  let keep id =
    if Slack_wire_text.valid_subteam_id id then
      allow_subteam && (Option.is_none mention_user_ids || List.mem id prefix)
    else List.mem id prefix || List.mem id mentionable in
  let text, remaining =
    if chart then escape_mrkdwn_text content, prefix
    else escape_keeping_mentions ~keep ~prefix ~escape:escape_mrkdwn_text content in
  match remaining with
  | [] -> text
  | ids -> String.concat " " (List.map mention_of_slack_id ids) ^ "\n" ^ text

let fallback_chars text = Slack_limits.utf_16_units (escape_mrkdwn_text text)

let draw_reply ?mask ?block_budget ~open_fence text =
  let fits prose =
    Slack_limits.utf_16_units (markdown_of_text ?mask ~mentionable:[] prose)
    <= Slack_limits.markdown_text_chars
  in
  Keeper_chat_slack_chart.split ?block_budget ~fits ~open_fence text

(* A chart's labels leave the prose, so an id among them calls nobody. *)
let called_ids content =
  if not (String.contains content '<') then []
  else
    let prose = Keeper_chat_slack_chart.prose content in
    Slack_wire_text.fold_direct_mentions (fun acc ~start:_ ~stop:_ id -> id :: acc) [] prose
    |> List.sort_uniq String.compare

let uncalled ~mention_user_ids content =
  match mention_user_ids with
  | [] -> []
  | _ :: _ ->
    let called = called_ids content in
    List.filter (fun id -> not (List.mem id called)) mention_user_ids

let accessible_reply =
  Keeper_chat_slack_chart.fallback_text ~fits:(fun text -> fallback_chars text <= slack_post_text_limit)

(* A notice masc wrote mentions nobody. *)
let notice_wire text = markdown_of_text ~mentionable:[] text
