open Result.Syntax
module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Relay = Graphql_relay_connection
module Id_map = Map.Make (String)

type authorized = {
  base_path : string;
  reader : Masc_board_handlers.Board_access.reader;
  actor : string;
  charge : int -> (unit, Gql_field_error.t) result;
}

(* Pinning, voting and adding a comment do not change the text an author
   reviewed. A different text or closing decision must invalidate the form,
   even if two writes have the same wall-clock time. *)
let author_revision (post : Board.post) =
  let optional f = function None -> `Null | Some v -> `String (f v) in
  let closure =
    match post.closed with
    | None -> `Null
    | Some c ->
        `List
          [ `String (Board.Agent_id.to_string c.closed_by)
          ; `Float c.closed_at
          ; optional Fun.id c.summary
          ; optional Board.Post_id.to_string c.successor_id
          ]
  in
  let fields =
    [ `String (Board.Post_id.to_string post.id)
    ; `String (Board.Agent_id.to_string post.author)
    ; `String post.title
    ; `String post.body
    ; `Float post.content_updated_at
    ; optional Board.Author_change_id.to_string post.author_change_id
    ; closure
    ]
  in
  Agent_core_sha256.hex (Yojson.Safe.to_string (`List fields))

type attachment_media_kind =
  | Media_image
  | Media_audio
  | Media_video
  | Media_document

let attachment_media_kind_of (kind : Attachment_store.media_kind) :
    attachment_media_kind =
  match kind with
  | Attachment_store.Image -> Media_image
  | Attachment_store.Audio -> Media_audio
  | Attachment_store.Video -> Media_video
  | Attachment_store.Document -> Media_document

type current_vote =
  | Voted_up
  | Voted_down
  | Not_voted

(* What readers did with a post or a comment: the fields of [BoardEntry]. The
   lazy parts are shared by the rows read together, so a query that selects
   none of them does not wait for the Board's write lock. *)
type entry = {
  en_author_karma : (int * Board_dispatch.page_source list) Lazy.t;
  en_votes : int;
  en_current_vote : current_vote option Lazy.t;
      (** [None] when the votes cannot be read. *)
  en_reactions : Board.reaction_summary list option Lazy.t;
      (** [None] when the reactions cannot be read. *)
}

(* What rows say about the reader, each read once for all of [targets]. *)
type marks = {
  mk_votes :
    (Board.reaction_target_type * string ->
     Board.vote_direction option option)
    Lazy.t;
  mk_reactions :
    (Board.reaction_target_type * string ->
     Board.reaction_summary list option)
    Lazy.t;
}

type attachment =
  | Attached of Attachment_store.meta
  | Not_read of { attachment_id : string; detail : string }

(* One reader's view, shared by the posts in a page and their threads. *)
type shared = {
  sh_auth : authorized;
  sh_karma : (int Id_map.t * Board_dispatch.page_source list) Lazy.t;
  sh_predecessors : (post_id:string -> Board.post list) Lazy.t;
}

(* The comments of one post, oldest first, and who reads them. The rows of the
   post and of its comments share it, so one answer reads the comments, and the
   reader's marks on them, once. *)
type thread = {
  th_shared : shared;
  th_post : (post_row option, Gql_field_error.t) result Lazy.t;
  th_comments : (Board.comment list, Gql_field_error.t) result Lazy.t;
  th_by_id : (Board.comment Id_map.t, Gql_field_error.t) result Lazy.t;
  th_marks : (marks, Gql_field_error.t) result Lazy.t;
}

and post_row = {
  pr_post : Board.post;
  pr_entry : entry;
  pr_attachments : attachment list Lazy.t;
  pr_predecessors : post_row list Lazy.t;
  pr_thread : thread;
}

type comment_row = {
  cr_comment : Board.comment;
  cr_entry : entry;
  cr_attachments : attachment list Lazy.t;
  cr_thread : thread;
}

type posts_page = {
  pp_edges : post_row Relay.edge list;
  pp_page_info : Relay.page_info;
  pp_unreadable : Board_dispatch.page_source list;
}

type attachment_reader = {
  store : Attachment_store.t;
  reads_attachment :
    Attachment_store.t ->
    Attachment_store.meta ->
    (bool, Attachment_store.get_error) result;
}

type 'ctx bundle = {
  query_fields : ('ctx, unit) Schema.field list;
  post_typ : ('ctx, post_row option) Schema.typ;
  comment_typ : ('ctx, comment_row option) Schema.typ;
  sub_board_typ : ('ctx, Board.sub_board option) Schema.typ;
  attachment_typ : ('ctx, Attachment_store.meta option) Schema.typ;
  entry_typ : ('ctx, [ `BoardEntry ]) Schema.abstract_typ;
  post_as_entry : post_row -> ('ctx, [ `BoardEntry ]) Schema.abstract_value;
  comment_as_entry :
    comment_row -> ('ctx, [ `BoardEntry ]) Schema.abstract_value;
}

(* The most posts, or comments, one answer holds. A reader that asks again for
   every row it has on the screen asks for up to this many at once. *)
let max_page_rows = 1000

(* The answer does not say why: the reason can name a path of this machine. *)
let attachment_unreadable = "attachment unreadable"

let resolve_attachments ~base_path attachment_ids =
  let store = Attachment_store.create ~base_path in
  List.map
    (fun attachment_id ->
      let unreadable =
        Not_read { attachment_id; detail = attachment_unreadable }
      in
      match Attachment_store.parse_id attachment_id with
      | Error (_ : string) -> unreadable
      | Ok sha256 -> (
          match Attachment_store.get_meta_by_sha256 store ~sha256 with
          | Ok (Some meta) -> Attached meta
          | Ok None ->
              Not_read { attachment_id; detail = "attachment not found" }
          | Error (_ : Attachment_store.get_error) -> unreadable))
    attachment_ids

(* What a Node load answers for a Board read that gave no object. A source
   that cannot be read is a failure. Every other refusal says that this reader
   has no such object. *)
let loaded_of_board_error = function
  | Board.Io_error _ as err ->
      Graphql_node_ref.Failed
        (Gql_field_error.Failed (Board_tool_format.board_error_to_string err))
  | Board.Invalid_id _
  | Board.Post_not_found _
  | Board.Comment_not_found _
  | Board.Validation_error _
  | Board.Already_voted _
  | Board.Already_exists _
  | Board.Unauthorized _
  | Board.Recipient_lookup_failed _ ->
      Graphql_node_ref.Hidden

(* A value read when the first field that needs it is resolved. A query's
   fields are resolved one after another, so nothing forces it twice at once. *)
let on_demand ~name read =
  lazy (Domain_pool_ref.submit_io_or_inline ~name read)

let marks_on (auth : authorized) targets =
  {
    mk_votes =
      on_demand ~name:"Graphql_board.votes" (fun () ->
          Server_utils.board_current_vote_lookup ~reader:auth.reader
            ~voter:auth.actor ~targets);
    mk_reactions =
      on_demand ~name:"Graphql_board.reactions" (fun () ->
          Server_utils.board_reactions_batch ~reader:auth.reader ~targets
            ~voter:auth.actor
          |> Server_utils.board_reactions_lookup);
  }

let post_id_of (post : Board.post) = Board.Post_id.to_string post.id

let comment_id_of (comment : Board.comment) =
  Board.Comment_id.to_string comment.id

let post_target post = (Board.Reaction_post, post_id_of post)
let comment_target comment = (Board.Reaction_comment, comment_id_of comment)

let current_vote_of = function
  | Some Board.Up -> Voted_up
  | Some Board.Down -> Voted_down
  | None -> Not_voted

let entry_of shared marks target ~author ~votes =
  {
    en_author_karma =
      lazy
        (let totals, unread = Lazy.force shared.sh_karma in
         let credits =
           Id_map.find_opt (Board.Agent_id.to_string author) totals
           |> Option.value ~default:0
         in
         credits, unread);
    en_votes = votes;
    en_current_vote =
      lazy (Option.map current_vote_of (Lazy.force marks.mk_votes target));
    en_reactions = lazy (Lazy.force marks.mk_reactions target);
  }

let attachments_of ~(auth : authorized) = function
  | [] -> Lazy.from_val []
  | attachment_ids ->
      on_demand ~name:"Graphql_board.attachments" (fun () ->
          resolve_attachments ~base_path:auth.base_path attachment_ids)

let read_comments (auth : authorized) ~post_id =
  on_demand ~name:"Graphql_board.comments" (fun () ->
      Board_dispatch.read_comments ~reader:auth.reader ~post_id
      |> Result.map_error (fun error ->
             Gql_field_error.Failed
               (Board_tool_format.board_error_to_string
                  (Board.board_error_of_read_error error))))

let thread_with shared ~post comments =
  {
    th_shared = shared;
    th_post = post;
    th_comments = comments;
    th_by_id =
      lazy
        (let+ comments = Lazy.force comments in
         List.fold_left
           (fun by_id comment -> Id_map.add (comment_id_of comment) comment by_id)
           Id_map.empty comments);
    th_marks =
      lazy
        (let+ comments = Lazy.force comments in
         marks_on shared.sh_auth (List.map comment_target comments));
  }

let share (auth : authorized) =
  {
    sh_auth = auth;
    sh_karma =
      on_demand ~name:"Graphql_board.karma" (fun () ->
          let totals, unread = Board_dispatch.read_karma ~reader:auth.reader () in
          Id_map.of_seq (List.to_seq totals), unread);
    sh_predecessors =
      on_demand ~name:"Graphql_board.predecessors" (fun () ->
          Board_dispatch.predecessors ~reader:auth.reader ());
  }

let posts_behind shared post =
  (Lazy.force shared.sh_predecessors) ~post_id:(post_id_of post)

(* The marks of every post behind these ones, read together. *)
let marks_behind shared posts =
  lazy
    (List.concat_map (posts_behind shared) posts
    |> List.map post_target
    |> marks_on shared.sh_auth)

(* [boardPosts], [boardPost], [predecessors] and the [BoardPost] Node all make
   their row here, so one post has the same values wherever a query meets
   it. *)
let rec post_row shared ~marks ~behind ~comments (post : Board.post) =
  let auth = shared.sh_auth in
  let rec row =
    lazy
      {
        pr_post = post;
        pr_entry =
          entry_of shared marks (post_target post) ~author:post.author
            ~votes:(post.votes_up - post.votes_down);
        pr_attachments = attachments_of ~auth post.attachment_ids;
        pr_predecessors =
          lazy
            (post_rows shared ~marks:(Lazy.force behind)
               (posts_behind shared post));
        pr_thread =
          thread_with shared comments
            ~post:(lazy (Ok (Some (Lazy.force row))));
      }
  in
  Lazy.force row

and post_rows shared ~marks posts =
  let behind = marks_behind shared posts in
  List.map
    (fun post ->
      post_row shared ~marks ~behind post
        ~comments:(read_comments shared.sh_auth ~post_id:(post_id_of post)))
    posts

let row_with_comments shared post ~comments =
  post_row shared post ~comments
    ~marks:(marks_on shared.sh_auth [ post_target post ])
    ~behind:(marks_behind shared [ post ])

let post_in shared post =
  row_with_comments shared post
    ~comments:(read_comments shared.sh_auth ~post_id:(post_id_of post))

let row_of_post auth post = post_in (share auth) post

(* [comments], [comment], [parent], [ancestors] and the [BoardComment] Node all
   make their row here. *)
let comment_row thread ~marks (comment : Board.comment) =
  {
    cr_comment = comment;
    cr_entry =
      entry_of thread.th_shared marks (comment_target comment) ~author:comment.author
        ~votes:(comment.votes_up - comment.votes_down);
    cr_attachments =
      attachments_of ~auth:thread.th_shared.sh_auth comment.attachment_ids;
    cr_thread = thread;
  }

let rows_in_thread thread comments =
  let+ marks = Lazy.force thread.th_marks in
  List.map (comment_row thread ~marks) comments

let row_in_thread thread = function
  | None -> Ok None
  | Some comment ->
      let+ marks = Lazy.force thread.th_marks in
      Some (comment_row thread ~marks comment)

(* The posts behind one post can be asked for theirs, so an answer is charged
   for each of its rows. *)
let predecessors_of (row : post_row) =
  match Lazy.force row.pr_predecessors with
  | [] -> Ok []
  | rows ->
      let+ () = row.pr_thread.th_shared.sh_auth.charge (List.length rows) in
      rows

let comment_of (row : post_row) comment_id =
  let* () = row.pr_thread.th_shared.sh_auth.charge 1 in
  let* by_id = Lazy.force row.pr_thread.th_by_id in
  row_in_thread row.pr_thread (Id_map.find_opt comment_id by_id)

let replied_to by_id (comment : Board.comment) =
  Option.bind comment.parent_id (fun id ->
      Id_map.find_opt (Board.Comment_id.to_string id) by_id)

(* A comment that replies to none says so without a read of its thread. *)
let parent_of (row : comment_row) =
  match row.cr_comment.parent_id with
  | None -> Ok None
  | Some _ ->
      let* by_id = Lazy.force row.cr_thread.th_by_id in
      row_in_thread row.cr_thread (replied_to by_id row.cr_comment)

let ancestors_of (row : comment_row) =
  match row.cr_comment.parent_id with
  | None -> Ok []
  | Some _ ->
      let* () = row.cr_thread.th_shared.sh_auth.charge 1 in
      let* by_id = Lazy.force row.cr_thread.th_by_id in
      let rec above found comment =
        match replied_to by_id comment with
        | Some parent when not (List.memq parent found) ->
            above (parent :: found) parent
        | Some _ | None -> found
      in
      rows_in_thread row.cr_thread (above [] row.cr_comment)

let page_size name = function
  | Some size when size < 1 || size > max_page_rows ->
      Error
        (Gql_field_error.Failed
           (Printf.sprintf "%s must be from 1 to %d" name max_page_rows))
  | Some _ | None -> Ok ()

let comments_page (row : post_row) ~first ~after ~last ~before =
  let* most =
    match first, last with
    | None, None ->
        Error (Gql_field_error.Failed "comments takes first or last")
    | Some rows, None | None, Some rows -> Ok rows
    | Some first, Some last -> Ok (Int.min first last)
  in
  let* () = page_size "first" first in
  let* () = page_size "last" last in
  let* () = row.pr_thread.th_shared.sh_auth.charge most in
  let* comments = Lazy.force row.pr_thread.th_comments in
  let* page =
    Relay.slice_by_key ~codec:Graphql_board_cursor.comment_codec
      ~key_of:Graphql_board_cursor.comment_key ?first ?after ?last ?before
      comments
    |> Result.map_error Gql_field_error.failed
  in
  let+ rows =
    List.map (fun (edge : Board.comment Relay.edge) -> edge.node) page.edges
    |> rows_in_thread row.pr_thread
  in
  {
    page with
    edges =
      List.map2
        (fun (edge : Board.comment Relay.edge) node ->
          { Relay.node; cursor = edge.cursor })
        page.edges rows;
  }

let posts_page (auth : authorized) ~first ~after ~sort_by ~hearth ~query
    ~exclude_system ~exclude_superseded ~listed_only =
  let* () = page_size "first" (Some first) in
  let* start =
    match after with
    | None -> Ok (Board_dispatch.First_page sort_by)
    | Some cursor ->
        Graphql_board_cursor.post_position ~sort_by cursor
        |> Result.map (fun position -> Board_dispatch.Next_page position)
        |> Result.map_error (fun _ ->
               Gql_field_error.Failed
                 "after is not a cursor of boardPosts in this order")
  in
  let (found : Board_dispatch.posts_page) =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Board_dispatch.list_posts_page ~reader:auth.reader ~start
          ~limit:(first + 1) ?hearth ?text_query:query
          ~exclude_system ~exclude_superseded ~listed_only ())
  in
  let page = List.take first found.rows in
  let posts = List.map fst page in
  let rows =
    post_rows (share auth) posts
      ~marks:(marks_on auth (List.map post_target posts))
  in
  let pp_edges =
    List.map2
      (fun node (_, position) ->
        { Relay.node; cursor = Graphql_board_cursor.of_post_position position })
      rows page
  in
  Ok
    {
      pp_edges;
      pp_page_info =
        Relay.page_info pp_edges
          ~has_next_page:(List.compare_length_with found.rows first > 0)
          ~has_previous_page:(Option.is_some after);
      pp_unreadable = found.unreadable;
    }

(* The lookup refuses posts that were not all read, as [boardPost] does: a
   post missing from them is not known to be absent. *)
let load_post_in shared post_id =
  let auth = shared.sh_auth in
  let post_id = Board.Post_id.to_string post_id in
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Board_dispatch.read_post_for_evidence ~reader:auth.reader ~post_id)
  with
  | Error error -> loaded_of_board_error (Board.board_error_of_read_error error)
  | Ok post -> Graphql_node_ref.Found (post_in shared post)

let load_post auth post_id = load_post_in (share auth) post_id

(* Null as well when the caller may not read the later post. *)
let successor_of (row : post_row) =
  match
    Option.bind row.pr_post.closed (fun (closed : Board.post_close_state) ->
        closed.successor_id)
  with
  | None -> Ok None
  | Some post_id ->
      let shared = row.pr_thread.th_shared in
      let* () = shared.sh_auth.charge 1 in
      Graphql_node_ref.answer_one (load_post_in shared post_id)

let row_of_comment auth ~post (comment : Board.comment) =
  let shared = share auth in
  let thread =
    thread_with shared ~post:(lazy (post (load_post_in shared comment.post_id)))
      (read_comments auth ~post_id:(Board.Post_id.to_string comment.post_id))
  in
  comment_row thread comment ~marks:(marks_on auth [ comment_target comment ])

let load_comment (auth : authorized) comment_id =
  let comment_id = Board.Comment_id.to_string comment_id in
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Board_dispatch.get_comment ~reader:auth.reader ~comment_id)
  with
  | Error error -> loaded_of_board_error error
  | Ok comment ->
      Graphql_node_ref.Found
        (row_of_comment auth ~post:Graphql_node_ref.answer_one comment)

(* [boardSubBoards] and the [BoardSubBoard] Node read the same list, so both
   give a sub-board the same post count and name the same failure. *)
let read_sub_boards (auth : authorized) =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Board_dispatch.list_sub_boards ~reader:auth.reader ())
  |> Result.map_error Board_tool_format.board_error_to_string

(* The list is searched by id alone. [Board_dispatch.get_sub_board] also takes
   a slug, and an id made from a slug would be a second id of one
   sub-board. *)
let load_sub_board auth sub_board_id =
  let wanted = Board.Sub_board_id.to_string sub_board_id in
  match read_sub_boards auth with
  | Error detail -> Graphql_node_ref.Failed (Gql_field_error.Failed detail)
  | Ok sub_boards -> (
      match
        List.find_opt
          (fun (sb : Board.sub_board) ->
            String.equal wanted (Board.Sub_board_id.to_string sb.id))
          sub_boards
      with
      | Some sub_board -> Graphql_node_ref.Found sub_board
      | None -> Graphql_node_ref.Hidden)

(* The answers of [GET /api/v1/attachments/<id>] for the same caller. The
   judge runs here and not in the pool: it moves its own file reads off the
   request's domain. *)
let load_attachment { store; reads_attachment } sha256 =
  let unreadable error =
    Log.Misc.error "attachment read failed: %s"
      (Attachment_store.get_error_to_string error);
    Graphql_node_ref.Failed (Gql_field_error.Failed attachment_unreadable)
  in
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Attachment_store.get_meta_by_sha256 store ~sha256)
  with
  | Ok None -> Graphql_node_ref.Hidden
  | Ok (Some meta) -> (
      match reads_attachment store meta with
      | Ok true -> Graphql_node_ref.Found meta
      | Ok false ->
          Graphql_node_ref.Forbidden "ephemeral attachment belongs to another keeper"
      | Error error -> unreadable error)
  | Error error -> unreadable error

let make_bundle ~authorize ~page_info_typ =
  let visibility_typ =
    Schema.enum "BoardVisibility"
      ~values:
        [ Schema.enum_value "PUBLIC" ~value:Board.Public
        ; Schema.enum_value "UNLISTED" ~value:Board.Unlisted
        ; Schema.enum_value "INTERNAL" ~value:Board.Internal
        ; Schema.enum_value "DIRECT" ~value:Board.Direct
        ]
  in
  let post_kind_typ =
    Schema.enum "BoardPostKind"
      ~values:
        [ Schema.enum_value "HUMAN" ~value:Board.Human_post
        ; Schema.enum_value "AUTOMATION" ~value:Board.Automation_post
        ; Schema.enum_value "SYSTEM" ~value:Board.System_post
        ]
  in
  let sort_order_arg =
    Arg.enum "BoardSortOrder"
      ~values:
        [ Schema.enum_value "HOT" ~value:Board_dispatch.Hot
        ; Schema.enum_value "TRENDING" ~value:Board_dispatch.Trending
        ; Schema.enum_value "RECENT" ~value:Board_dispatch.Recent
        ; Schema.enum_value "UPDATED" ~value:Board_dispatch.Updated
        ; Schema.enum_value "DISCUSSED" ~value:Board_dispatch.Discussed
        ]
  in
  let current_vote_typ =
    Schema.enum "BoardCurrentVote"
      ~values:
        [ Schema.enum_value "UP" ~value:Voted_up
        ; Schema.enum_value "DOWN" ~value:Voted_down
        ; Schema.enum_value "NONE" ~value:Not_voted
        ]
  in
  let source_typ =
    Schema.enum "BoardSource"
      ~values:
        [ Schema.enum_value "POSTS" ~value:Board_dispatch.Posts
        ; Schema.enum_value "COMMENTS" ~value:Board_dispatch.Comments
        ; Schema.enum_value "VOTES" ~value:Board_dispatch.Votes
        ; Schema.enum_value "REACTIONS" ~value:Board_dispatch.Reactions
        ]
  in
  let attachment_media_kind_typ =
    Schema.enum "AttachmentMediaKind"
      ~values:
        [ Schema.enum_value "IMAGE" ~value:Media_image
        ; Schema.enum_value "AUDIO" ~value:Media_audio
        ; Schema.enum_value "VIDEO" ~value:Media_video
        ; Schema.enum_value "DOCUMENT" ~value:Media_document
        ]
  in
  let attachment_origin_typ =
    Schema.enum "AttachmentOrigin"
      ~values:
        [ Schema.enum_value "USER_UPLOAD" ~value:Attachment_store.User_upload
        ; Schema.enum_value "TOOL_CAPTURE" ~value:Attachment_store.Tool_capture
        ; Schema.enum_value "MODEL_GENERATED"
            ~value:Attachment_store.Model_generated
        ; Schema.enum_value "CONNECTOR_INBOUND"
            ~value:Attachment_store.Connector_inbound
        ]
  in
  let audience_targets_typ =
    Schema.obj "BoardAudienceTargets"
      ~fields:
        [ Schema.field "targets"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (targets : Board.Agent_id.t list) ->
              List.map Board.Agent_id.to_string targets)
        ]
  in
  let audience_broadcast_typ =
    Schema.obj "BoardAudienceBroadcast"
      ~fields:
        [ Schema.field "broadcast"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let audience_thread_participants_typ =
    Schema.obj "BoardAudienceThreadParticipants"
      ~fields:
        [ Schema.field "threadParticipants"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let audience_discoverable_typ =
    Schema.obj "BoardAudienceDiscoverable"
      ~fields:
        [ Schema.field "discoverable"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let audience_typ : (_, [ `BoardAudience ]) Schema.abstract_typ =
    Schema.union "BoardAudience"
  in
  let audience_as_targets = Schema.add_type audience_typ audience_targets_typ in
  let audience_as_broadcast =
    Schema.add_type audience_typ audience_broadcast_typ
  in
  let audience_as_thread_participants =
    Schema.add_type audience_typ audience_thread_participants_typ
  in
  let audience_as_discoverable =
    Schema.add_type audience_typ audience_discoverable_typ
  in
  let wrap_audience = function
    | Board.Targets targets -> audience_as_targets targets
    | Board.Broadcast -> audience_as_broadcast ()
    | Board.Thread_participants -> audience_as_thread_participants ()
    | Board.Discoverable -> audience_as_discoverable ()
  in
  let post_origin_typ =
    Schema.obj "BoardPostOrigin"
      ~fields:
        [ Schema.field "turnRef"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (o : Board.post_origin) ->
              Option.map Ids.Turn_ref.to_string o.turn_ref)
        ]
  in
  let post_close_state_typ =
    Schema.obj "BoardPostCloseState"
      ~fields:
        [ Schema.field "closedBy"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Board.post_close_state) ->
              Board.Agent_id.to_string c.closed_by)
        ; Schema.field "summary"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Board.post_close_state) -> c.summary)
        ]
  in
  let flair_typ =
    Schema.obj "BoardFlair"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((name, _, _) : string * string * string) -> name)
        ; Schema.field "emoji"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, emoji, _) : string * string * string) -> emoji)
        ; Schema.field "label"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, _, label) : string * string * string) -> label)
        ]
  in
  let reaction_summary_typ =
    Schema.obj "BoardReactionSummary"
      ~fields:
        [ Schema.field "emoji"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Board.reaction_summary) -> s.emoji)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Board.reaction_summary) -> s.count)
        ; Schema.field "reacted"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Board.reaction_summary) -> s.reacted)
        ]
  in
  let attachment_typ =
    Schema.obj "Attachment"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) ->
              Graphql_node_ref.(encode (Attachment m.sha256)))
        ; Schema.field "attachmentId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) -> m.id)
        ; Schema.field "sha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) ->
              Agent_core_sha256.to_hex m.sha256)
        ; Schema.field "url"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) ->
              Attachment_store.url_of_id m.id)
        ; Schema.field "mimeType"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) ->
              Attachment_store.mime_type_of_content m.content)
        ; Schema.field "kind"
            ~typ:(Schema.non_null attachment_media_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) ->
              attachment_media_kind_of (Attachment_store.media_kind_of_content m.content))
        ; Schema.field "bytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) -> m.bytes)
        ; Schema.field "width"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) -> m.width)
        ; Schema.field "height"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) -> m.height)
        ; Schema.field "filename"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) -> m.filename)
        ; Schema.field "origin"
            ~typ:(Schema.non_null attachment_origin_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) -> m.origin)
        ; Schema.field "retention"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) ->
              Attachment_store.retention_to_wire_string m.retention)
        ]
  in
  let attachment_unavailable_typ =
    Schema.obj "AttachmentUnavailable"
      ~fields:
        [ Schema.field "attachmentId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((attachment_id, _) : string * string) ->
              attachment_id)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, detail) : string * string) -> detail)
        ]
  in
  let attachment_result_typ : (_, [ `AttachmentResult ]) Schema.abstract_typ =
    Schema.union "AttachmentResult"
  in
  let attachment_as_attached =
    Schema.add_type attachment_result_typ attachment_typ
  in
  let attachment_as_unavailable =
    Schema.add_type attachment_result_typ attachment_unavailable_typ
  in
  let wrap_attachment = function
    | Attached meta -> attachment_as_attached meta
    | Not_read { attachment_id; detail } ->
        attachment_as_unavailable (attachment_id, detail)
  in
  let attachments_field attachments_of_row =
    Schema.field "attachments"
      ~typ:
        (Schema.non_null
           (Schema.list (Schema.non_null attachment_result_typ)))
      ~args:Arg.[]
      ~resolve:(fun _ row ->
        List.map wrap_attachment (Lazy.force (attachments_of_row row)))
  in
  let media_kind_typ =
    Schema.enum "BoardPostMediaKind"
      ~values:
        [ Schema.enum_value "IMAGE" ~value:Board_tool_attachment.Image
        ; Schema.enum_value "VIDEO" ~value:Board_tool_attachment.Video
        ; Schema.enum_value "YOUTUBE" ~value:Board_tool_attachment.Youtube
        ; Schema.enum_value "EXTERNAL_LINK"
            ~value:Board_tool_attachment.External_link
        ; Schema.enum_value "FILE" ~value:Board_tool_attachment.File
        ; Schema.enum_value "AUDIO" ~value:Board_tool_attachment.Audio
        ; Schema.enum_value "SCORE" ~value:Board_tool_attachment.Score
        ; Schema.enum_value "MIDI" ~value:Board_tool_attachment.Midi
        ]
  in
  let media_fields () =
    [ Schema.field "kind"
        ~typ:(Schema.non_null media_kind_typ)
        ~args:Arg.[]
        ~resolve:(fun _ (kind, _, _) -> kind)
    ; Schema.field "name"
        ~typ:Schema.string
        ~args:Arg.[]
        ~resolve:(fun _ (_, name, _) -> name)
    ]
  in
  let media_url_typ =
    Schema.obj "BoardPostMediaUrl"
      ~fields:
        (media_fields ()
        @ [ Schema.field "url"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (_, _, url) -> url)
          ])
  in
  let media_artifact_typ =
    Schema.obj "BoardPostMediaArtifact"
      ~fields:
        (media_fields ()
        @ [ Schema.field "sha256"
              ~typ:(Schema.non_null Schema.string)
              ~args:Arg.[]
              ~resolve:(fun _ (_, _, (reference : Tool_output.artifact_ref)) ->
                Agent_core_sha256.to_hex reference.sha256)
          ; Schema.field "bytes"
              ~typ:(Schema.non_null Schema.int)
              ~args:Arg.[]
              ~resolve:(fun _ (_, _, (reference : Tool_output.artifact_ref)) ->
                reference.bytes)
          ])
  in
  let media_typ : (_, [ `BoardPostMedia ]) Schema.abstract_typ =
    Schema.union "BoardPostMedia"
  in
  let media_as_url = Schema.add_type media_typ media_url_typ in
  let media_as_artifact = Schema.add_type media_typ media_artifact_typ in
  let wrap_media = function
    | Board_tool_attachment.Url { kind; url; name } ->
        media_as_url (kind, name, url)
    | Board_tool_attachment.Artifact { kind; reference; name } ->
        media_as_artifact (kind, name, reference)
  in
  let sources_typ = Schema.non_null (Schema.list (Schema.non_null source_typ)) in
  let entry_typ : (_, [ `BoardEntry ]) Schema.abstract_typ =
    Schema.interface "BoardEntry" ~fields:(fun _ ->
        [ Schema.abstract_field "id"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
        ; Schema.abstract_field "authorKarma"
            ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
        ; Schema.abstract_field "unreadableKarmaSources" ~typ:sources_typ ~args:Arg.[]
        ; Schema.abstract_field "votes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
        ; Schema.abstract_field "currentVote" ~typ:current_vote_typ
            ~args:Arg.[]
        ; Schema.abstract_field "reactions"
            ~typ:(Schema.list (Schema.non_null reaction_summary_typ))
            ~args:Arg.[]
        ; Schema.abstract_field "supportedReactionEmojis"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
        ])
  in
  (* The fields of [BoardEntry] besides [id], for a post and a comment. *)
  let entry_fields entry_of_row =
    [ Schema.field "authorKarma"
        ~doc:"Upvotes on this author's posts and comments visible to the reader. Check unreadableKarmaSources before displaying a total."
        ~typ:(Schema.non_null Schema.int)
        ~args:Arg.[]
        ~resolve:(fun _ row -> fst (Lazy.force (entry_of_row row).en_author_karma))
    ; Schema.field "unreadableKarmaSources"
        ~doc:"An empty list means the author count is complete."
        ~typ:sources_typ ~args:Arg.[]
        ~resolve:(fun _ row -> snd (Lazy.force (entry_of_row row).en_author_karma))
    ; Schema.field "votes"
        ~typ:(Schema.non_null Schema.int)
        ~args:Arg.[]
        ~resolve:(fun _ row -> (entry_of_row row).en_votes)
    ; Schema.field "currentVote" ~doc:"Null when the votes cannot be read."
        ~typ:current_vote_typ
        ~args:Arg.[]
        ~resolve:(fun _ row -> Lazy.force (entry_of_row row).en_current_vote)
    ; Schema.field "reactions"
        ~doc:"Null when the reactions cannot be read."
        ~typ:(Schema.list (Schema.non_null reaction_summary_typ))
        ~args:Arg.[]
        ~resolve:(fun _ row -> Lazy.force (entry_of_row row).en_reactions)
    ; Schema.field "supportedReactionEmojis"
        ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
        ~args:Arg.[]
        ~resolve:(fun _ _ -> Board.board_reaction_emojis)
    ]
  in
  let post_typ, comment_typ =
    Schema.fix (fun recurse ->
        let comment_typ =
          recurse.obj "BoardComment" ~fields:(fun (post_typ, comment_typ) ->
              [ Schema.field "id"
                  ~typ:(Schema.non_null Schema.guid)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : comment_row) ->
                    Graphql_node_ref.(encode (Board (Comment r.cr_comment.id))))
              ; Schema.field "commentId"
                  ~typ:(Schema.non_null Schema.string)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : comment_row) ->
                    comment_id_of r.cr_comment)
              ; Schema.io_field "post"
                  ~doc:"The post this is a comment of. Null when it is gone."
                  ~typ:post_typ
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : comment_row) ->
                    Lazy.force r.cr_thread.th_post)
              ; Schema.io_field "parent"
                  ~doc:"The comment this one replies to."
                  ~typ:comment_typ
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : comment_row) -> parent_of r)
              ; Schema.io_field "ancestors"
                  ~doc:
                    "The comments this one replies to, from the first of the \
                     thread down to its parent."
                  ~typ:
                    (Schema.non_null (Schema.list (Schema.non_null comment_typ)))
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : comment_row) -> ancestors_of r)
              ; Schema.field "author"
                  ~typ:(Schema.non_null Schema.string)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : comment_row) ->
                    Board.Agent_id.to_string r.cr_comment.author)
              ; Schema.field "content"
                  ~typ:(Schema.non_null Schema.string)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : comment_row) -> r.cr_comment.content)
              ; Schema.field "audience"
                  ~typ:audience_typ
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : comment_row) ->
                    Option.map wrap_audience r.cr_comment.audience)
              ; Schema.field "createdAt"
                  ~typ:(Schema.non_null Schema.float)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : comment_row) -> r.cr_comment.created_at)
              ; Schema.field "createdAtIso"
                  ~typ:(Schema.non_null Schema.string)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : comment_row) ->
                    Masc_domain.iso8601_of_unix_seconds r.cr_comment.created_at)
              ; attachments_field (fun (r : comment_row) -> r.cr_attachments)
              ]
              @ entry_fields (fun (r : comment_row) -> r.cr_entry))
        in
        let comments_typ =
          Schema.obj "BoardCommentConnection"
            ~fields:
              (Graphql_relay_fields.page_fields
                 ~edge_typ:
                   (Graphql_relay_fields.edge ~prefix:"BoardComment" comment_typ)
                 ~page_info_typ
                 ~edges:(fun (page : comment_row Relay.connection) -> page.edges)
                 ~page_info:(fun (page : comment_row Relay.connection) ->
                   page.page_info))
        in
        let post_typ =
          recurse.obj "BoardPost" ~fields:(fun (post_typ, comment_typ) ->
              [ Schema.field "id"
                  ~typ:(Schema.non_null Schema.guid)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) ->
                    Graphql_node_ref.(encode (Board (Post r.pr_post.id))))
              ; Schema.field "postId"
                  ~typ:(Schema.non_null Schema.string)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> post_id_of r.pr_post)
              ; Schema.field "author"
                  ~typ:(Schema.non_null Schema.string)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) ->
                    Board.Agent_id.to_string r.pr_post.author)
              ; Schema.field "authorRevision"
                  ~doc:"The text and closure the author saw. Null for other readers."
                  ~typ:Schema.string
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) ->
                    let actor = r.pr_thread.th_shared.sh_auth.actor in
                    if String.equal actor (Board.Agent_id.to_string r.pr_post.author)
                    then Some (author_revision r.pr_post)
                    else None)
              ; Schema.field "title"
                  ~typ:(Schema.non_null Schema.string)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> r.pr_post.title)
              ; Schema.field "body"
                  ~typ:(Schema.non_null Schema.string)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> r.pr_post.body)
              ; Schema.field "flair"
                  ~typ:flair_typ
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) ->
                    Board.extract_flair r.pr_post.body)
              ; Schema.field "postKind"
                  ~typ:(Schema.non_null post_kind_typ)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> r.pr_post.post_kind)
              ; Schema.field "visibility"
                  ~typ:(Schema.non_null visibility_typ)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> r.pr_post.visibility)
              ; Schema.field "audience"
                  ~typ:audience_typ
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) ->
                    Option.map wrap_audience r.pr_post.audience)
              ; Schema.field "origin"
                  ~typ:post_origin_typ
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> r.pr_post.origin)
              ; Schema.field "hearth"
                  ~typ:Schema.string
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> r.pr_post.hearth)
              ; Schema.field "pinned"
                  ~typ:(Schema.non_null Schema.bool)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> r.pr_post.pinned)
              ; Schema.field "createdAt"
                  ~typ:(Schema.non_null Schema.float)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> r.pr_post.created_at)
              ; Schema.field "createdAtIso"
                  ~typ:(Schema.non_null Schema.string)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) ->
                    Masc_domain.iso8601_of_unix_seconds r.pr_post.created_at)
              ; Schema.field "updatedAt"
                  ~typ:(Schema.non_null Schema.float)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> r.pr_post.updated_at)
              ; Schema.field "updatedAtIso"
                  ~typ:(Schema.non_null Schema.string)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) ->
                    Masc_domain.iso8601_of_unix_seconds r.pr_post.updated_at)
              ; Schema.field "closed"
                  ~doc:"Null while the post takes comments."
                  ~typ:post_close_state_typ
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> r.pr_post.closed)
              ; Schema.io_field "predecessors"
                  ~doc:
                    "The posts closed in favour of this one, directly or \
                     through each other, newest first."
                  ~typ:
                    (Schema.non_null (Schema.list (Schema.non_null post_typ)))
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> predecessors_of r)
              ; Schema.field "predecessorCount"
                  ~doc:"The length of predecessors, for a row that shows no more."
                  ~typ:(Schema.non_null Schema.int)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) ->
                    List.length (Lazy.force r.pr_predecessors))
              ; Schema.io_field "successor"
                  ~doc:"The post this one was closed in favour of."
                  ~typ:post_typ
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> successor_of r)
              ; attachments_field (fun (r : post_row) -> r.pr_attachments)
              ; Schema.field "attachmentCount"
                  ~doc:"The length of attachments, for a row that shows no more."
                  ~typ:(Schema.non_null Schema.int)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) ->
                    List.length r.pr_post.attachment_ids)
              ; Schema.field "media"
                  ~typ:
                    (Schema.non_null (Schema.list (Schema.non_null media_typ)))
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) ->
                    Board_tool_attachment.of_post_meta r.pr_post.meta_json
                    |> List.map wrap_media)
              ; Schema.field "replyCount"
                  ~typ:(Schema.non_null Schema.int)
                  ~args:Arg.[]
                  ~resolve:(fun _ (r : post_row) -> r.pr_post.reply_count)
              ; Schema.io_field "comments" ~doc:"Oldest first."
                  ~typ:(Schema.non_null comments_typ)
                  ~args:
                    Arg.
                      [ Arg.arg "after" ~typ:Arg.string
                      ; Arg.arg "before" ~typ:Arg.string
                      ; Arg.arg "first" ~typ:Arg.int
                      ; Arg.arg "last" ~typ:Arg.int
                      ]
                  ~resolve:(fun _ (r : post_row) after before first last ->
                    comments_page r ~first ~after ~last ~before)
              ; Schema.io_field "comment"
                  ~doc:"The comment of this post that a link names."
                  ~typ:comment_typ
                  ~args:Arg.[ Arg.arg "id" ~typ:(Arg.non_null Arg.string) ]
                  ~resolve:(fun _ (r : post_row) id -> comment_of r id)
              ]
              @ entry_fields (fun (r : post_row) -> r.pr_entry))
        in
        (post_typ, comment_typ))
  in
  let post_as_entry = Schema.add_type entry_typ post_typ in
  let comment_as_entry = Schema.add_type entry_typ comment_typ in
  let posts_typ =
    Schema.obj "BoardPostConnection"
      ~fields:
        (Graphql_relay_fields.page_fields
           ~edge_typ:(Graphql_relay_fields.edge ~prefix:"BoardPost" post_typ)
           ~page_info_typ
           ~edges:(fun (page : posts_page) -> page.pp_edges)
           ~page_info:(fun (page : posts_page) -> page.pp_page_info)
        @ [ Schema.field "unreadableSources"
              ~doc:
                "The files the server could not read whole. With POSTS here, \
                 posts can be missing. With COMMENTS or VOTES, those counts \
                 can be wrong, and so can the orders that sort by them. With \
                 REACTIONS, reactions is null."
              ~typ:sources_typ
              ~args:Arg.[]
              ~resolve:(fun _ (page : posts_page) -> page.pp_unreadable)
          ])
  in
  let post_not_found_typ =
    Schema.obj "BoardPostNotFound"
      ~fields:
        [ Schema.field "postId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let post_unavailable_typ =
    Schema.obj "BoardPostUnavailable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let post_result_typ : (_, [ `BoardPostResult ]) Schema.abstract_typ =
    Schema.union "BoardPostResult"
  in
  let post_result_as_post = Schema.add_type post_result_typ post_typ in
  let post_result_as_not_found =
    Schema.add_type post_result_typ post_not_found_typ
  in
  let post_result_as_unavailable =
    Schema.add_type post_result_typ post_unavailable_typ
  in
  let sub_board_typ =
    Schema.obj "BoardSubBoard"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (sb : Board.sub_board) ->
              Graphql_node_ref.(encode (Board (Sub_board sb.id))))
        ; Schema.field "slug"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (sb : Board.sub_board) -> sb.slug)
        ; Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (sb : Board.sub_board) -> sb.name)
        ; Schema.field "description"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (sb : Board.sub_board) -> sb.description)
        ; Schema.field "postCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (sb : Board.sub_board) -> sb.post_count)
        ]
  in
  let sub_boards_ready_typ =
    Schema.obj "BoardSubBoardsReady"
      ~fields:
        [ Schema.field "subBoards"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null sub_board_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (rows : Board.sub_board list) -> rows)
        ]
  in
  let sub_boards_unavailable_typ =
    Schema.obj "BoardSubBoardsUnavailable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let sub_boards_result_typ :
      (_, [ `BoardSubBoardsResult ]) Schema.abstract_typ =
    Schema.union "BoardSubBoardsResult"
  in
  let sub_boards_as_ready =
    Schema.add_type sub_boards_result_typ sub_boards_ready_typ
  in
  let sub_boards_as_unavailable =
    Schema.add_type sub_boards_result_typ sub_boards_unavailable_typ
  in
  let recipients_result : (_, [ `BoardDirectRecipientsResult ]) Schema.abstract_typ =
    Schema.union "BoardDirectRecipientsResult"
  in
  let recipients = Schema.add_type recipients_result audience_targets_typ in
  let unavailable =
    Schema.add_type recipients_result
      (Schema.obj "BoardDirectRecipientsUnavailable"
         ~fields:
           [ Schema.field "detail" ~typ:(Schema.non_null Schema.string)
               ~args:Arg.[] ~resolve:(fun _ (detail : string) -> detail) ])
  in
  let direct_recipients_field =
    Schema.io_field "boardDirectRecipients"
      ~typ:(Schema.non_null recipients_result)
      ~args:Arg.[ arg "body" ~typ:(non_null string); arg "title" ~typ:(non_null string) ]
      ~resolve:(fun info () body title ->
        let* _ = authorize info.Schema.ctx ~field:"boardPost" in
        let+ _ = authorize info.Schema.ctx ~field:"boardDirectRecipients" in
        match
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              Board_dispatch.preview_direct_recipients ~title ~body)
        with
        | Ok names -> recipients names
        | Error (Board.Validation_error detail) -> unavailable detail
        | Error
            ( Board.Invalid_id _ | Board.Post_not_found _ | Board.Comment_not_found _
            | Board.Io_error _ | Board.Already_voted _ | Board.Already_exists _
            | Board.Unauthorized _ | Board.Recipient_lookup_failed _ ) ->
            unavailable "Could not verify the recipients.")
  in
  let board_sub_boards_field =
    Schema.io_field "boardSubBoards"
      ~typ:(Schema.non_null sub_boards_result_typ)
      ~args:Arg.[]
      ~resolve:(fun info () ->
        let+ auth = authorize info.Schema.ctx ~field:"boardSubBoards" in
        match read_sub_boards auth with
        | Ok sub_boards -> sub_boards_as_ready sub_boards
        | Error detail -> sub_boards_as_unavailable detail)
  in
  let board_post_field =
    Schema.io_field "boardPost"
      ~typ:(Schema.non_null post_result_typ)
      ~args:Arg.[ Arg.arg "id" ~typ:(Arg.non_null Arg.string) ]
      ~resolve:(fun info () post_id ->
        let+ (auth : authorized) =
          authorize info.Schema.ctx ~field:"boardPost"
        in
        match
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              Board_dispatch.get_post_and_comments ~reader:auth.reader ~post_id)
        with
        | Ok (post, comments) ->
            post_result_as_post
              (row_with_comments (share auth) post
                 ~comments:(Lazy.from_val (Ok comments)))
        | Error (Board.Io_error _ as error) ->
            post_result_as_unavailable
              (Board_tool_format.board_error_to_string error)
        | Error
            ( Board.Invalid_id _
            | Board.Post_not_found _
            | Board.Comment_not_found _
            | Board.Validation_error _
            | Board.Already_voted _
            | Board.Already_exists _
            | Board.Unauthorized _
            | Board.Recipient_lookup_failed _ ) ->
            post_result_as_not_found post_id)
  in
  let board_posts_field =
    Schema.io_field "boardPosts"
      ~doc:
        "Page after page gives every post once in RECENT, whose order never \
         changes. In the other orders a vote, a comment or a pin moves a post, \
         and one that moves between two pages can be on neither or on both. \
         listedOnly limits this page to Public and Internal posts before \
         excluding superseded posts and counting first."
      ~typ:(Schema.non_null posts_typ)
      ~args:
        Arg.
          [ Arg.arg "after" ~typ:Arg.string
          ; Arg.arg "excludeSuperseded" ~typ:Arg.bool
          ; Arg.arg "excludeSystem" ~typ:Arg.bool
          ; Arg.arg "first" ~typ:(Arg.non_null Arg.int)
          ; Arg.arg "hearth" ~typ:Arg.string
          ; Arg.arg "listedOnly" ~typ:Arg.bool
          ; Arg.arg "query" ~typ:Arg.string
          ; Arg.arg "sortBy" ~typ:(Arg.non_null sort_order_arg)
          ]
      ~resolve:(fun
          info
          ()
          after
          exclude_superseded
          exclude_system
          first
          hearth
          listed_only
          query
          sort_by
        ->
        let* auth = authorize info.Schema.ctx ~field:"boardPosts" in
        posts_page auth ~first ~after ~sort_by
          ~hearth:(String_util.option_trim hearth)
          ~query:(String_util.option_trim query)
          ~listed_only:(Option.value ~default:false listed_only)
          ~exclude_system:(Option.value ~default:false exclude_system)
          ~exclude_superseded:(Option.value ~default:false exclude_superseded))
  in
  {
    query_fields =
      [ direct_recipients_field; board_sub_boards_field; board_post_field; board_posts_field ];
    post_typ;
    comment_typ;
    sub_board_typ;
    attachment_typ;
    entry_typ;
    post_as_entry;
    comment_as_entry;
  }
