open Result.Syntax
open Masc_tui_core
open Json_decode_fields
open Wire_common

let board_sort_order_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "hot" -> Board_posts_graphql_t.Sort_hot
  | "trending" -> Board_posts_graphql_t.Sort_trending
  | "updated" -> Board_posts_graphql_t.Sort_updated
  | "discussed" -> Board_posts_graphql_t.Sort_discussed
  | "recent" | _ -> Board_posts_graphql_t.Sort_recent

let board_sort_order_to_string = function
  | Board_posts_graphql_t.Sort_hot -> "hot"
  | Board_posts_graphql_t.Sort_trending -> "trending"
  | Board_posts_graphql_t.Sort_recent -> "recent"
  | Board_posts_graphql_t.Sort_updated -> "updated"
  | Board_posts_graphql_t.Sort_discussed -> "discussed"

let board_list_path ?(sort_by = "recent") ?hearth ?(signal_only = true) ?limit
    ?offset () =
  let hearth =
    match hearth with
    | Some h ->
        let trimmed = String.trim h in
        if String.equal trimmed "" then None else Some trimmed
    | None -> None
  in
  Board_posts_graphql_query.get_path
    ~sort_by:(board_sort_order_of_string sort_by)
    ~hearth ~signal_only ~exclude_system:signal_only
    ~limit:(Option.map (max 1) limit)
    ~offset:(Option.map (max 0) offset)

let board_post_path ~post_id ?comment_offset ?comment_limit () =
  Board_post_graphql_query.get_path ~id:post_id
    ~comment_offset:(Option.map (max 0) comment_offset)
    ~comment_limit:(Option.map (max 1) comment_limit)

let board_hearths_path = Board_hearths_graphql_query.get_path
let board_comment_path = "/api/v1/tools/masc_board_comment"
let board_vote_path = "/api/v1/tools/masc_board_vote"
let board_comment_vote_path = "/api/v1/tools/masc_board_comment_vote"
let board_pin_path = "/api/v1/dashboard/board/pin"
let board_delete_path = "/api/v1/dashboard/board/delete"

type post_kind =
  | Human_post
  | Automation_post
  | System_post

type post_visibility =
  | Vis_public
  | Vis_unlisted
  | Vis_internal
  | Vis_direct

type board_media_kind =
  | Media_audio
  | Media_midi

type board_typed_media = {
  media_kind : board_media_kind;
  label : string;
  bytes : int option;
}

type board_post = {
  id : string;
  title : string;
  body : string;
  author : string;
  hearth : string option;
  post_kind : post_kind option;
  visibility : post_visibility option;
  created_at_unix : float;
  updated_at_unix : float option;
  score : int;
  comment_count : int;
  author_karma : int Observed.t;
  succession_chain_root_id : string option;
  chain_depth : int option;
  is_signal : bool;
  pinned : bool;
  attachments : Wire_attachment.t list;
  typed_media : board_typed_media list;
}

type board_comment = {
  id : string;
  post_id : string;
  parent_id : string option;
  author : string;
  body : string;
  created_at_unix : float;
  score : int;
  attachments : Wire_attachment.t list;
}

type board_feed = {
  posts : board_post list;
  count : int;
  sort_by : string;
  signal_only : bool;
}

let board_nonblank_str ~field raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then
    Error (Printf.sprintf "field %S must not be blank" field)
  else Ok trimmed

let board_opt_nonblank_str = function
  | None -> None
  | Some raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None else Some trimmed

let board_nonneg_int ~field value =
  if value < 0 then
    Error (Printf.sprintf "field %S must not be negative" field)
  else Ok value

let board_opt_nonneg_int ~field = function
  | None -> Ok None
  | Some value ->
      let* checked = board_nonneg_int ~field value in
      Ok (Some checked)

let board_finite_float ~field value =
  if Float.is_finite value then Ok value
  else Error (Printf.sprintf "field %S must be a finite number" field)

(* [masc_board_post]'s typed [attachments] argument is stored under
   [meta.attachments] as [{kind, url | artifact, name?}], not as an
   [AttachmentRef], so it has its own record. *)
let decode_typed_media_entry = function
  | `Assoc fields ->
      let text key =
        match List.assoc_opt key fields with
        | Some (`String s) when not (String.equal (String.trim s) "") -> Some s
        | _ -> None
      in
      let media_kind =
        match text "kind" with
        | Some "audio" -> Some Media_audio
        | Some "midi" -> Some Media_midi
        | _ -> None
      in
      let stored =
        match List.assoc_opt "artifact" fields with
        | Some (`Assoc [ ("_blob", (`Assoc _ as blob)) ]) -> (
            match member "sha256" blob, member "bytes" blob with
            | `String sha256, `Int bytes -> Some (sha256, bytes)
            | _ -> None)
        | _ -> None
      in
      let source =
        match text "url", stored with
        | Some url, None -> Some (url, None)
        | None, Some (sha256, bytes) ->
            let short = String.sub sha256 0 (Int.min 12 (String.length sha256)) in
            Some ("sha256:" ^ short, Some bytes)
        | Some _, Some _ | None, None -> None
      in
      (match media_kind, source with
       | Some media_kind, Some (fallback, bytes) ->
           let label = Option.value (text "name") ~default:fallback in
           Some { media_kind; label; bytes }
       | _ -> None)
  | _ -> None

let decode_typed_media = function
  | Some (`Assoc meta) -> (
      match List.assoc_opt "attachments" meta with
      | Some (`List entries) -> List.filter_map decode_typed_media_entry entries
      | _ -> [])
  | _ -> []

let board_typed_media_of_meta_json ~field = function
  | None -> Ok []
  | Some raw -> (
      try
        match Yojson.Safe.from_string raw with
        | `Null -> Ok []
        | `Assoc _ as obj -> Ok (decode_typed_media (Some obj))
        | bad -> field_type_error field "a JSON object or null" bad
      with Yojson.Json_error msg ->
        Error (Printf.sprintf "%s invalid JSON: %s" field msg))

let make_board_wire_attachment ~prefix ~attachment_id ~sha256 ~url ~mime_type
    ~kind ~bytes ~width ~height ~filename ~origin ~retention =
  let* att_id =
    board_nonblank_str ~field:(prefix ^ ".attachmentId") attachment_id
  in
  let* bytes = board_nonneg_int ~field:(prefix ^ ".bytes") bytes in
  let* width = board_opt_nonneg_int ~field:(prefix ^ ".width") width in
  let* height = board_opt_nonneg_int ~field:(prefix ^ ".height") height in
  let url =
    match board_opt_nonblank_str (Some url) with
    | Some u -> u
    | None -> Wire_attachment.attachment_path att_id
  in
  let mime_type =
    match board_opt_nonblank_str (Some mime_type) with
    | Some m -> m
    | None -> "application/octet-stream"
  in
  Ok
    {
      Wire_attachment.id = att_id;
      attachment_id = att_id;
      sha256 = board_opt_nonblank_str (Some sha256);
      url;
      mime_type;
      kind;
      bytes;
      width;
      height;
      filename = board_opt_nonblank_str filename;
      origin = Some origin;
      retention = board_opt_nonblank_str (Some retention);
    }

let decode_board_posts_attachment
    (att : Board_posts_graphql_t.board_attachment) =
  let kind =
    match att.kind with
    | Board_posts_graphql_t.Media_image -> Wire_attachment.Kind_image
    | Board_posts_graphql_t.Media_audio -> Wire_attachment.Kind_audio
    | Board_posts_graphql_t.Media_video -> Wire_attachment.Kind_video
    | Board_posts_graphql_t.Media_document -> Wire_attachment.Kind_document
  in
  let origin =
    match att.origin with
    | Board_posts_graphql_t.Origin_user_upload -> "user_upload"
    | Board_posts_graphql_t.Origin_tool_capture -> "tool_capture"
    | Board_posts_graphql_t.Origin_model_generated -> "model_generated"
    | Board_posts_graphql_t.Origin_connector_inbound -> "connector_inbound"
  in
  make_board_wire_attachment ~prefix:"boardPosts.posts[].attachments[]"
    ~attachment_id:att.attachment_id ~sha256:att.sha256 ~url:att.url
    ~mime_type:att.mime_type ~kind ~bytes:att.bytes ~width:att.width
    ~height:att.height ~filename:att.filename ~origin ~retention:att.retention

let decode_board_post_attachment ~prefix
    (att : Board_post_graphql_t.board_attachment) =
  let kind =
    match att.kind with
    | Board_post_graphql_t.Media_image -> Wire_attachment.Kind_image
    | Board_post_graphql_t.Media_audio -> Wire_attachment.Kind_audio
    | Board_post_graphql_t.Media_video -> Wire_attachment.Kind_video
    | Board_post_graphql_t.Media_document -> Wire_attachment.Kind_document
  in
  let origin =
    match att.origin with
    | Board_post_graphql_t.Origin_user_upload -> "user_upload"
    | Board_post_graphql_t.Origin_tool_capture -> "tool_capture"
    | Board_post_graphql_t.Origin_model_generated -> "model_generated"
    | Board_post_graphql_t.Origin_connector_inbound -> "connector_inbound"
  in
  make_board_wire_attachment ~prefix ~attachment_id:att.attachment_id
    ~sha256:att.sha256 ~url:att.url ~mime_type:att.mime_type ~kind
    ~bytes:att.bytes ~width:att.width ~height:att.height ~filename:att.filename
    ~origin ~retention:att.retention

let decode_board_posts_row ~observed_at
    (row : Board_posts_graphql_t.board_post) =
  let* id = board_nonblank_str ~field:"boardPosts.posts[].postId" row.post_id in
  let* author =
    board_nonblank_str ~field:"boardPosts.posts[].author" row.author
  in
  let* created_at_unix =
    board_finite_float ~field:"boardPosts.posts[].createdAt" row.created_at
  in
  let* updated_at_unix =
    board_finite_float ~field:"boardPosts.posts[].updatedAt" row.updated_at
  in
  let* comment_count =
    board_nonneg_int ~field:"boardPosts.posts[].replyCount" row.reply_count
  in
  let* chain_depth =
    board_nonneg_int ~field:"boardPosts.posts[].chainDepth" row.chain_depth
  in
  let* attachments =
    decode_list "boardPosts.posts[].attachments" decode_board_posts_attachment
      row.attachments
  in
  let* typed_media =
    board_typed_media_of_meta_json ~field:"boardPosts.posts[].metaJson"
      row.meta_json
  in
  let post_kind =
    match row.post_kind with
    | Board_posts_graphql_t.Kind_human -> Some Human_post
    | Board_posts_graphql_t.Kind_automation -> Some Automation_post
    | Board_posts_graphql_t.Kind_system -> Some System_post
  in
  let visibility =
    match row.visibility with
    | Board_posts_graphql_t.Vis_public -> Some Vis_public
    | Board_posts_graphql_t.Vis_unlisted -> Some Vis_unlisted
    | Board_posts_graphql_t.Vis_internal -> Some Vis_internal
    | Board_posts_graphql_t.Vis_direct -> Some Vis_direct
  in
  Ok
    {
      id;
      title = row.title;
      body = row.body;
      author;
      hearth = board_opt_nonblank_str row.hearth;
      post_kind;
      visibility;
      created_at_unix;
      updated_at_unix = Some updated_at_unix;
      score = row.votes;
      comment_count;
      author_karma = Observed.known ~observed_at row.author_karma;
      succession_chain_root_id =
        board_opt_nonblank_str row.succession_chain_root_id;
      chain_depth = Some chain_depth;
      is_signal = row.is_signal;
      pinned = row.pinned;
      attachments;
      typed_media;
    }

let decode_board_post_row ~observed_at (row : Board_post_graphql_t.board_post) =
  let* id = board_nonblank_str ~field:"boardPost.post.postId" row.post_id in
  let* author = board_nonblank_str ~field:"boardPost.post.author" row.author in
  let* created_at_unix =
    board_finite_float ~field:"boardPost.post.createdAt" row.created_at
  in
  let* updated_at_unix =
    board_finite_float ~field:"boardPost.post.updatedAt" row.updated_at
  in
  let* comment_count =
    board_nonneg_int ~field:"boardPost.post.replyCount" row.reply_count
  in
  let* raw_chain_depth =
    board_nonneg_int ~field:"boardPost.post.chainDepth" row.chain_depth
  in
  let succession_chain_root_id =
    board_opt_nonblank_str row.succession_chain_root_id
  in
  let chain_depth =
    match succession_chain_root_id with
    | Some _ -> Some raw_chain_depth
    | None -> if raw_chain_depth > 0 then Some raw_chain_depth else None
  in
  let* attachments =
    decode_list "boardPost.post.attachments"
      (decode_board_post_attachment ~prefix:"boardPost.post.attachments[]")
      row.attachments
  in
  let* typed_media =
    board_typed_media_of_meta_json ~field:"boardPost.post.metaJson"
      row.meta_json
  in
  let post_kind =
    match row.post_kind with
    | Board_post_graphql_t.Kind_human -> Some Human_post
    | Board_post_graphql_t.Kind_automation -> Some Automation_post
    | Board_post_graphql_t.Kind_system -> Some System_post
  in
  let visibility =
    match row.visibility with
    | Board_post_graphql_t.Vis_public -> Some Vis_public
    | Board_post_graphql_t.Vis_unlisted -> Some Vis_unlisted
    | Board_post_graphql_t.Vis_internal -> Some Vis_internal
    | Board_post_graphql_t.Vis_direct -> Some Vis_direct
  in
  Ok
    {
      id;
      title = row.title;
      body = row.body;
      author;
      hearth = board_opt_nonblank_str row.hearth;
      post_kind;
      visibility;
      created_at_unix;
      updated_at_unix = Some updated_at_unix;
      score = row.votes;
      comment_count;
      author_karma = Observed.known ~observed_at row.author_karma;
      succession_chain_root_id;
      chain_depth;
      is_signal = row.is_signal;
      pinned = row.pinned;
      attachments;
      typed_media;
    }

let decode_board_post_comment (c : Board_post_graphql_t.board_comment) =
  let* id =
    board_nonblank_str ~field:"boardPost.comments[].commentId" c.comment_id
  in
  let* post_id =
    board_nonblank_str ~field:"boardPost.comments[].postId" c.post_id
  in
  let* author =
    board_nonblank_str ~field:"boardPost.comments[].author" c.author
  in
  let* created_at_unix =
    board_finite_float ~field:"boardPost.comments[].createdAt" c.created_at
  in
  let* attachments =
    decode_list "boardPost.comments[].attachments"
      (decode_board_post_attachment
         ~prefix:"boardPost.comments[].attachments[]")
      c.attachments
  in
  Ok
    {
      id;
      post_id;
      parent_id = board_opt_nonblank_str c.parent_id;
      author;
      body = c.content;
      created_at_unix;
      score = c.votes;
      attachments;
    }

let decode_board_posts_root json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  try
    Ok
      (Board_posts_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
  with
  | Atdgen_runtime.Oj_run.Error msg ->
      Error ("boardPosts GraphQL decode failed: " ^ msg)
  | Yojson.Json_error msg ->
      Error ("boardPosts GraphQL JSON error: " ^ msg)

let decode_board_post_found json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Board_post_graphql_t.query_root) =
    try
      Ok
        (Board_post_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("boardPost GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("boardPost GraphQL JSON error: " ^ msg)
  in
  match root.Board_post_graphql_t.board_post with
  | Board_post_graphql_t.BoardPostFound found -> Ok found
  | Board_post_graphql_t.BoardPostNotFound { post_id } ->
      Error (Printf.sprintf "board post %S not found" post_id)
  | Board_post_graphql_t.BoardPostInvalidPage { detail } ->
      Error ("board comment page invalid: " ^ detail)
  | Board_post_graphql_t.BoardPostUnavailable { detail } ->
      Error ("board post unavailable: " ^ detail)

let decode_board_feed ~observed_at json =
  let* root = decode_board_posts_root json in
  let page = root.Board_posts_graphql_t.board_posts in
  let* posts =
    decode_list "boardPosts.posts" (decode_board_posts_row ~observed_at)
      page.posts
  in
  let* count = board_nonneg_int ~field:"boardPosts.count" page.count in
  Ok
    {
      posts;
      count;
      sort_by = board_sort_order_to_string page.sort_by;
      signal_only = page.signal_only;
    }

let decode_board_thread ~observed_at json =
  let* found = decode_board_post_found json in
  let* post = decode_board_post_row ~observed_at found.post in
  let* comments =
    decode_list "boardPost.comments" decode_board_post_comment found.comments
  in
  Ok (post, comments)

type board_post_extras = {
  audience_label : string option;
  closed_by : string option;
  closed_successor_id : string option;
  flair_label : string option;
  reaction_summary : string option;
}

type board_feed_meta = {
  has_more : bool;
  filtered_out_count : int;
  signal_scan_truncated : bool;
  post_extras : (string * board_post_extras) list;
}

type board_comment_page = {
  offset : int;
  returned : int;
  total : int;
  next_offset : int option;
}

type board_thread_meta = {
  post_id : string;
  post_extras : board_post_extras option;
  comment_page : board_comment_page option;
  comment_audiences : (string * string) list;
}

let safe_reaction_token emoji =
  match String.trim emoji with
  | "👍" -> "+1"
  | "👎" -> "-1"
  | "❤️" | "❤" -> "<3"
  | "🔥" -> "fire"
  | "🚀" -> "ship"
  | "👀" -> "eyes"
  | "🎉" -> "tada"
  | "😄" -> ":)"
  | "🤔" -> "?"
  | s ->
      let is_ascii =
        String.length s > 0
        && String.for_all (fun c -> Char.code c >= 33 && Char.code c <= 126) s
      in
      if is_ascii then s else "rx"

let format_audience_targets targets =
  let nonblank =
    List.filter_map
      (fun s ->
        let trimmed = String.trim s in
        if String.equal trimmed "" then None else Some ("@" ^ trimmed))
      targets
  in
  match nonblank with
  | [] -> None
  | _ :: _ -> Some (String.concat ", " nonblank)

let format_flair_label ~name ~emoji ~label =
  match board_opt_nonblank_str (Some label) with
  | Some _ as l -> l
  | None -> (
      match board_opt_nonblank_str (Some name) with
      | Some _ as n -> n
      | None ->
          Option.map safe_reaction_token (board_opt_nonblank_str (Some emoji)))

let format_reaction_summary pairs =
  let chips =
    List.filter_map
      (fun (emoji, count) ->
        match board_opt_nonblank_str (Some emoji) with
        | Some e when count > 0 ->
            Some (Printf.sprintf "%s:%d" (safe_reaction_token e) count)
        | Some _ | None -> None)
      pairs
  in
  match chips with [] -> None | _ :: _ -> Some (String.concat " " chips)

let make_board_post_extras ~audience_label ~closed_by ~closed_successor_id
    ~flair_label ~reaction_summary =
  if
    Option.is_none audience_label
    && Option.is_none closed_by
    && Option.is_none closed_successor_id
    && Option.is_none flair_label
    && Option.is_none reaction_summary
  then None
  else
    Some
      {
        audience_label;
        closed_by;
        closed_successor_id;
        flair_label;
        reaction_summary;
      }

let audience_label_of_posts = function
  | None -> None
  | Some (Board_posts_graphql_t.BoardAudienceTargets { targets }) ->
      format_audience_targets targets
  | Some (Board_posts_graphql_t.BoardAudienceBroadcast _) -> Some "@all"
  | Some (Board_posts_graphql_t.BoardAudienceThreadParticipants _) ->
      Some "@thread"
  | Some (Board_posts_graphql_t.BoardAudienceDiscoverable _) -> None

let audience_label_of_post = function
  | None -> None
  | Some (Board_post_graphql_t.BoardAudienceTargets { targets }) ->
      format_audience_targets targets
  | Some (Board_post_graphql_t.BoardAudienceBroadcast _) -> Some "@all"
  | Some (Board_post_graphql_t.BoardAudienceThreadParticipants _) ->
      Some "@thread"
  | Some (Board_post_graphql_t.BoardAudienceDiscoverable _) -> None

let board_posts_extras_opt (row : Board_posts_graphql_t.board_post) =
  let audience_label = audience_label_of_posts row.audience in
  let closed_by, closed_successor_id =
    match row.closed with
    | Some (cl : Board_posts_graphql_t.board_post_close_state) ->
        ( board_opt_nonblank_str (Some cl.closed_by)
        , board_opt_nonblank_str cl.successor_id )
    | None -> (None, None)
  in
  let flair_label =
    match row.flair with
    | Some (fl : Board_posts_graphql_t.board_flair) ->
        format_flair_label ~name:fl.name ~emoji:fl.emoji ~label:fl.label
    | None -> None
  in
  let reaction_summary =
    format_reaction_summary
      (List.map
         (fun (r : Board_posts_graphql_t.board_reaction_summary) ->
           (r.emoji, r.count))
         row.reactions)
  in
  make_board_post_extras ~audience_label ~closed_by ~closed_successor_id
    ~flair_label ~reaction_summary

let board_post_extras_opt (row : Board_post_graphql_t.board_post) =
  let audience_label = audience_label_of_post row.audience in
  let closed_by, closed_successor_id =
    match row.closed with
    | Some (cl : Board_post_graphql_t.board_post_close_state) ->
        ( board_opt_nonblank_str (Some cl.closed_by)
        , board_opt_nonblank_str cl.successor_id )
    | None -> (None, None)
  in
  let flair_label =
    match row.flair with
    | Some (fl : Board_post_graphql_t.board_flair) ->
        format_flair_label ~name:fl.name ~emoji:fl.emoji ~label:fl.label
    | None -> None
  in
  let reaction_summary =
    format_reaction_summary
      (List.map
         (fun (r : Board_post_graphql_t.board_reaction_summary) ->
           (r.emoji, r.count))
         row.reactions)
  in
  make_board_post_extras ~audience_label ~closed_by ~closed_successor_id
    ~flair_label ~reaction_summary

let decode_board_feed_meta json =
  let* root = decode_board_posts_root json in
  let page = root.Board_posts_graphql_t.board_posts in
  let* filtered_out_count =
    board_nonneg_int ~field:"boardPosts.filteredOutCount"
      page.filtered_out_count
  in
  let post_extras =
    List.filter_map
      (fun (row : Board_posts_graphql_t.board_post) ->
        match board_opt_nonblank_str (Some row.post_id) with
        | Some id ->
            Option.map (fun ex -> (id, ex)) (board_posts_extras_opt row)
        | None -> None)
      page.posts
  in
  Ok
    {
      has_more = page.has_more;
      filtered_out_count;
      signal_scan_truncated = page.signal_scan_truncated;
      post_extras;
    }

let decode_board_thread_meta json =
  let* found = decode_board_post_found json in
  let* post_id =
    board_nonblank_str ~field:"boardPost.post.postId" found.post.post_id
  in
  let post_extras = board_post_extras_opt found.post in
  let cp = found.comment_page in
  let* offset = board_nonneg_int ~field:"boardPost.commentPage.offset" cp.offset in
  let* returned =
    board_nonneg_int ~field:"boardPost.commentPage.returned" cp.returned
  in
  let* total = board_nonneg_int ~field:"boardPost.commentPage.total" cp.total in
  let* next_offset =
    board_opt_nonneg_int ~field:"boardPost.commentPage.nextOffset"
      cp.next_offset
  in
  let comment_page = Some { offset; returned; total; next_offset } in
  let comment_audiences =
    List.filter_map
      (fun (c : Board_post_graphql_t.board_comment) ->
        match board_opt_nonblank_str (Some c.comment_id) with
        | Some cid ->
            Option.map (fun a -> (cid, a)) (audience_label_of_post c.audience)
        | None -> None)
      found.comments
  in
  Ok { post_id; post_extras; comment_page; comment_audiences }

type board_hearth_entry = {
  name : string;
  count : int;
}

let decode_board_hearth_entry (row : Board_hearths_graphql_t.board_hearth) =
  let name = String.trim row.name in
  if String.equal name "" then Error "boardHearths[].name must not be blank"
  else if row.count < 0 then Error "boardHearths[].count must not be negative"
  else Ok { name; count = row.count }

let decode_board_hearths json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Board_hearths_graphql_t.query_root) =
    try
      Ok
        (Board_hearths_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("boardHearths GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("boardHearths GraphQL JSON error: " ^ msg)
  in
  decode_list "boardHearths" decode_board_hearth_entry
    root.Board_hearths_graphql_t.board_hearths

let encode_board_create ~title ~body ?hearth ?(attachment_ids = []) () =
  let base = [ ("title", `String title); ("body", `String body) ] in
  let hearth_field =
    match hearth with
    | Some h when not (String.equal (String.trim h) "") ->
        [ ("hearth", `String (String.trim h)) ]
    | Some _ | None -> []
  in
  let att_ids =
    List.filter_map
      (fun id ->
        let t = String.trim id in
        if String.equal t "" then None else Some (`String t))
      attachment_ids
  in
  let att_field =
    match att_ids with
    | [] -> []
    | xs -> [ ("attachment_ids", `List xs) ]
  in
  `Assoc (base @ hearth_field @ att_field)

let encode_board_comment ~post_id ~content ?parent_id () =
  let base =
    [ ("post_id", `String post_id); ("content", `String content) ]
  in
  let fields =
    match parent_id with
    | Some pid when not (String.equal (String.trim pid) "") ->
        base @ [ ("parent_id", `String (String.trim pid)) ]
    | Some _ | None -> base
  in
  `Assoc fields

let vote_dir_str = function `Up -> "up" | `Down -> "down"

let encode_board_vote ~post_id ~direction =
  `Assoc
    [ ("post_id", `String post_id); ("direction", `String (vote_dir_str direction)) ]

let encode_board_comment_vote ~comment_id ~direction =
  `Assoc
    [
      ("comment_id", `String comment_id);
      ("direction", `String (vote_dir_str direction));
    ]

let encode_board_pin ~post_id ~pinned =
  `Assoc [ ("post_id", `String (String.trim post_id)); ("pinned", `Bool pinned) ]

let encode_board_delete ~post_id =
  `Assoc [ ("post_id", `String (String.trim post_id)) ]

type memory_board_ref = {
  post_id : string;
  comment_id : string option;
}

type board_sort =
  | Sort_recent
  | Sort_hot
  | Sort_trending
  | Sort_updated
  | Sort_discussed

let all_board_sorts =
  [ Sort_recent; Sort_hot; Sort_trending; Sort_updated; Sort_discussed ]

let board_sort_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "recent" -> Some Sort_recent
  | "hot" -> Some Sort_hot
  | "trending" -> Some Sort_trending
  | "updated" -> Some Sort_updated
  | "discussed" -> Some Sort_discussed
  | _ -> None

let board_sort_to_string = function
  | Sort_recent -> "recent"
  | Sort_hot -> "hot"
  | Sort_trending -> "trending"
  | Sort_updated -> "updated"
  | Sort_discussed -> "discussed"

let equal_board_sort a b =
  match (a, b) with
  | Sort_recent, Sort_recent
  | Sort_hot, Sort_hot
  | Sort_trending, Sort_trending
  | Sort_updated, Sort_updated
  | Sort_discussed, Sort_discussed ->
      true
  | Sort_recent, (Sort_hot | Sort_trending | Sort_updated | Sort_discussed)
  | Sort_hot, (Sort_recent | Sort_trending | Sort_updated | Sort_discussed)
  | Sort_trending, (Sort_recent | Sort_hot | Sort_updated | Sort_discussed)
  | Sort_updated, (Sort_recent | Sort_hot | Sort_trending | Sort_discussed)
  | Sort_discussed, (Sort_recent | Sort_hot | Sort_trending | Sort_updated) ->
      false

module Feed_filter = struct
  type t = {
    sort_by : board_sort;
    hearth : string option;
    signal_only : bool;
  }

  let equal a b =
    equal_board_sort a.sort_by b.sort_by
    && Option.equal String.equal a.hearth b.hearth
    && Bool.equal a.signal_only b.signal_only
end

let next_board_sort = function
  | Sort_recent -> Sort_hot
  | Sort_hot -> Sort_trending
  | Sort_trending -> Sort_updated
  | Sort_updated -> Sort_discussed
  | Sort_discussed -> Sort_recent
