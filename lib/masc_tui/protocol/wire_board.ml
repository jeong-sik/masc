open Result.Syntax
open Masc_tui_core
open Json_decode_fields
module G = Board_posts_graphql_t

type board_sort = G.board_sort_order =
  | Sort_hot
  | Sort_trending
  | Sort_recent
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

let board_list_path { Feed_filter.sort_by; hearth; signal_only } ~limit =
  Board_posts_graphql_query.get_path ~first:limit ~sort_by ~hearth
    ~exclude_system:signal_only

let board_post_path ~post_id = Board_post_graphql_query.get_path ~id:post_id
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

type board_attachment =
  | Given of Wire_attachment.t
  | Not_given of { attachment_id : string; detail : string }

type board_line = {
  root_id : string;
  position : int;
  length : int;
}

type board_reactions =
  | Reactions of string
  | Reactions_unread

type author_version = { node_id : string; revision : string }

type board_post_extras = {
  audience_label : string option;
  author_version : author_version option;
  closed_by : string option;
  closed_summary : string option;
  closed_successor : string option;
  flair_label : string option;
  reactions : board_reactions option;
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
  line : board_line option;
  extras : board_post_extras option;
  pinned : bool;
  attachments : board_attachment list;
  typed_media : board_typed_media list;
}

let is_signal post =
  match post.post_kind with
  | Some System_post -> false
  | Some (Human_post | Automation_post) | None -> true

type board_comment = {
  id : string;
  parent_id : string option;
  author : string;
  author_karma : int Observed.t;
  body : string;
  audience_label : string option;
  created_at_unix : float;
  score : int;
  attachments : board_attachment list;
}

let given_attachments attachments =
  List.filter_map
    (function Given attachment -> Some attachment | Not_given _ -> None)
    attachments

type board_source =
  | Source_posts
  | Source_comments
  | Source_votes
  | Source_reactions

type board_feed = {
  posts : board_post list;
  has_more : bool;
  unreadable_sources : board_source list;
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

let typed_media (media : G.board_post_media) =
  let kind, name, source, bytes =
    match media with
    | G.BoardPostMediaArtifact { kind; name; sha256; bytes } ->
        let short = String.sub sha256 0 (Int.min 12 (String.length sha256)) in
        (kind, name, "sha256:" ^ short, Some bytes)
    | G.BoardPostMediaUrl { kind; name; url } -> (kind, name, url, None)
  in
  let label = Option.value (board_opt_nonblank_str name) ~default:source in
  match kind with
  | G.Post_audio -> Some { media_kind = Media_audio; label; bytes }
  | G.Post_midi -> Some { media_kind = Media_midi; label; bytes }
  | G.Post_image | G.Post_video | G.Post_youtube | G.Post_external_link
  | G.Post_file | G.Post_score ->
      None

let decode_given_attachment (att : G.board_attachment) =
  let* attachment_id =
    board_nonblank_str ~field:"attachmentId" att.attachment_id
  in
  let* bytes = board_nonneg_int ~field:"bytes" att.bytes in
  let* width = board_opt_nonneg_int ~field:"width" att.width in
  let* height = board_opt_nonneg_int ~field:"height" att.height in
  let kind =
    match att.kind with
    | G.Media_image -> Wire_attachment.Kind_image
    | G.Media_audio -> Wire_attachment.Kind_audio
    | G.Media_video -> Wire_attachment.Kind_video
    | G.Media_document -> Wire_attachment.Kind_document
  in
  let origin =
    match att.origin with
    | G.Origin_user_upload -> "user_upload"
    | G.Origin_tool_capture -> "tool_capture"
    | G.Origin_model_generated -> "model_generated"
    | G.Origin_connector_inbound -> "connector_inbound"
  in
  Ok
    {
      Wire_attachment.id = attachment_id;
      attachment_id;
      sha256 = board_opt_nonblank_str (Some att.sha256);
      url =
        Option.value
          (board_opt_nonblank_str (Some att.url))
          ~default:(Wire_attachment.attachment_path attachment_id);
      mime_type =
        Option.value
          (board_opt_nonblank_str (Some att.mime_type))
          ~default:"application/octet-stream";
      kind;
      bytes;
      width;
      height;
      filename = board_opt_nonblank_str att.filename;
      origin = Some origin;
      retention = board_opt_nonblank_str (Some att.retention);
    }

let decode_attachment = function
  | G.Attachment att ->
      let+ attachment = decode_given_attachment att in
      Given attachment
  | G.AttachmentUnavailable { attachment_id; detail } ->
      Ok (Not_given { attachment_id; detail })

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

let audience_label = function
  | None | Some (G.BoardAudienceDiscoverable _) -> None
  | Some (G.BoardAudienceTargets { targets }) -> format_audience_targets targets
  | Some (G.BoardAudienceBroadcast _) -> Some "@all"
  | Some (G.BoardAudienceThreadParticipants _) -> Some "@thread"

let post_extras ~closed_successor ~author_version (row : G.board_post) =
  let audience_label = audience_label row.audience in
  let* closed_by, closed_summary =
    match row.closed with
    | None -> Ok (None, None)
    | Some { G.closed_by; summary } ->
        let* actor = board_nonblank_str ~field:"closedBy" closed_by in
        Ok (Some actor, board_opt_nonblank_str summary)
  in
  let flair_label =
    Option.bind row.flair (fun { G.name; emoji; label } ->
        format_flair_label ~name ~emoji ~label)
  in
  let reactions =
    match row.reactions with
    | None -> Some Reactions_unread
    | Some rows ->
        List.map (fun { G.emoji; count } -> (emoji, count)) rows
        |> format_reaction_summary
        |> Option.map (fun chips -> Reactions chips)
  in
  if
    Option.is_none audience_label
    && Option.is_none author_version
    && Option.is_none closed_by
    && Option.is_none closed_successor
    && Option.is_none flair_label
    && Option.is_none reactions
  then Ok None
  else
    Ok (Some
      {
        audience_label;
        author_version;
        closed_by;
        closed_summary;
        closed_successor;
        flair_label;
        reactions;
      })

let author_karma ~observed_at credits = function
  | [] -> Observed.known ~observed_at credits
  | _ :: _ ->
      Observed.failed ~reason:"the Board could not read all posts, comments or votes"
        ~retryable:true ~at:observed_at

let decode_post ~observed_at ~line ?closed_successor ?author_version (row : G.board_post) =
  let* id = board_nonblank_str ~field:"postId" row.post_id in
  let* author = board_nonblank_str ~field:"author" row.author in
  let* created_at_unix =
    board_finite_float ~field:"createdAt" row.created_at
  in
  let* updated_at_unix =
    board_finite_float ~field:"updatedAt" row.updated_at
  in
  let* comment_count = board_nonneg_int ~field:"replyCount" row.reply_count in
  let* extras = post_extras ~closed_successor ~author_version row in
  let* attachments =
    decode_list "attachments" decode_attachment row.attachments
  in
  let post_kind =
    match row.post_kind with
    | G.Kind_human -> Human_post
    | G.Kind_automation -> Automation_post
    | G.Kind_system -> System_post
  in
  let visibility =
    match row.visibility with
    | G.Vis_public -> Vis_public
    | G.Vis_unlisted -> Vis_unlisted
    | G.Vis_internal -> Vis_internal
    | G.Vis_direct -> Vis_direct
  in
  Ok
    {
      id;
      title = row.title;
      body = row.body;
      author;
      hearth = board_opt_nonblank_str row.hearth;
      post_kind = Some post_kind;
      visibility = Some visibility;
      created_at_unix;
      updated_at_unix = Some updated_at_unix;
      score = row.votes;
      comment_count;
      author_karma =
        author_karma ~observed_at row.author_karma row.unreadable_karma_sources;
      line;
      extras;
      pinned = row.pinned;
      attachments;
      typed_media = List.filter_map typed_media row.media;
    }

let decode_comment ~observed_at (row : G.board_comment) =
  let* id = board_nonblank_str ~field:"commentId" row.comment_id in
  let* author = board_nonblank_str ~field:"author" row.author in
  let* created_at_unix =
    board_finite_float ~field:"createdAt" row.created_at
  in
  let* attachments =
    decode_list "attachments" decode_attachment row.attachments
  in
  Ok
    {
      id;
      parent_id =
        Option.map
          (fun (parent : G.board_comment_reference) -> parent.comment_id)
          row.parent;
      author;
      author_karma =
        author_karma ~observed_at row.author_karma row.unreadable_karma_sources;
      body = row.content;
      audience_label = audience_label row.audience;
      created_at_unix;
      score = row.votes;
      attachments;
    }

let read_answer name of_string json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  match of_string (Yojson.Safe.to_string data) with
  | answer -> Ok answer
  | exception Atdgen_runtime.Oj_run.Error msg ->
      Error (Printf.sprintf "%s GraphQL decode failed: %s" name msg)
  | exception Yojson.Json_error msg ->
      Error (Printf.sprintf "%s GraphQL JSON error: %s" name msg)

(* The posts of one line, latest first. *)
let decode_line ~observed_at ({ latest; predecessors } : G.board_post_line) =
  let rows = latest :: predecessors in
  let length = List.length rows in
  let root_id =
    List.fold_left
      (fun _ (row : G.board_post) -> row.post_id)
      latest.post_id predecessors
  in
  let line position =
    if length > 1 then Some { root_id; position; length } else None
  in
  List.mapi (fun index row -> (line (length - index), row)) rows
  |> decode_list "line" (fun (line, row) -> decode_post ~observed_at ~line row)

let unreadable_source = function
  | G.Source_posts -> Source_posts
  | G.Source_comments -> Source_comments
  | G.Source_votes -> Source_votes
  | G.Source_reactions -> Source_reactions

let decode_board_feed ~observed_at json =
  let* (root : G.query_root) =
    read_answer "boardPosts" Board_posts_graphql_j.query_root_of_string json
  in
  let page = root.board_posts in
  let* lines =
    decode_list "boardPosts"
      (fun (edge : G.board_post_edge) -> decode_line ~observed_at edge.node)
      page.edges
  in
  Ok
    {
      posts = List.concat lines;
      has_more = page.page_info.has_next_page;
      unreadable_sources = List.map unreadable_source page.unreadable_sources;
    }

let decode_board_thread ~observed_at json =
  let* (root : G.board_post_query_root) =
    read_answer "boardPost" Board_posts_graphql_j.board_post_query_root_of_string
      json
  in
  match root.board_post with
  | G.BoardPostNotFound { post_id } ->
      Error (Printf.sprintf "board post %S not found" post_id)
  | G.BoardPostUnavailable { detail } ->
      Error ("board post unavailable: " ^ detail)
  | G.BoardPost { post; id; author_revision; predecessors; successor; comments } ->
      let* author_version =
        match author_revision with
        | None -> Ok None
        | Some revision ->
            let* revision = board_nonblank_str ~field:"authorRevision" revision in
            let* node_id = board_nonblank_str ~field:"id" id in
            Ok (Some { node_id; revision })
      in
      (* The answer counts the posts before this one. Where another follows it,
         the length of the line is not known here. *)
      let line =
        match predecessors, successor with
        | [], _ | _ :: _, Some _ -> None
        | nearest :: rest, None ->
            let oldest = List.fold_left (fun _ earlier -> earlier) nearest rest in
            let length = List.length predecessors + 1 in
            Some { root_id = oldest.post_id; position = length; length }
      in
      let closed_successor =
        Option.map (fun (later : G.board_later_post) -> later.title) successor
      in
      let* post = decode_post ~observed_at ~line ?closed_successor ?author_version post in
      let* comments =
        decode_list "comments"
          (fun (edge : G.board_comment_edge) -> decode_comment ~observed_at edge.node)
          comments.edges
      in
      Ok (post, comments)

type author_change =
  | Edit_post of { title : string; body : string }
  | Close_post of { summary : string; successor : string option }
  | Reopen_post

type author_receipt =
  | Post_saved of { unresolved_recipients : string list }
  | Post_saved_without_readback
  | Post_refused of string

let author_body (version : author_version) change =
  let post_id = version.node_id and expected_author_revision = version.revision in
  match change with
  | Edit_post { title; body } ->
      Edit_board_post_graphql_mutation.post_body ~post_id ~expected_author_revision
        ~title ~body
  | Close_post { summary; successor } ->
      Close_board_post_graphql_mutation.post_body ~post_id ~expected_author_revision
        ~successor_post_id:successor ~summary
  | Reopen_post ->
      Reopen_board_post_graphql_mutation.post_body ~post_id ~expected_author_revision

let decode_author_change (version : author_version) change json =
  let module J = Board_posts_graphql_j in
  let saved (post : G.board_node) unresolved_recipients =
    if String.equal post.id version.node_id then Ok (Post_saved { unresolved_recipients })
    else Error "Board write answered for a different post"
  in
  let closure = function
    | G.BoardWriteFailed { detail } -> Ok (Post_refused detail)
    | G.BoardEntryWritten { entry = Some post } -> saved post []
    (* The change is durable even if the server cannot read the row back. *)
    | G.BoardEntryWritten { entry = None } -> Ok Post_saved_without_readback
  in
  match change with
  | Close_post _ ->
      let* root = read_answer "closeBoardPost" J.close_board_post_mutation_root_of_string json in
      closure root.close_board_post
  | Reopen_post ->
      let* root = read_answer "reopenBoardPost" J.reopen_board_post_mutation_root_of_string json in
      closure root.reopen_board_post
  | Edit_post _ ->
      let* root = read_answer "editBoardPost" J.edit_board_post_mutation_root_of_string json in
      (match root.edit_board_post with
       | G.EditFailed { detail } -> Ok (Post_refused detail)
       | G.BoardPostEdited { post; unresolved_recipients } -> saved post unresolved_recipients)

module Direct = struct
  module J = Board_posts_graphql_j

  type draft = { title : string; body : string; hearth : string option }
  type checked = { draft : draft; targets : string list }
  type submission = { id : string; checked : checked }
  type request = Preview of draft | Publish of submission | Recover of submission
  type preview = Readers of checked | Unavailable of string
  type receipt = Created of string | Unconfirmed of string | Refused of string

  let new_submission checked = { id = Random_id.uuid_v7 (); checked }

  let submission_body mode { id; checked = { draft = { title; body; hearth }; targets } } =
    let submission : G.board_direct_submission_input = { id; mode } in
    Create_direct_board_post_graphql_mutation.post_body ~body ~title
      ~hearth ~confirmed_targets:targets ~submission

  let post_body = function
    | Preview { title; body; hearth = _ } ->
        (* An unpublished title and body must not travel in a GET URL. *)
        let module Q = Board_direct_recipients_graphql_query in
        `Assoc
          [ "query", `String Q.compact_query
          ; "operationName", `String Q.operation_name
          ; "variables", `Assoc [ "body", `String body; "title", `String title ]
          ]
    | Publish submission -> submission_body G.PublishDirect submission
    | Recover submission -> submission_body G.RecoverDirect submission

  let decode_preview draft json =
    let* root = read_answer "boardDirectRecipients"
        J.board_direct_recipients_query_root_of_string json in
    match root.board_direct_recipients with
    | G.UnknownReaders { detail } -> Ok (Unavailable detail)
    | G.NamedReaders { targets } ->
        let invalid name =
          String.equal name "" || not (String.equal name (String.trim name))
        in
        if List.is_empty targets || List.exists invalid targets then
          Error "Board returned an empty or invalid recipient"
        else Ok (Readers { draft; targets })

  let decode_receipt json =
    let* root = read_answer "createDirectBoardPost"
        J.create_direct_board_post_mutation_root_of_string json in
    match root.create_direct_board_post with
    | G.CreatedDirect { post = { post_id } } ->
        let* id = board_nonblank_str ~field:"postId" post_id in
        Ok (Created id)
    | G.UnconfirmedDirect { detail } -> Ok (Unconfirmed detail)
    | G.RefusedDirect { detail } -> Ok (Refused detail)
end

type board_hearth_entry = {
  name : string;
  count : int;
}

let decode_board_hearth_entry (row : Board_hearths_graphql_t.board_hearth) =
  let name = String.trim row.name in
  if String.equal name "" then Error "name must not be blank"
  else if row.count < 0 then Error "count must not be negative"
  else Ok { name; count = row.count }

let decode_board_hearths json =
  let* (root : Board_hearths_graphql_t.query_root) =
    read_answer "boardHearths" Board_hearths_graphql_j.query_root_of_string json
  in
  decode_list "boardHearths" decode_board_hearth_entry root.board_hearths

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
