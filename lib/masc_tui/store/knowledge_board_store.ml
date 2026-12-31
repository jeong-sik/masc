open Masc_tui_core
open Masc_tui_protocol

type succession_group = {
  chain_root_id : string option;
  lead : Wire_board.board_post;
  members : Wire_board.board_post list;
  chain_count : int;
  unique_keepers : int;
}

let chain_root (p : Wire_board.board_post) =
  Option.map (fun (line : Wire_board.board_line) -> line.root_id) p.line

let chain_position (p : Wire_board.board_post) =
  match p.line with Some line -> line.position | None -> 1

let group_succession_chains (posts : Wire_board.board_post list) :
    succession_group list =
  let order = ref [] in
  let tbl : (string, Wire_board.board_post list) Hashtbl.t =
    Hashtbl.create (Int.max 16 (List.length posts))
  in
  List.iter
    (fun (p : Wire_board.board_post) ->
      let key =
        match chain_root p with
        | Some root -> "chain:" ^ root
        | None -> "post:" ^ p.id
      in
      match Hashtbl.find_opt tbl key with
      | None ->
          order := key :: !order;
          Hashtbl.add tbl key [ p ]
      | Some prev -> Hashtbl.replace tbl key (p :: prev))
    posts;
  List.rev !order
  |> List.filter_map (fun key ->
         match Hashtbl.find_opt tbl key with
         | None | Some [] -> None
         | Some (last :: _ as rev_members) ->
             let members = List.rev rev_members in
             let lead =
               List.fold_left
                 (fun best cur ->
                   if chain_position cur > chain_position best then cur else best)
                 last members
             in
             Some
               {
                 chain_root_id = chain_root lead;
                 lead;
                 members;
                 chain_count =
                   (match lead.line with Some line -> line.length | None -> 1);
                 unique_keepers =
                   members
                   |> List.map (fun (p : Wire_board.board_post) -> p.author)
                   |> Text_util.unique_strings |> List.length;
               })

let is_succession_chain_expanded ~root_id t =
  Knowledge_state.String_set.mem root_id t.Knowledge_state.expanded_succession_chains

let expand_chain ~root_id (t : Knowledge_state.t) =
  { t with expanded_succession_chains =
      Knowledge_state.String_set.add root_id t.expanded_succession_chains }

let filtered_posts t =
  let posts =
    match Observed.to_option t.Knowledge_state.board with Some f -> f.posts | None -> []
  in
  let signal_filtered =
    if t.Knowledge_state.board_signal_only then
      List.filter Wire_board.is_signal posts
    else posts
  in
  let q = String.trim t.Knowledge_state.filter_query in
  if String.equal q "" then signal_filtered
  else
    (* Every word, in any order, as the server's Board search asks. A word may
       be the start of a longer one, because the list follows the typing. *)
    let words = String.split_on_char ' ' q in
    List.filter
      (fun (p : Wire_board.board_post) ->
        List.for_all
          (fun word ->
            Text_util.contains_ci ~needle:word p.title
            || Text_util.contains_ci ~needle:word p.author
            || Text_util.contains_ci ~needle:word p.body)
          words)
      signal_filtered

let posts_by ~author t =
  match Observed.to_option t.Knowledge_state.board with
  | Some feed ->
      List.filter
        (fun (p : Wire_board.board_post) -> String.equal p.author author)
        feed.posts
  | None -> []

let is_group_expanded t (grp : succession_group) =
  match grp.chain_root_id with
  | Some root_id ->
      is_succession_chain_expanded ~root_id t && List.length grp.members > 1
  | None -> false

(* The heading row and the row of the post at [selected_index]. An open chain
   puts a heading above its posts; a folded one is a single row. *)
let board_row t ~selected_index =
  let rec walk vis_row item_idx = function
    | [] -> (selected_index, selected_index)
    | (grp : succession_group) :: rest ->
        if is_group_expanded t grp then
          let n = List.length grp.members in
          if selected_index < item_idx + n then
            let offset = selected_index - item_idx in
            let row = vis_row + 1 + offset in
            ((if offset = 0 then vis_row else row), row)
          else walk (vis_row + 1 + n) (item_idx + n) rest
        else if selected_index <= item_idx then (vis_row, vis_row)
        else walk (vis_row + 1) (item_idx + 1) rest
  in
  walk 0 0 (group_succession_chains (filtered_posts t))

let displayed groups t =
  List.concat_map
    (fun (grp : succession_group) ->
      if is_group_expanded t grp then grp.members else [ grp.lead ])
    groups

let board_display_posts t = displayed (group_succession_chains (filtered_posts t)) t

let selected_in ps t =
  List.nth_opt ps (Text_util.clamp_index (List.length ps) t.Knowledge_state.selected_index)

let selected_post t = selected_in (board_display_posts t) t

(* The shared filter can change on another tab. Only the jump itself knows
   it opened a post outside the feed. *)
let uncached_thread_target t =
  match t.Knowledge_state.active_thread_target with
  | Some (Knowledge_state.Unlisted_jump id) -> Some id
  | Some (Listed_post _) | None -> None

let target_for t post_id =
  match uncached_thread_target t with
  | Some id when String.equal post_id id -> Knowledge_state.Unlisted_jump id
  | Some _ | None -> Knowledge_state.Listed_post post_id

let board_detail_post_id t =
  match uncached_thread_target t with
  | Some post_id -> Some post_id
  | None ->
      Option.map (fun (p : Wire_board.board_post) -> p.id) (selected_post t)

let thread_post ~post_id t =
  match Observed.to_option t.Knowledge_state.active_thread with
  | Some (post, _) when String.equal post.Wire_board.id post_id -> Some post
  | Some _ | None -> None

(* A notice starts separate feed and thread reads. Render the title, text,
   closure and author revision from the same edition. The position in a
   collapsed chain belongs to the list. *)
let current_post (post : Wire_board.board_post) t =
  match thread_post ~post_id:post.id t with
  | None -> post
  | Some detail ->
      let version =
        Option.compare Float.compare post.updated_at_unix detail.updated_at_unix
      in
      (* Only a thread names the successor. Keep it when the reads agree. *)
      let closure (p : Wire_board.board_post) =
        Option.bind p.extras (fun extras ->
            Option.map (fun author -> author, extras.closed_summary) extras.closed_by)
      in
      let disagrees () =
        not (String.equal post.title detail.title && String.equal post.body detail.body)
        || closure post <> closure detail
      in
      if version > 0
         || (version = 0
            && disagrees ()
            && Option.compare Clock.Mono.compare (Observed.observed_at t.board)
                 (Observed.observed_at t.active_thread) > 0)
      then post
      else
        match post.line with
        | None -> detail
        | Some _ -> { detail with line = post.line }

let post_extras post t = (current_post post t).extras

type board_selection = {
  filtered : Wire_board.board_post list;
  groups : succession_group list;
  highlighted : Wire_board.board_post option;
  detail : Wire_board.board_post option;
}

let board_selection t =
  let filtered = filtered_posts t in
  let groups = group_succession_chains filtered in
  let highlighted = selected_in (displayed groups t) t in
  let detail =
    match uncached_thread_target t with
    | Some post_id -> thread_post ~post_id t
    | None -> Option.map (fun post -> current_post post t) highlighted
  in
  { filtered; groups; highlighted; detail }

let board_detail_post t = (board_selection t).detail

let post_lines ~theme ~lang ~width (post : Wire_board.board_post) t =
  let open Masc_tui_ui in
  if width <= 0 then []
  else
    let body = Markdown.render_lines ~theme ~width post.body in
    match Option.bind (post_extras post t) (fun extras -> extras.closed_summary) with
    | None -> body
    | Some summary ->
        let heading = Say.resolve lang (Say.make ~ko:"닫은 이유" ~en:"Closing summary") in
        Markdown_line.literal ~width ~base_style:(Typography.accent ~bold:true theme) heading
        @ Markdown_line.literal ~width ~base_style:(Typography.primary theme) summary
        @ body

type author_read =
  | Author_post of Wire_board.board_post * Wire_board.author_version
  | Reader_post
  | Needs_thread

(* Only the thread query returns the caller's author revision. Never combine
   a title from the list with a revision from a different read. *)
let author_read (t : Knowledge_state.t) =
  let settled = function
    | Observed.Idle -> true
    | Observed.Reading _ | Observed.Read_failed _ -> false
  in
  match board_detail_post t, t.active_thread with
  | Some selected, Observed.Value { data = (post, _); reading; _ }
    when settled reading && String.equal selected.id post.id
         && not (Observed.is_stale t.active_thread) ->
      (match Option.bind post.extras (fun extras -> extras.author_version) with
       | None -> Reader_post
       | Some version ->
           match selected.extras with
           | Some { author_version = Some current; _ }
             when String.equal current.node_id version.node_id
                  && String.equal current.revision version.revision ->
               Author_post (post, version)
           | Some _ | None -> Needs_thread)
  | (None | Some _), (Observed.Value _ | Observed.Loading _ | Observed.Unreported
                     | Observed.Absent | Observed.Failed _) -> Needs_thread

let comment_refusal ~post_id (t : Knowledge_state.t) =
  (* A form belongs to a post even when the selection or filter changes. *)
  let listed =
    Option.bind (Observed.to_option t.board) (fun feed ->
        List.find_opt
          (fun (p : Wire_board.board_post) -> String.equal p.id post_id)
          feed.Wire_board.posts)
  in
  let extras =
    match listed with
    | Some post -> post_extras post t
    | None -> Option.bind (thread_post ~post_id t) (fun post -> post.extras)
  in
  match extras with
  | Some { Wire_board.closed_by = Some _; _ } ->
      Some
        (Say.make ~ko:"닫힌 글에는 댓글을 달 수 없습니다."
           ~en:"This post is closed to comments.")
  | Some { Wire_board.closed_by = None; _ } | None -> None

type comment_action = Send_comment | Check_closed_post | Check_post_update | Post_unavailable

let comment_action ~post_id t =
  let thread =
    if Knowledge_state.targets_post ~post_id t then t.active_thread
    else Observed.unreported
  in
  (* A failed read drops the thread value. The old feed alone cannot tell
     us whether a comment was saved or the post closed in the meantime. *)
  match Observed.read_failure thread with
  | Some { retryable = false; _ } -> Post_unavailable
  | Some { retryable = true; _ } -> Check_post_update
  | None ->
      match comment_refusal ~post_id t with
      | Some _ -> Check_closed_post
      | None when Observed.is_loading thread || Observed.is_stale thread -> Check_post_update
      | None -> Send_comment

type board_space_effect =
  | Board_space_toggle_chain of string
  | Board_space_toggle_signal_only

let selected_post_expandable_chain_root t =
  match selected_post t with
  | Some { Wire_board.line = Some { Wire_board.root_id; _ }; _ } ->
      let has_multi =
        List.exists
          (fun (grp : succession_group) ->
            Option.equal String.equal grp.chain_root_id (Some root_id)
            && List.length grp.members > 1)
          (group_succession_chains (filtered_posts t))
      in
      if has_multi then Some root_id else None
  | Some { Wire_board.line = None; _ } | None -> None

let board_space_effect t =
  match selected_post_expandable_chain_root t with
  | Some root_id -> Board_space_toggle_chain root_id
  | None -> Board_space_toggle_signal_only

let index_of_post_id id (posts : Wire_board.board_post list) =
  let rec find i = function
    | [] -> None
    | (p : Wire_board.board_post) :: rest ->
        if String.equal p.id id then Some i else find (i + 1) rest
  in
  find 0 posts

let index_of_chain_root root_id (posts : Wire_board.board_post list) =
  let rec find i = function
    | [] -> None
    | (p : Wire_board.board_post) :: rest -> (
        match chain_root p with
        | Some r when String.equal r root_id -> Some i
        | Some _ | None -> find (i + 1) rest)
  in
  find 0 posts

let reset_thread_view t =
  {
    t with
    Knowledge_state.thread_view = Knowledge_state.Thread_post;
    thread_selected_comment = None;
    thread_comment_jump = None;
    thread_comment_scroll = 0;
  }

(* A filter or a new feed can move the selection without a direction key.
   Do not turn a formerly visible row into a jump outside the feed. *)
let follow_highlight (t : Knowledge_state.t) =
  match Knowledge_state.active_thread_id t with
  | None -> t
  | Some post_id ->
      match selected_post t with
      | Some p when String.equal p.id post_id -> t
      | Some _ | None ->
          reset_thread_view
            { t with active_thread_target = None; active_thread = Observed.unreported;
                     detail_scroll_offset = 0; armed_vote = None }

let toggle_signal_only t =
  {
    t with
    Knowledge_state.board_signal_only = not t.Knowledge_state.board_signal_only;
    board = Observed.invalidate t.Knowledge_state.board;
    armed_vote = None;
    selected_index = 0;
    scroll_offset = 0;
  }
  |> follow_highlight

let set_board_sort board_sort_by t =
  {
    t with
    board_sort_by;
    Knowledge_state.board = Observed.invalidate t.Knowledge_state.board;
    Knowledge_state.armed_vote = None;
    Knowledge_state.selected_index = 0;
    Knowledge_state.scroll_offset = 0;
  }
  |> follow_highlight

let cycle_board_sort t =
  set_board_sort (Wire_board.next_board_sort t.Knowledge_state.board_sort_by) t

let set_board_hearth board_hearth t =
  {
    t with
    board_hearth;
    Knowledge_state.board = Observed.invalidate t.Knowledge_state.board;
    Knowledge_state.armed_vote = None;
    Knowledge_state.selected_index = 0;
    Knowledge_state.scroll_offset = 0;
  }
  |> follow_highlight

let cycle_board_hearth t =
  let names =
    match Observed.to_option t.Knowledge_state.board_hearths with
    | Some hs when hs <> [] ->
        List.map (fun (h : Wire_board.board_hearth_entry) -> h.name) hs
    | Some _ | None -> (
        match Observed.to_option t.Knowledge_state.board with
        | Some f ->
            f.posts
            |> List.filter_map (fun (p : Wire_board.board_post) -> p.hearth)
            |> List.filter (fun s -> not (String.equal (String.trim s) ""))
            |> Text_util.unique_strings
        | None -> [])
  in
  let options = None :: List.map Option.some names in
  let rec find_next = function
    | [] -> None
    | [ _ ] -> None
    | cur :: next :: rest ->
        if Option.equal String.equal cur t.Knowledge_state.board_hearth then next
        else find_next (next :: rest)
  in
  set_board_hearth (find_next options) t

let max_comment_depth = 4

let order_comments_threaded (comments : Wire_board.board_comment list) :
    Knowledge_state.threaded_comment list =
  let by_id : (string, Wire_board.board_comment) Hashtbl.t =
    Hashtbl.create (max 8 (List.length comments))
  in
  List.iter
    (fun (c : Wire_board.board_comment) -> Hashtbl.replace by_id c.id c)
    comments;
  let cmp_comment (a : Wire_board.board_comment)
      (b : Wire_board.board_comment) =
    let tc = Float.compare a.created_at_unix b.created_at_unix in
    if tc <> 0 then tc else String.compare a.id b.id
  in
  let children_tbl : (string, Wire_board.board_comment list) Hashtbl.t =
    Hashtbl.create (max 8 (List.length comments))
  in
  let roots = ref [] in
  List.iter
    (fun (c : Wire_board.board_comment) ->
      match c.parent_id with
      | Some pid when Hashtbl.mem by_id pid && not (String.equal pid c.id) ->
          let prev =
            match Hashtbl.find_opt children_tbl pid with
            | Some xs -> xs
            | None -> []
          in
          Hashtbl.replace children_tbl pid (c :: prev)
      | Some _ | None -> roots := c :: !roots)
    comments;
  let visited = Hashtbl.create (max 8 (List.length comments)) in
  let out = ref [] in
  let rec emit ~depth (c : Wire_board.board_comment) =
    if not (Hashtbl.mem visited c.id) then begin
      Hashtbl.add visited c.id ();
      let d = min max_comment_depth depth in
      out := { Knowledge_state.comment = c; depth = d; is_reply = depth > 0 } :: !out;
      let kids =
        match Hashtbl.find_opt children_tbl c.id with
        | Some xs -> List.sort cmp_comment xs
        | None -> []
      in
      List.iter (emit ~depth:(depth + 1)) kids
    end
  in
  List.iter (emit ~depth:0) (List.sort cmp_comment !roots);
  (* Any remaining comments belonged to a parent_id cycle: promote safely. *)
  List.iter
    (fun (c : Wire_board.board_comment) ->
      if not (Hashtbl.mem visited c.id) then emit ~depth:0 c)
    (List.sort cmp_comment comments);
  List.rev !out

let thread_comments ~post_id t =
  match Observed.to_option t.Knowledge_state.active_thread with
  | Some (post, comments) when String.equal post.id post_id ->
      order_comments_threaded comments
  | Some _ | None -> []

let comment_index selected comments =
  match selected with
  | None -> Some 0
  | Some id ->
      List.find_index (fun tc -> String.equal tc.Knowledge_state.comment.id id) comments

let selected_thread_comment_at ~post_id t =
  match t.Knowledge_state.thread_view with
  | Knowledge_state.Thread_post -> None
  | Knowledge_state.Thread_comments -> (
      match t.Knowledge_state.thread_comment_jump with
      | Some
          ( Knowledge_state.Comment_jump_pending { post_id = jp; _ }
          | Knowledge_state.Comment_jump_missing { post_id = jp; _ } )
        when String.equal jp post_id ->
          None
      | Some
          ( Knowledge_state.Comment_jump_pending _
          | Knowledge_state.Comment_jump_missing _ )
      | None ->
          let comments = thread_comments ~post_id t in
          Option.bind (comment_index t.Knowledge_state.thread_selected_comment comments)
            (fun i ->
              Option.map (fun comment -> (i, comment)) (List.nth_opt comments i)))

let selected_thread_comment ~post_id t =
  Option.map snd (selected_thread_comment_at ~post_id t)

(* The comment the reader is on: the chosen one, or the first while the reader
   is open. A person who still reads the post is on none, so [>] opens the
   first one after a re-read too. *)
let thread_comment_id ~post_id t =
  match t.Knowledge_state.thread_selected_comment, t.Knowledge_state.thread_view with
  | (Some _ as id), (Knowledge_state.Thread_post | Knowledge_state.Thread_comments) -> id
  | None, Knowledge_state.Thread_post -> None
  | None, Knowledge_state.Thread_comments ->
      Option.map (fun tc -> tc.Knowledge_state.comment.id)
        (List.nth_opt (thread_comments ~post_id t) 0)

let toggle_thread_view t =
  let thread_view =
    match t.Knowledge_state.thread_view with
    | Knowledge_state.Thread_post -> Knowledge_state.Thread_comments
    | Knowledge_state.Thread_comments -> Knowledge_state.Thread_post
  in
  {
    t with
    thread_view;
    Knowledge_state.thread_comment_jump = None;
    armed_vote = None;
  }

let step_thread_comment ~post_id ~delta t =
  let comments = thread_comments ~post_id t in
  let next =
    {
      t with
      Knowledge_state.thread_view = Knowledge_state.Thread_comments;
      thread_comment_jump = None;
      armed_vote = None;
    }
  in
  if List.is_empty comments then next
  else
    let last = List.length comments - 1 in
    let from_unselected =
      match t.Knowledge_state.thread_view, t.Knowledge_state.thread_selected_comment with
      | Knowledge_state.Thread_post, None -> true
      | Knowledge_state.Thread_comments, None -> (
          match t.Knowledge_state.thread_comment_jump with
          | Some
              ( Knowledge_state.Comment_jump_missing _
              | Knowledge_state.Comment_jump_pending _ ) ->
              true
          | None -> false)
      | (Knowledge_state.Thread_post | Knowledge_state.Thread_comments), Some _ ->
          false
    in
    let index =
      if from_unselected then if delta < 0 then last else 0
      else
        Option.value (comment_index t.Knowledge_state.thread_selected_comment comments) ~default:0
        + delta
    in
    let thread_selected_comment =
      Option.map (fun tc -> tc.Knowledge_state.comment.id)
        (List.nth_opt comments (Int.max 0 (Int.min last index)))
    in
    let thread_comment_scroll =
      if Option.equal String.equal thread_selected_comment (thread_comment_id ~post_id t)
      then t.Knowledge_state.thread_comment_scroll
      else 0
    in
    { next with Knowledge_state.thread_selected_comment; thread_comment_scroll }

let restore_thread_comment ~post_id ~previous current =
  let same_thread =
    Knowledge_state.targets_post ~post_id previous
  in
  let loaded_comments = thread_comments ~post_id current in
  let has_comment id =
    List.exists
      (fun tc -> String.equal tc.Knowledge_state.comment.id id)
      loaded_comments
  in
  let thread_selected_comment, thread_comment_jump =
    if not same_thread then (None, None)
    else
      match previous.Knowledge_state.thread_comment_jump with
      | Some
          ( Knowledge_state.Comment_jump_pending { post_id = jp; comment_id = jc }
          | Knowledge_state.Comment_jump_missing { post_id = jp; comment_id = jc } )
        when String.equal jp post_id ->
          if has_comment jc then (Some jc, None)
          else (None, Some (Knowledge_state.Comment_jump_missing { post_id = jp; comment_id = jc }))
      | Some
          ( Knowledge_state.Comment_jump_pending _
          | Knowledge_state.Comment_jump_missing _ )
      | None -> (
          match thread_comment_id ~post_id previous with
          | Some id when has_comment id -> (Some id, None)
          | Some _ | None -> (None, None))
  in
  let thread_comment_scroll =
    if Option.is_some thread_selected_comment then previous.Knowledge_state.thread_comment_scroll
    else 0
  in
  let armed_vote = if same_thread then previous.Knowledge_state.armed_vote else None in
  {
    current with
    Knowledge_state.thread_selected_comment;
    thread_comment_jump;
    thread_comment_scroll;
    armed_vote;
  }

let equal_vote_dir a b =
  match a, b with
  | `Up, `Up | `Down, `Down -> true
  | `Up, `Down | `Down, `Up -> false

let press_vote ~target ~dir t =
  match t.Knowledge_state.armed_vote with
  | Some (prev_target, prev_dir)
    when Knowledge_state.equal_vote_target prev_target target && equal_vote_dir prev_dir dir ->
      `Confirmed { t with Knowledge_state.armed_vote = None }
  | Some _ | None -> `Armed { t with Knowledge_state.armed_vote = Some (target, dir) }

let clear_armed_vote t =
  match t.Knowledge_state.armed_vote with None -> t | Some _ -> { t with Knowledge_state.armed_vote = None }

let toggle_succession_chain ~root_id t =
  let prev_post = selected_post t in
  let expanded_succession_chains =
    if Knowledge_state.String_set.mem root_id t.Knowledge_state.expanded_succession_chains then
      Knowledge_state.String_set.remove root_id t.Knowledge_state.expanded_succession_chains
    else Knowledge_state.String_set.add root_id t.Knowledge_state.expanded_succession_chains
  in
  let next = { t with Knowledge_state.expanded_succession_chains } in
  let display = board_display_posts next in
  let len = List.length display in
  let selected_index =
    match prev_post with
    | None -> Text_util.clamp_index len next.Knowledge_state.selected_index
    | Some p -> (
        match index_of_post_id p.id display with
        | Some idx -> idx
        | None -> (
            let shown_root = Option.value (chain_root p) ~default:root_id in
            match index_of_chain_root shown_root display with
            | Some idx -> idx
            | None -> Text_util.clamp_index len next.Knowledge_state.selected_index))
  in
  let header_row, vis_row = board_row next ~selected_index in
  let scroll_offset =
    Store_scroll.adjust_grouped_scroll ~scroll:next.Knowledge_state.scroll_offset ~header_row vis_row
  in
  let next = { next with Knowledge_state.selected_index; scroll_offset } in
  match prev_post with
  | Some p when Option.is_none (index_of_post_id p.id display) -> follow_highlight next
  | None | Some _ -> next

let board_filter (t : Knowledge_state.t) =
  {
    Wire_board.Feed_filter.sort_by = t.board_sort_by;
    hearth = t.board_hearth;
    signal_only = t.board_signal_only;
  }

let apply_board ~observed_at feed t =
  (* Keep the row the reader was on. An uncached jump target comes first, so a
     feed that now lists it selects its row and the detail keeps showing it;
     the list selection is the fallback. *)
  let next =
    { t with Knowledge_state.board = Observed.settle (Observed.answer ~observed_at feed) t.Knowledge_state.board }
  in
  if not (Nav.equal_knowledge_tab next.Knowledge_state.active_tab Nav.Knowledge_board) then next
  else
    let jump = uncached_thread_target t in
    let prev_ids =
      List.filter_map Fun.id
        [ jump; Option.map (fun (p : Wire_board.board_post) -> p.id) (selected_post t) ]
    in
    let posts = filtered_posts next in
    let groups = group_succession_chains posts in
    (* Keep an open thread visible if the new feed folds it behind a later
       post. A mere list selection still follows the lead of its chain. *)
    let next =
      match prev_ids, Knowledge_state.active_thread_id t with
      | id :: _, Some active when String.equal id active ->
          let hidden_in (group : succession_group) =
            if String.equal group.lead.id id then None
            else Option.bind (index_of_post_id id group.members) (fun _ -> group.chain_root_id)
          in
          (match List.find_map hidden_in groups with
           | Some root_id -> expand_chain ~root_id next
           | None -> next)
      | ([], _) | (_ :: _, _) -> next
    in
    let display = displayed groups next in
    let len = List.length display in
    (* A post closed for a later one is folded into their line. Its row is then
       the one of the line. *)
    let index_of_line_with id =
      let listed =
        List.find_opt
          (fun (p : Wire_board.board_post) -> String.equal p.id id)
          posts
      in
      Option.bind (Option.bind listed chain_root) (fun root ->
          index_of_chain_root root display)
    in
    let selected_index =
      match List.find_map (fun id -> index_of_post_id id display) prev_ids with
      | Some idx -> idx
      | None -> (
          match List.find_map index_of_line_with prev_ids with
          | Some idx -> idx
          | None -> Text_util.clamp_index len next.Knowledge_state.selected_index)
    in
    let header_row, vis_row = board_row next ~selected_index in
    let scroll_offset =
      Store_scroll.adjust_grouped_scroll ~scroll:next.Knowledge_state.scroll_offset ~header_row vis_row
    in
    let next = { next with Knowledge_state.selected_index; scroll_offset } in
    match jump with
    | Some id when Option.is_some (index_of_post_id id display) ->
        { next with active_thread_target = Some (Knowledge_state.Listed_post id) }
    | Some _ -> next
    | None -> follow_highlight next

let apply_board_hearths ~observed_at hearths t =
  {
    t with
    Knowledge_state.board_hearths =
      Observed.settle (Observed.answer ~observed_at hearths) t.Knowledge_state.board_hearths;
  }

let apply_thread ~observed_at (((p : Wire_board.board_post), _) as thread) t =
  {
    t with
    Knowledge_state.active_thread = Observed.settle (Observed.answer ~observed_at thread) t.Knowledge_state.active_thread;
    active_thread_target = Some (target_for t p.Wire_board.id);
    thread_selected_comment = None;
    thread_comment_jump = None;
    armed_vote = None;
  }

let mark_thread_loading ?(force = false) ~post_id ~read t =
  let keep_existing =
    (not force)
    &&
    match t.Knowledge_state.active_thread with
    | Observed.Value { data = tp, _; _ } -> String.equal tp.id post_id
    | Observed.Failed { retryable = false; _ }
    | Observed.Loading _ ->
        Knowledge_state.targets_post ~post_id t
    | Observed.Absent
    | Observed.Unreported
    | Observed.Failed { retryable = true; _ } ->
        false
  in
  if keep_existing then t
  else
    let same_thread = Knowledge_state.targets_post ~post_id t in
    {
      t with
      (* Another thread's answer, a failure worth retrying, or a forced
         re-read: the thread starts from no answer, as before. *)
      Knowledge_state.active_thread = Observed.reserve read Observed.unreported;
      active_thread_target = Some (target_for t post_id);
      thread_selected_comment =
        (if same_thread then thread_comment_id ~post_id t else None);
      thread_comment_jump =
        (if same_thread then t.Knowledge_state.thread_comment_jump else None);
      thread_comment_scroll = (if same_thread then t.Knowledge_state.thread_comment_scroll else 0);
      armed_vote = None;
    }

let reserve_thread ~post_id ~read t =
  if Knowledge_state.targets_post ~post_id t then
    { t with Knowledge_state.active_thread = Observed.reserve read t.Knowledge_state.active_thread }
  else if Option.equal String.equal (board_detail_post_id t) (Some post_id) then
    (* The planner's first read of the post on the screen. *)
    mark_thread_loading ~post_id ~read t
  else t

(* The slot holds the read of the thread it targets. A failure for another
   thread starts from no answer. *)
let mark_thread_failed ?target ~at ~reason ~retryable t =
  let same = Option.equal String.equal (Knowledge_state.active_thread_id t) target in
  let active_thread =
    Knowledge_state.settle_failed ~reason ~retryable ~at
      (if same then t.Knowledge_state.active_thread else Observed.unreported)
  in
  (* The thread is read again after a retryable failure, including one a
     notice made retryable, so the comment cursor stays for that answer. *)
  let read_again =
    match active_thread with
    | Observed.Failed failure -> failure.retryable
    | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported -> false
  in
  let thread_selected_comment =
    match target with
    | Some post_id when read_again && same ->
        thread_comment_id ~post_id t
    | Some _ | None -> None
  in
  {
    t with
    active_thread;
    Knowledge_state.active_thread_target = Option.map (target_for t) target;
    thread_selected_comment;
    thread_comment_jump =
      (if read_again && same then t.Knowledge_state.thread_comment_jump else None);
    Knowledge_state.thread_comment_scroll =
      (if Option.is_some thread_selected_comment then t.Knowledge_state.thread_comment_scroll else 0);
    Knowledge_state.armed_vote = None;
  }

let select_post_by_id ~read ~post_id t =
  let base0 = Knowledge_state.set_tab_raw Nav.Knowledge_board t in
  let base1 =
    match Observed.to_option base0.Knowledge_state.board with
    | Some feed -> (
        match
          List.find_opt
            (fun (p : Wire_board.board_post) -> String.equal p.id post_id)
            feed.posts
        with
        | Some p -> (
            let with_chain =
              match chain_root p with
              | Some root_id -> expand_chain ~root_id base0
              | None -> base0
            in
            match index_of_post_id post_id (board_display_posts with_chain) with
            | Some _ -> with_chain
            | None ->
                let cleared_filter = { with_chain with Knowledge_state.filter_query = "" } in
                match
                  index_of_post_id post_id (board_display_posts cleared_filter)
                with
                | Some _ -> cleared_filter
                | None ->
                    let cleared_hearth =
                      { cleared_filter with Knowledge_state.board_hearth = None }
                    in
                    match
                      index_of_post_id post_id
                        (board_display_posts cleared_hearth)
                    with
                    | Some _ -> cleared_hearth
                    | None -> { cleared_hearth with Knowledge_state.board_signal_only = false })
        | None -> base0)
    | None -> base0
  in
  let selected_index, target =
    match index_of_post_id post_id (board_display_posts base1) with
    | Some idx -> idx, Knowledge_state.Listed_post post_id
    | None -> base1.Knowledge_state.selected_index, Knowledge_state.Unlisted_jump post_id
  in
  let header_row, vis_row = board_row base1 ~selected_index in
  let scroll_offset =
    Store_scroll.adjust_grouped_scroll ~scroll:base1.Knowledge_state.scroll_offset ~header_row vis_row
  in
  let next =
    { base1 with Knowledge_state.selected_index; scroll_offset }
    |> reset_thread_view
    |> mark_thread_loading ~post_id ~read
  in
  { next with active_thread_target = Some target }

let hottest_signal_threads t =
  match Observed.to_option t.Knowledge_state.board with
  | None -> []
  | Some feed ->
      feed.posts
      |> List.filter (fun (p : Wire_board.board_post) ->
             Wire_board.is_signal p
             &&
             match p.line with
             | Some line -> Int.equal line.position line.length
             | None -> true)
      |> List.sort
           (fun (a : Wire_board.board_post) (b : Wire_board.board_post)
            ->
             let sa = (a.comment_count * 3) + a.score in
             let sb = (b.comment_count * 3) + b.score in
             if sb <> sa then Int.compare sb sa
             else Float.compare b.created_at_unix a.created_at_unix)

let selected_pulse_thread t =
  let ts = hottest_signal_threads t in
  List.nth_opt ts (Text_util.clamp_index (List.length ts) t.Knowledge_state.pulse_thread_index)

let move_pulse_thread ~delta t =
  let len = List.length (hottest_signal_threads t) in
  let pulse_thread_index = Text_util.clamp_index len (t.Knowledge_state.pulse_thread_index + delta) in
  { t with Knowledge_state.pulse_thread_index }

let wrapped_comment_lines_count ~theme ~width ?max_body_lines
    (threaded : Knowledge_state.threaded_comment list) =
  List.fold_left
    (fun acc (tc : Knowledge_state.threaded_comment) ->
      let wrap_w = Int.max 8 (width - (tc.Knowledge_state.depth * 2)) in
      let n_raw =
        List.length
          (Masc_tui_ui.Markdown.render_lines ~width:wrap_w ~theme
             tc.Knowledge_state.comment.body)
      in
      let body_n =
        let base = Int.max 1 n_raw in
        match max_body_lines with Some cap -> Int.min cap base | None -> base
      in
      acc + 1 + body_n)
    0 threaded
