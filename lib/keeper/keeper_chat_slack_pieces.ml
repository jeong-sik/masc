let character_width text pos =
  Slack_limits.character_units (Uchar.utf_decode_uchar (String.get_utf_8_uchar text pos))

(* The most [markdown_of_text] makes of the character at [pos]: [<] before
   [@] or [!] becomes [&lt;], unless it opens a mention that is kept as
   written. *)
let escaped_width text pos =
  if
    text.[pos] = '<'
    && pos + 1 < String.length text
    && (text.[pos + 1] = '@' || text.[pos + 1] = '!')
  then String.length Keeper_chat_slack_text.escaped_angle
  else character_width text pos

(* The accessible text of a block post escapes every control character,
   including ampersands that cost just one character in Markdown. *)
let fallback_width =
  let width c = Keeper_chat_slack_text.fallback_chars (String.make 1 c) in
  let amp = width '&' and lt = width '<' and gt = width '>' in
  fun text pos ->
    match text.[pos] with
    | '&' -> amp
    | '<' -> lt
    | '>' -> gt
    | _ -> character_width text pos

(* A fenced code block's opening line, as the reply wrote it, where that
   line ends, and the fence that closes the block. *)
type reply_fence =
  { opening_line : string
  ; opening_end : int
  ; closing_fence : string
  }

(* A top-level block of the reply, from byte [first] up to [stop]. *)
type reply_block =
  { first : int
  ; stop : int
  ; fence : reply_fence option
  }

let reply_blocks text =
  let length = String.length text in
  let fence_of code first =
    match Cmarkit.Block.Code_block.layout code with
    | `Indented -> None
    | `Fenced { Cmarkit.Block.Code_block.opening_fence = (fence, _); _ } ->
      (* The span keeps the spaces before the info string. *)
      let closing_fence = String.trim fence in
      let line_end =
        match String.index_from_opt text first '\n' with
        | Some newline -> newline
        | None -> length
      in
      Some
        { opening_line = String.sub text first (line_end - first)
        ; opening_end = line_end
        ; closing_fence
        }
  in
  let of_block block =
    let loc = Cmarkit.Meta.textloc (Cmarkit.Block.meta block) in
    if Cmarkit.Textloc.is_none loc || Cmarkit.Textloc.is_empty loc then None
    else
      let first = Cmarkit.Textloc.first_byte loc in
      let stop = Int.min length (Cmarkit.Textloc.last_byte loc + 1) in
      match block with
      | Cmarkit.Block.Blank_line _ -> None
      | Cmarkit.Block.Code_block (code, _) | Cmarkit.Block.Ext_math_block (code, _) ->
        Some { first; stop; fence = fence_of code first }
      | _ -> Some { first; stop; fence = None }
  in
  (* [~layout] keeps the opening fence's characters. *)
  match
    Cmarkit.Doc.block (Cmarkit.Doc.of_string ~strict:false ~layout:true ~locs:true text)
  with
  | Cmarkit.Block.Blocks (blocks, _) -> List.filter_map of_block blocks
  | block -> Option.to_list (of_block block)

(* The reply cut at Slack's markdown limit. The first piece goes on the
   stream; each other piece is a message of its own in the same thread. The
   reply is redacted before the cut, so a secret is never cut in two and
   missed.

   A cut falls between top-level blocks where it can: a block that would
   cross the cut and fits in one piece starts the next piece instead. A block
   longer than a piece is cut at the end of a line, else at a codepoint. A
   cut inside a fenced code block closes the fence at the end of the piece
   and opens it again, with the same info string, at the start of the next,
   so each piece renders on its own. Nested blocks are not looked into: a
   list longer than a piece can be cut inside a code block it holds.

   The limit is counted in UTF-16 units as if every mention were escaped, the
   most [markdown_of_text] makes of them. So each piece still fits when it is
   escaped later; the pieces themselves stay unescaped for the fallback text,
   which escapes them its own way. *)
let markdown_pieces text =
  let length = String.length text in
  let blocks = reply_blocks text in
  let step_in value pos =
    min
      (max 1 (Uchar.utf_decode_length (String.get_utf_8_uchar value pos)))
      (String.length value - pos)
  in
  let width_of value =
    let rec count pos width =
      if pos >= String.length value then width
      else count (pos + step_in value pos) (width + escaped_width value pos)
    in
    count 0 0
  in
  (* Room each piece keeps for the fence a cut may close. *)
  let closing_room =
    List.fold_left
      (fun room block ->
         match block.fence with
         | None -> room
         | Some fence -> Int.max room (1 + width_of fence.closing_fence))
      0 blocks
  in
  let codepoint_step pos = step_in text pos in
  (* Both fields of a block post must fit the same page. *)
  let piece_end start ~room ~fallback_room =
    let rec walk pos width fallback =
      if pos >= length then pos
      else
        let width = width + escaped_width text pos in
        let fallback = fallback + fallback_width text pos in
        if width > room || fallback > fallback_room then pos
        else walk (pos + codepoint_step pos) width fallback
    in
    walk start 0 0
  in
  let block_around pos = List.find_opt (fun block -> block.first < pos && pos < block.stop) blocks in
  let fence_around pos =
    List.find_map
      (fun block ->
         match block.fence with
         | Some fence when block.first < pos && pos < block.stop -> Some fence
         | Some _ | None -> None)
      blocks
  in
  (* Where the piece from [start] stops and the next one starts. *)
  let cut_point ~start ~max_end =
    let at_line_end ~floor =
      match String.rindex_from_opt text (max_end - 1) '\n' with
      | Some newline when newline > floor -> (newline, newline + 1)
      | Some _ | None -> (max_end, max_end)
    in
    match block_around max_end with
    | None -> (max_end, max_end)
    | Some block ->
      let fits_a_piece () =
        piece_end block.first ~room:(Slack_limits.markdown_text_chars - closing_room)
          ~fallback_room:(Keeper_chat_slack_text.slack_post_text_limit - closing_room) >= block.stop
      in
      if block.first > start && fits_a_piece () then (block.first, block.first)
      else
        match block.fence with
        | Some fence when block.first > start && max_end <= fence.opening_end + 1 ->
          (* The cut would split the fence's opening line, or leave it with
             no code under it: the block starts the next piece. *)
          (block.first, block.first)
        | Some fence -> at_line_end ~floor:(Int.max start fence.opening_end)
        | None -> at_line_end ~floor:(Int.max start block.first)
  in
  let rec cut ~start ~reopen pieces =
    if start >= length then List.rev pieces
    else
      let prefix =
        match reopen with
        | None -> ""
        | Some fence -> fence.opening_line ^ "\n"
      in
      let room = Slack_limits.markdown_text_chars - width_of prefix in
      let fallback_room = Keeper_chat_slack_text.slack_post_text_limit - Keeper_chat_slack_text.fallback_chars prefix in
      if piece_end start ~room ~fallback_room >= length then
        List.rev ((prefix ^ String.sub text start (length - start)) :: pieces)
      else
        let max_end =
          Int.max
            (piece_end start ~room:(room - closing_room) ~fallback_room:(fallback_room - closing_room))
            (start + codepoint_step start)
        in
        let stop, next = cut_point ~start ~max_end in
        let body = prefix ^ String.sub text start (stop - start) in
        match fence_around next with
        | Some fence ->
          cut ~start:next ~reopen:(Some fence) ((body ^ "\n" ^ fence.closing_fence) :: pieces)
        | None -> cut ~start:next ~reopen:None (body :: pieces)
  in
  cut ~start:0 ~reopen:None []

(* Tables use a separate cell allowance. A chart's accessible description
   can exceed its source when the renderer supplies point labels. Measure
   the projected message before separating visuals from their prose. *)
let reply_pieces ?mask ~expand_images ~reserved text =
  let visuals =
    Keeper_chat_blocks.visual_spans text
    |> List.filter_map (function
      | Keeper_chat_blocks.Pipe_table { first; stop; table = Some table } ->
        let source = String.sub text first (stop - first) in
        Keeper_chat_slack_chart.table_pages ~fallback_chars:Keeper_chat_slack_text.fallback_chars ~fallback_limit:Keeper_chat_slack_text.slack_post_text_limit
          ~source table
        |> Option.map (fun pages -> first, stop, pages)
      | Closed_chart { first; stop; chart = Some chart }
        when Result.is_ok (Keeper_chat_slack_chart.data_visualization chart) ->
        Some (first, stop, [String.sub text first (stop - first)])
      | Pipe_table { table = None; _ } | Closed_chart _ | Open_chart _ -> None)
  in
  let fits_one_message () =
    let block_budget = Keeper_chat_slack_blocks.slack_max_blocks - reserved - List.length (Keeper_chat_slack_blocks.media_blocks_of_text ~expand_images text) - 1 in
    let drawn = Keeper_chat_slack_text.draw_reply ?mask ~block_budget ~open_fence:Keep text in
    Slack_limits.utf_16_units (Keeper_chat_slack_text.markdown_of_text ?mask ~mentionable:[] drawn.text)
    <= Slack_limits.markdown_text_chars
    && Keeper_chat_slack_text.fallback_chars drawn.visual_fallback <= Keeper_chat_slack_text.slack_post_text_limit
    && Keeper_chat_slack_text.fallback_chars (Keeper_chat_slack_text.accessible_reply text) <= Keeper_chat_slack_text.slack_post_text_limit
  in
  match visuals with
  | [] -> markdown_pieces text
  | _ when List.for_all (function _, _, [_] -> true | _ -> false) visuals
           && fits_one_message () -> [text]
  | _ ->
    let add_prose rev first stop =
      let prose = String.sub text first (stop - first) in
      (* The next message starts a new paragraph. Its separator would
         otherwise be an empty final update to an acknowledged preview. *)
      let prose = if stop < String.length text then Keeper_chat_slack_text.without_trailing_space prose else prose in
      if String.trim prose = "" then rev else List.rev_append (markdown_pieces prose) rev
    in
    let cursor, rev =
      List.fold_left (fun (cursor, rev) (first, stop, pages) ->
        stop, List.rev_append pages (add_prose rev cursor first)) (0, []) visuals
    in
    List.rev (add_prose rev cursor (String.length text))
