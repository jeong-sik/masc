module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Comment_id_map = Map.Make (String)
module Comment_id_set = Set.Make (String)

type authorized = {
  base_path : string;
  reader : Masc_board_handlers.Board_access.reader;
  actor : string option;
}

type succession_chain_scope =
  | Chain_scope_full
  | Chain_scope_bounded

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

type post_row = {
  pr_post : Board.post;
  pr_author_karma : int Lazy.t;
  pr_current_vote : Board.vote_direction option Lazy.t;
  pr_reactions : Board.reaction_summary list Lazy.t;
  pr_attachments : Attachment_store.meta list Lazy.t;
      (** Lazy like [pr_chain], and shared by the rows of one page: a query that
          selects none of them does not wait for the Board's write lock. *)
  pr_chain : (string * int) option Lazy.t;
      (** The name of the post's succession chain and its depth in it, from
          [read_succession_chains] for the reader. [None] when the post is in
          no chain. The chains are read only when a chain field is
          selected. *)
}

type comment_row = {
  cr_comment : Board.comment;
  cr_current_vote : Board.vote_direction option Lazy.t;
  cr_reactions : Board.reaction_summary list Lazy.t;
  cr_attachments : Attachment_store.meta list Lazy.t;
}

type comment_context_row = {
  ccr_thread_offset : int;
  ccr_comment : comment_row;
}

type post_found = {
  pf_post : post_row;
  pf_comments : comment_row list;
  pf_comment_page : Board.Comment_page.Position.t;
  pf_comment_context : comment_context_row list;
  pf_comment_revision : string;
  pf_comment_intake : Board.comment_intake;
}

type posts_page = {
  pp_generated_at : string;
  pp_posts : post_row list;
  pp_limit : int;
  pp_offset : int;
  pp_has_more : bool;
  pp_total : int option;
  pp_sort_by : Board_dispatch.sort_order;
  pp_signal_only : bool;
  pp_filtered_out_count : int;
  pp_signal_scan_truncated : bool;
  pp_succession_chain_scope : succession_chain_scope Lazy.t;
}

type signal_page = {
  sp_paged : Board.post list;
  sp_filtered_out_count : int;
  sp_has_more : bool;
  sp_signal_scan_truncated : bool;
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
}

type hearth_filter_resolution =
  | Filter_none
  | Filter_hearth of string
  | Filter_empty_sub_board

let signal_scan_cap = 2000
let chain_scan_cap = 2000

let unwrap_current_vote = function
  | None -> None
  | Some dir_opt -> dir_opt

let resolve_attachments ~base_path (attachment_ids : string list) :
    Attachment_store.meta list =
  match attachment_ids with
  | [] -> []
  | ids ->
      let store = Attachment_store.create ~base_path in
      List.filter_map
        (fun id ->
          match Attachment_store.get_meta store ~id with
          | Ok (Some meta) -> Some meta
          | Ok None | Error _ -> None)
        ids

let scan_signal_page ~exclude_automation ~offset ~limit fetch : signal_page =
  let offset = max 0 offset in
  let limit = max 1 limit in
  let needed = offset + limit + 1 in
  let effective_cap = max (max 1 signal_scan_cap) needed in
  let rec loop scan_limit =
    let raw = fetch scan_limit in
    let raw_len = List.length raw in
    let kept = List.filter (Board.is_signal_post ~exclude_automation) raw in
    let kept_len = List.length kept in
    let exhausted = raw_len < scan_limit in
    if kept_len >= needed || exhausted || scan_limit >= effective_cap then
      let sp_signal_scan_truncated =
        (not exhausted) && kept_len < needed && scan_limit >= effective_cap
      in
      {
        sp_paged = kept |> List.drop offset |> List.take limit;
        sp_filtered_out_count = max 0 (raw_len - kept_len);
        sp_has_more = kept_len > offset + limit;
        sp_signal_scan_truncated;
      }
    else
      let next_limit =
        if scan_limit > effective_cap / 2 then effective_cap else scan_limit * 2
      in
      loop next_limit
  in
  let initial_limit =
    let doubled =
      if needed > effective_cap / 2 then effective_cap else needed * 2
    in
    min effective_cap (max 1 doubled)
  in
  loop initial_limit

(* A post is closed with one successor, and a post can succeed several. All of
   them are one chain, down to the successor nobody closed. The chain is named
   after the post reached from there by going back to the oldest direct
   predecessor each time, which need not be the oldest post of the chain. A
   post's depth is the length of the longest line of closed posts behind it, so
   the open end is the deepest. Posts that succeed each other in a ring have no
   such end; each of them names its own chain. *)
let compute_succession_chains (posts : Board.post list) :
    (string, string * int) Hashtbl.t =
  let successor_of : (string, string) Hashtbl.t = Hashtbl.create 16 in
  let oldest_predecessor_of : (string, float * string) Hashtbl.t =
    Hashtbl.create 16
  in
  List.iter
    (fun (p : Board.post) ->
      match p.closed with
      | Some { successor_id = Some succ; _ } ->
          let pid = Board.Post_id.to_string p.id in
          let sid = Board.Post_id.to_string succ in
          if not (String.equal pid sid) then (
            Hashtbl.replace successor_of pid sid;
            match Hashtbl.find_opt oldest_predecessor_of sid with
            | Some (created_at, _) when created_at <= p.created_at -> ()
            | Some _ | None ->
                Hashtbl.replace oldest_predecessor_of sid (p.created_at, pid))
      | Some { successor_id = None; _ } | None -> ())
    posts;
  (* Every post from [start] along [next], [start] first, up to a repeat. *)
  let line next start =
    let seen = Hashtbl.create 8 in
    let rec go cur =
      Hashtbl.replace seen cur ();
      match next cur with
      | Some following when not (Hashtbl.mem seen following) ->
          cur :: go following
      | Some _ | None -> [ cur ]
    in
    go start
  in
  let last = List.fold_left (fun _ id -> id) in
  let successor id = Hashtbl.find_opt successor_of id in
  let predecessor id =
    Option.map snd (Hashtbl.find_opt oldest_predecessor_of id)
  in
  let depths : (string, int) Hashtbl.t = Hashtbl.create 16 in
  let depth_of id = Option.value ~default:0 (Hashtbl.find_opt depths id) in
  Hashtbl.iter
    (fun id _ ->
      if not (Hashtbl.mem oldest_predecessor_of id) then
        List.iteri
          (fun depth id -> Hashtbl.replace depths id (Int.max depth (depth_of id)))
          (line successor id))
    successor_of;
  let result : (string, string * int) Hashtbl.t = Hashtbl.create 16 in
  let record id =
    if not (Hashtbl.mem result id) then
      let open_end = last id (line successor id) in
      let root = last open_end (line predecessor open_end) in
      Hashtbl.replace result id (root, depth_of id)
  in
  Hashtbl.iter
    (fun pid sid ->
      record pid;
      record sid)
    successor_of;
  result

let read_succession_chains ~reader =
  let chain_posts =
    Board_dispatch.list_posts ~reader ~sort_by:Board_dispatch.Recent
      ~exclude_system:false ~exclude_automation:false
      ~limit:(chain_scan_cap + 1) ()
  in
  let scope, source =
    if List.length chain_posts > chain_scan_cap then
      (Chain_scope_bounded, List.take chain_scan_cap chain_posts)
    else (Chain_scope_full, chain_posts)
  in
  (scope, compute_succession_chains source)

let board_comment_context ~focused_comment comments selected =
  let by_id =
    List.fold_left
      (fun acc (comment : Board.comment) ->
        Comment_id_map.add (Board.Comment_id.to_string comment.id) comment acc)
      Comment_id_map.empty comments
  in
  let rec include_id included id =
    if Comment_id_set.mem id included then included
    else
      let included = Comment_id_set.add id included in
      match Comment_id_map.find_opt id by_id with
      | None -> included
      | Some comment -> (
          match comment.parent_id with
          | None -> included
          | Some parent ->
              include_id included (Board.Comment_id.to_string parent))
  in
  let included =
    List.fold_left
      (fun acc (comment : Board.comment) ->
        include_id acc (Board.Comment_id.to_string comment.id))
      Comment_id_set.empty selected
  in
  let included =
    match focused_comment with
    | None -> included
    | Some id -> include_id included id
  in
  List.filter
    (fun (comment : Board.comment) ->
      Comment_id_set.mem (Board.Comment_id.to_string comment.id) included)
    comments

let comment_revision_of (comments : Board.comment list) : string =
  `List
    (List.map
       (fun (comment : Board.comment) ->
         `List
           [ `String (Board.Comment_id.to_string comment.id)
           ; (match comment.parent_id with
              | None -> `Null
              | Some parent -> `String (Board.Comment_id.to_string parent))
           ])
       comments)
  |> Yojson.Safe.to_string
  |> Agent_core_sha256.digest_string
  |> Agent_core_sha256.to_hex

let build_comment_request ~comment_offset ~comment_limit =
  let fields =
    List.filter_map Fun.id
      [ Option.map (fun value -> ("comment_offset", `Int value)) comment_offset
      ; Option.map (fun value -> ("comment_limit", `Int value)) comment_limit
      ]
  in
  Board.Comment_page.request_of_args (`Assoc fields)

let resolve_hearth_filter ~reader ~hearth ~sub_board :
    (hearth_filter_resolution, string) result =
  match (String_util.option_trim hearth, String_util.option_trim sub_board) with
  | Some _, Some _ -> Error "Cannot pass both subBoard and hearth filters"
  | Some h, None -> Ok (Filter_hearth h)
  | None, None -> Ok Filter_none
  | None, Some sb_ref -> (
      match Board_dispatch.get_sub_board ~reader ~sub_board_id:sb_ref with
      | Ok sb -> Ok (Filter_hearth sb.slug)
      | Error (Board.Io_error _ as err) ->
          Error (Board_tool_format.board_error_to_string err)
      | Error
          ( Board.Invalid_id _
          | Board.Post_not_found _
          | Board.Comment_not_found _
          | Board.Validation_error _
          | Board.Already_voted _
          | Board.Already_exists _
          | Board.Unauthorized _
          | Board.Recipient_lookup_failed _ ) ->
          Ok Filter_empty_sub_board)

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

(* What a page's rows say about the reader, each read once for the whole
   page. *)
type page_marks = {
  pm_reactions :
    (Board.reaction_target_type * string ->
     Board.reaction_summary list option)
    Lazy.t;
  pm_votes :
    (Board.reaction_target_type * string ->
     Board.vote_direction option option)
    Lazy.t;
}

let page_marks ~(auth : authorized) targets =
  {
    pm_reactions =
      on_demand ~name:"Graphql_board.reactions" (fun () ->
          Server_utils.board_reactions_batch ~reader:auth.reader ~targets
            ~voter:auth.actor
          |> Server_utils.board_reactions_lookup);
    pm_votes =
      on_demand ~name:"Graphql_board.votes" (fun () ->
          Server_utils.board_current_vote_lookup ~reader:auth.reader
            ~voter:auth.actor ~targets);
  }

let current_vote_of marks target =
  lazy (unwrap_current_vote (Lazy.force marks.pm_votes target))

let reactions_of marks target =
  lazy (Option.value ~default:[] (Lazy.force marks.pm_reactions target))

let attachments_of ~(auth : authorized) = function
  | [] -> Lazy.from_val []
  | attachment_ids ->
      on_demand ~name:"Graphql_board.attachments" (fun () ->
          resolve_attachments ~base_path:auth.base_path attachment_ids)

(* [boardPosts], [boardPost] and the [BoardPost] Node all make their row here,
   so one post has the same values wherever a query meets it. *)
let post_row ~(auth : authorized) ~author_karma ~marks ~chain
    (post : Board.post) =
  let target = (Board.Reaction_post, Board.Post_id.to_string post.id) in
  {
    pr_post = post;
    pr_author_karma = author_karma;
    pr_current_vote = current_vote_of marks target;
    pr_reactions = reactions_of marks target;
    pr_attachments = attachments_of ~auth post.attachment_ids;
    pr_chain = chain;
  }

(* The row of a post read without the list. Its chain is read only when a
   query asks for it, because that reads as many posts as the list does. *)
let single_post_row ~(auth : authorized) ~marks (post : Board.post) =
  let post_id = Board.Post_id.to_string post.id in
  post_row ~auth
    ~author_karma:
      (on_demand ~name:"Graphql_board.boardPost.karma" (fun () ->
           Board_dispatch.get_agent_karma ~reader:auth.reader
             ~agent_name:(Board.Agent_id.to_string post.author)))
    ~marks
    ~chain:
      (on_demand ~name:"Graphql_board.boardPost.chain" (fun () ->
           Hashtbl.find_opt
             (snd (read_succession_chains ~reader:auth.reader))
             post_id))
    post

(* The thread of [boardPost] and the [BoardComment] Node make their rows
   here. *)
let comment_row ~(auth : authorized) ~marks (comment : Board.comment) =
  let target =
    (Board.Reaction_comment, Board.Comment_id.to_string comment.id)
  in
  {
    cr_comment = comment;
    cr_current_vote = current_vote_of marks target;
    cr_reactions = reactions_of marks target;
    cr_attachments = attachments_of ~auth comment.attachment_ids;
  }

(* The lookup refuses posts that were not all read, as [boardPost] does: a
   post missing from them is not known to be absent. *)
let load_post (auth : authorized) post_id =
  let post_id = Board.Post_id.to_string post_id in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      match
        Board_dispatch.read_post_for_evidence ~reader:auth.reader ~post_id
      with
      | Error error ->
          loaded_of_board_error (Board.board_error_of_read_error error)
      | Ok post ->
          let marks = page_marks ~auth [ (Board.Reaction_post, post_id) ] in
          Graphql_node_ref.Found (single_post_row ~auth ~marks post))

let load_comment (auth : authorized) comment_id =
  let comment_id = Board.Comment_id.to_string comment_id in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      match Board_dispatch.get_comment ~reader:auth.reader ~comment_id with
      | Error error -> loaded_of_board_error error
      | Ok comment ->
          let marks =
            page_marks ~auth [ (Board.Reaction_comment, comment_id) ]
          in
          Graphql_node_ref.Found (comment_row ~auth ~marks comment))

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
let load_attachment { store; reads_attachment } id =
  let unreadable error =
    Log.Misc.error "attachment read failed: %s"
      (Attachment_store.get_error_to_string error);
    Graphql_node_ref.Failed (Gql_field_error.Failed "attachment unreadable")
  in
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Attachment_store.get_meta store ~id)
  with
  | Ok None -> Graphql_node_ref.Hidden
  | Ok (Some meta) -> (
      match reads_attachment store meta with
      | Ok true -> Graphql_node_ref.Found meta
      | Ok false ->
          Graphql_node_ref.Forbidden "ephemeral attachment belongs to another keeper"
      | Error error -> unreadable error)
  | Error error -> unreadable error

let make_bundle ~authorize =
  let sub_board_access_typ =
    Schema.enum "BoardSubBoardAccess"
      ~values:
        [ Schema.enum_value "OPEN" ~value:Board.Open
        ; Schema.enum_value "MEMBERS_ONLY" ~value:Board.Members_only
        ; Schema.enum_value "OWNER_ONLY" ~value:Board.Owner_only
        ]
  in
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
  let sort_order_values =
    [ Schema.enum_value "HOT" ~value:Board_dispatch.Hot
    ; Schema.enum_value "TRENDING" ~value:Board_dispatch.Trending
    ; Schema.enum_value "RECENT" ~value:Board_dispatch.Recent
    ; Schema.enum_value "UPDATED" ~value:Board_dispatch.Updated
    ; Schema.enum_value "DISCUSSED" ~value:Board_dispatch.Discussed
    ]
  in
  let sort_order_typ =
    Schema.enum "BoardSortOrder" ~values:sort_order_values
  in
  let sort_order_arg =
    Arg.enum "BoardSortOrder" ~values:sort_order_values
  in
  let vote_direction_typ =
    Schema.enum "BoardVoteDirection"
      ~values:
        [ Schema.enum_value "UP" ~value:Board.Up
        ; Schema.enum_value "DOWN" ~value:Board.Down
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
  let succession_chain_scope_typ =
    Schema.enum "BoardSuccessionChainScope"
      ~values:
        [ Schema.enum_value "FULL" ~value:Chain_scope_full
        ; Schema.enum_value "BOUNDED" ~value:Chain_scope_bounded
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
        ; Schema.field "source"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (o : Board.post_origin) -> o.source)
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
        ; Schema.field "closedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Board.post_close_state) -> c.closed_at)
        ; Schema.field "closedAtIso"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Board.post_close_state) ->
              Masc_domain.iso8601_of_unix_seconds c.closed_at)
        ; Schema.field "successorId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : Board.post_close_state) ->
              Option.map Board.Post_id.to_string c.successor_id)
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
        ; Schema.field "recentUserIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Board.reaction_summary) ->
              List.map Board.Agent_id.to_string s.recent_user_ids)
        ]
  in
  let attachment_typ =
    Schema.obj "Attachment"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) ->
              Graphql_node_ref.(encode (Attachment m.id)))
        ; Schema.field "attachmentId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) -> m.id)
        ; Schema.field "sha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) -> m.sha256)
        ; Schema.field "url"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) ->
              Attachment_store.url_of_id m.id)
        ; Schema.field "mimeType"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) -> m.mime_type)
        ; Schema.field "kind"
            ~typ:(Schema.non_null attachment_media_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) ->
              attachment_media_kind_of m.kind)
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
        ; Schema.field "createdAtUnix"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) -> m.created_at_unix)
        ; Schema.field "retention"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : Attachment_store.meta) ->
              Attachment_store.retention_to_wire_string m.retention)
        ]
  in
  let post_typ =
    Schema.obj "BoardPost"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) ->
              Graphql_node_ref.(encode (Board (Post r.pr_post.id))))
        ; Schema.field "postId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) ->
              Board.Post_id.to_string r.pr_post.id)
        ; Schema.field "author"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) ->
              Board.Agent_id.to_string r.pr_post.author)
        ; Schema.field "authorKarma"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> Lazy.force r.pr_author_karma)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.title)
        ; Schema.field "body"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.body)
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
        ; Schema.field "isSignal"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> Board.is_signal_post r.pr_post)
        ; Schema.field "classificationReason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) ->
              Board.post_classification_reason r.pr_post)
        ; Schema.field "hearth"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.hearth)
        ; Schema.field "threadId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.thread_id)
        ; Schema.field "pinned"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.pinned)
        ; Schema.field "votesUp"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.votes_up)
        ; Schema.field "votesDown"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.votes_down)
        ; Schema.field "votes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) ->
              r.pr_post.votes_up - r.pr_post.votes_down)
        ; Schema.field "currentVote"
            ~typ:vote_direction_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> Lazy.force r.pr_current_vote)
        ; Schema.field "replyCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.reply_count)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.created_at)
        ; Schema.field "createdAtIso"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) ->
              Masc_domain.iso8601_of_unix_seconds r.pr_post.created_at)
        ; Schema.field "contentUpdatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.content_updated_at)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.updated_at)
        ; Schema.field "updatedAtIso"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) ->
              Masc_domain.iso8601_of_unix_seconds r.pr_post.updated_at)
        ; Schema.field "expiresAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.expires_at)
        ; Schema.field "origin"
            ~typ:post_origin_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.origin)
        ; Schema.field "closed"
            ~typ:post_close_state_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.closed)
        ; Schema.field "flair"
            ~typ:flair_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> Board.extract_flair r.pr_post.body)
        ; Schema.field "reactions"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null reaction_summary_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> Lazy.force r.pr_reactions)
        ; Schema.field "supportedReactionEmojis"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (_ : post_row) -> Board.board_reaction_emojis)
        ; Schema.field "attachmentIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> r.pr_post.attachment_ids)
        ; Schema.field "attachments"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null attachment_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) -> Lazy.force r.pr_attachments)
        ; Schema.field "metaJson"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) ->
              Option.map Yojson.Safe.to_string r.pr_post.meta_json)
        ; Schema.field "successionChainRootId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) ->
              Option.map fst (Lazy.force r.pr_chain))
        ; Schema.field "chainDepth"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : post_row) ->
              match Lazy.force r.pr_chain with
              | Some (_, depth) -> depth
              | None -> 0)
        ]
  in
  let comment_typ =
    Schema.obj "BoardComment"
      ~fields:
        [ Schema.field "id"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) ->
              Graphql_node_ref.(encode (Board (Comment r.cr_comment.id))))
        ; Schema.field "commentId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) ->
              Board.Comment_id.to_string r.cr_comment.id)
        ; Schema.field "postId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) ->
              Board.Post_id.to_string r.cr_comment.post_id)
        ; Schema.field "parentId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) ->
              Option.map Board.Comment_id.to_string r.cr_comment.parent_id)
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
        ; Schema.field "expiresAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) -> r.cr_comment.expires_at)
        ; Schema.field "votesUp"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) -> r.cr_comment.votes_up)
        ; Schema.field "votesDown"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) -> r.cr_comment.votes_down)
        ; Schema.field "votes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) ->
              r.cr_comment.votes_up - r.cr_comment.votes_down)
        ; Schema.field "currentVote"
            ~typ:vote_direction_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) -> Lazy.force r.cr_current_vote)
        ; Schema.field "reactions"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null reaction_summary_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) -> Lazy.force r.cr_reactions)
        ; Schema.field "supportedReactionEmojis"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (_ : comment_row) -> Board.board_reaction_emojis)
        ; Schema.field "attachmentIds"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) -> r.cr_comment.attachment_ids)
        ; Schema.field "attachments"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null attachment_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_row) -> Lazy.force r.cr_attachments)
        ]
  in
  let comment_context_item_typ =
    Schema.obj "BoardCommentContextItem"
      ~fields:
        [ Schema.field "threadOffset"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_context_row) -> r.ccr_thread_offset)
        ; Schema.field "comment"
            ~typ:(Schema.non_null comment_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : comment_context_row) -> r.ccr_comment)
        ]
  in
  let comment_page_info_typ =
    Schema.obj "BoardCommentPageInfo"
      ~fields:
        [ Schema.field "offset"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.Comment_page.Position.t) -> p.offset)
        ; Schema.field "returned"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.Comment_page.Position.t) -> p.returned)
        ; Schema.field "total"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.Comment_page.Position.t) -> p.total)
        ; Schema.field "hasMore"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.Comment_page.Position.t) ->
              Option.is_some p.next_offset)
        ; Schema.field "nextOffset"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (p : Board.Comment_page.Position.t) -> p.next_offset)
        ]
  in
  let comment_intake_open_typ =
    Schema.obj "BoardCommentIntakeOpen"
      ~fields:
        [ Schema.field "open"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let comment_intake_closed_typ =
    Schema.obj "BoardCommentIntakeClosed"
      ~fields:
        [ Schema.field "closed"
            ~typ:(Schema.non_null post_close_state_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (state : Board.post_close_state) -> state)
        ]
  in
  let comment_intake_typ : (_, [ `BoardCommentIntake ]) Schema.abstract_typ =
    Schema.union "BoardCommentIntake"
  in
  let comment_intake_as_open =
    Schema.add_type comment_intake_typ comment_intake_open_typ
  in
  let comment_intake_as_closed =
    Schema.add_type comment_intake_typ comment_intake_closed_typ
  in
  let wrap_comment_intake = function
    | Board.Takes_comments -> comment_intake_as_open ()
    | Board.Closed_to_comments state -> comment_intake_as_closed state
  in
  let post_found_typ =
    Schema.obj "BoardPostFound"
      ~fields:
        [ Schema.field "post"
            ~typ:(Schema.non_null post_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : post_found) -> f.pf_post)
        ; Schema.field "comments"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null comment_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : post_found) -> f.pf_comments)
        ; Schema.field "commentPage"
            ~typ:(Schema.non_null comment_page_info_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : post_found) -> f.pf_comment_page)
        ; Schema.field "commentContext"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null comment_context_item_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (f : post_found) -> f.pf_comment_context)
        ; Schema.field "commentRevision"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (f : post_found) -> f.pf_comment_revision)
        ; Schema.field "commentIntake"
            ~typ:(Schema.non_null comment_intake_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (f : post_found) ->
              wrap_comment_intake f.pf_comment_intake)
        ]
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
  let post_invalid_page_typ =
    Schema.obj "BoardPostInvalidPage"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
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
  let post_result_as_found = Schema.add_type post_result_typ post_found_typ in
  let post_result_as_not_found =
    Schema.add_type post_result_typ post_not_found_typ
  in
  let post_result_as_invalid_page =
    Schema.add_type post_result_typ post_invalid_page_typ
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
        ; Schema.field "subBoardId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (sb : Board.sub_board) ->
              Board.Sub_board_id.to_string sb.id)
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
        ; Schema.field "owner"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (sb : Board.sub_board) ->
              Board.Agent_id.to_string sb.owner)
        ; Schema.field "members"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (sb : Board.sub_board) ->
              List.map Board.Agent_id.to_string sb.members)
        ; Schema.field "access"
            ~typ:(Schema.non_null sub_board_access_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (sb : Board.sub_board) -> sb.access)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (sb : Board.sub_board) -> sb.created_at)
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
  let posts_page_typ =
    Schema.obj "BoardPostsPage"
      ~fields:
        [ Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) -> p.pp_generated_at)
        ; Schema.field "posts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null post_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) -> p.pp_posts)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) -> List.length p.pp_posts)
        ; Schema.field "limit"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) -> p.pp_limit)
        ; Schema.field "offset"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) -> p.pp_offset)
        ; Schema.field "hasMore"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) -> p.pp_has_more)
        ; Schema.field "total"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) -> p.pp_total)
        ; Schema.field "sortBy"
            ~typ:(Schema.non_null sort_order_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) -> p.pp_sort_by)
        ; Schema.field "signalOnly"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) -> p.pp_signal_only)
        ; Schema.field "filteredOutCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) -> p.pp_filtered_out_count)
        ; Schema.field "signalScanTruncated"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) -> p.pp_signal_scan_truncated)
        ; Schema.field "successionChainScope"
            ~typ:(Schema.non_null succession_chain_scope_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : posts_page) ->
              Lazy.force p.pp_succession_chain_scope)
        ]
  in
  let board_sub_boards_field =
    Schema.io_field "boardSubBoards"
      ~typ:(Schema.non_null sub_boards_result_typ)
      ~args:Arg.[]
      ~resolve:(fun info () ->
        match authorize info.Schema.ctx ~field:"boardSubBoards" with
        | Error msg -> Error msg
        | Ok auth -> (
            match read_sub_boards auth with
            | Ok sub_boards -> Ok (sub_boards_as_ready sub_boards)
            | Error detail -> Ok (sub_boards_as_unavailable detail)))
  in
  let board_post_field =
    Schema.io_field "boardPost"
      ~typ:(Schema.non_null post_result_typ)
      ~args:
        Arg.
          [ Arg.arg "commentFocus" ~typ:Arg.string
          ; Arg.arg "commentLimit" ~typ:Arg.int
          ; Arg.arg "commentOffset" ~typ:Arg.int
          ; Arg.arg "id" ~typ:(Arg.non_null Arg.string)
          ]
      ~resolve:(fun info () comment_focus comment_limit comment_offset post_id ->
        match authorize info.Schema.ctx ~field:"boardPost" with
        | Error msg -> Error msg
        | Ok auth -> (
            match build_comment_request ~comment_offset ~comment_limit with
            | Error err ->
                Ok
                  (post_result_as_invalid_page
                     (Board.Comment_page.request_error_to_string err))
            | Ok comment_request ->
                let focused_comment = String_util.option_trim comment_focus in
                Ok
                  (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
                     (fun () ->
                       match
                         Board_dispatch.get_post_and_comments
                           ~reader:auth.reader ~post_id
                       with
                       | Error (Board.Io_error _ as err) ->
                           post_result_as_unavailable
                             (Board_tool_format.board_error_to_string err)
                       | Error
                           ( Board.Invalid_id _
                           | Board.Post_not_found _
                           | Board.Comment_not_found _
                           | Board.Validation_error _
                           | Board.Already_voted _
                           | Board.Already_exists _
                           | Board.Unauthorized _
                           | Board.Recipient_lookup_failed _ ) ->
                           post_result_as_not_found post_id
                       | Ok (post, comments) -> (
                           let canonical_post_id =
                             Board.Post_id.to_string post.id
                           in
                           let _, comment_positions =
                             List.fold_left
                               (fun (offset, acc) (comment : Board.comment) ->
                                 ( offset + 1
                                 , Comment_id_map.add
                                     (Board.Comment_id.to_string comment.id)
                                     offset acc ))
                               (0, Comment_id_map.empty) comments
                           in
                           let comment_revision = comment_revision_of comments in
                           match
                             Board.Comment_page.select
                               ~comment_id_of:(fun (c : Board.comment) ->
                                 Some (Board.Comment_id.to_string c.id))
                               comment_request comments
                           with
                           | Board.Comment_page.Offset_out_of_range
                               { requested; total } ->
                               post_result_as_invalid_page
                                 (Printf.sprintf
                                    "comment_offset %d is past the end of a \
                                     thread with %d comments"
                                    requested total)
                           | Board.Comment_page.Comment_not_found
                               { comment_id; _ } ->
                               post_result_as_invalid_page
                                 (Printf.sprintf
                                    "comment %s is not in this thread"
                                    (Board.Comment_id.to_string comment_id))
                           | Board.Comment_page.Page page ->
                               let context_comments =
                                 board_comment_context ~focused_comment comments
                                   page.items
                               in
                               let reaction_targets =
                                 (Board.Reaction_post, canonical_post_id)
                                 :: List.map
                                      (fun (c : Board.comment) ->
                                        ( Board.Reaction_comment
                                        , Board.Comment_id.to_string c.id ))
                                      context_comments
                               in
                               let marks = page_marks ~auth reaction_targets in
                               let post_row = single_post_row ~auth ~marks post in
                               let context_rows_rev, context_by_id =
                                 List.fold_left
                                   (fun (acc_rows, acc_map) (c : Board.comment) ->
                                     let cid = Board.Comment_id.to_string c.id in
                                     let row =
                                       comment_row ~auth ~marks c
                                     in
                                     let thread_offset =
                                       match
                                         Comment_id_map.find_opt cid
                                           comment_positions
                                       with
                                       | Some pos -> pos
                                       | None -> 0
                                     in
                                     ( {
                                         ccr_thread_offset = thread_offset;
                                         ccr_comment = row;
                                       }
                                       :: acc_rows
                                     , Comment_id_map.add cid row acc_map ))
                                   ([], Comment_id_map.empty) context_comments
                               in
                               let comment_context = List.rev context_rows_rev in
                               let page_comments =
                                 List.map
                                   (fun (c : Board.comment) ->
                                     let cid = Board.Comment_id.to_string c.id in
                                     match
                                       Comment_id_map.find_opt cid context_by_id
                                     with
                                     | Some row -> row
                                     | None ->
                                         comment_row ~auth ~marks c)
                                   page.items
                               in
                               let comment_intake =
                                 Board.comment_intake post
                               in
                               post_result_as_found
                                 {
                                   pf_post = post_row;
                                   pf_comments = page_comments;
                                   pf_comment_page =
                                     Board.Comment_page.Position.of_page page;
                                   pf_comment_context = comment_context;
                                   pf_comment_revision = comment_revision;
                                   pf_comment_intake = comment_intake;
                                 })))))
  in
  let board_posts_field =
    Schema.io_field "boardPosts"
      ~typ:(Schema.non_null posts_page_typ)
      ~args:
        Arg.
          [ Arg.arg "author" ~typ:Arg.string
          ; Arg.arg "excludeAutomation" ~typ:Arg.bool
          ; Arg.arg "excludeSystem" ~typ:Arg.bool
          ; Arg.arg "hearth" ~typ:Arg.string
          ; Arg.arg "limit" ~typ:Arg.int
          ; Arg.arg "offset" ~typ:Arg.int
          ; Arg.arg "query" ~typ:Arg.string
          ; Arg.arg "signalOnly" ~typ:Arg.bool
          ; Arg.arg "sortBy" ~typ:sort_order_arg
          ; Arg.arg "subBoard" ~typ:Arg.string
          ]
      ~resolve:(fun
          info
          ()
          author
          exclude_automation
          exclude_system
          hearth
          limit
          offset
          query
          signal_only
          sort_by
          sub_board
        ->
        match authorize info.Schema.ctx ~field:"boardPosts" with
        | Error msg -> Error msg
        | Ok auth ->
            let exclude_automation =
              Option.value ~default:false exclude_automation
            in
            let exclude_system = Option.value ~default:false exclude_system in
            let signal_only = Option.value ~default:false signal_only in
            let sort_by = Option.value ~default:Board_dispatch.Hot sort_by in
            let limit =
              Option.value ~default:100 limit
              |> Server_utils.clamp ~min_v:1 ~max_v:500
            in
            let offset =
              Option.value ~default:0 offset
              |> Server_utils.clamp ~min_v:0 ~max_v:5000
            in
            let author_filter = String_util.option_trim author in
            let text_query = String_util.option_trim query in
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                let build_page ~effective_hearth =
                  let fetch ~exclude_system ~exclude_automation fetch_limit =
                    Board_dispatch.list_posts ~reader:auth.reader
                      ?hearth:effective_hearth ~sort_by ~exclude_system
                      ~exclude_automation ?author_filter ?text_query
                      ~limit:fetch_limit ()
                  in
                  let ( paged
                      , has_more
                      , total
                      , filtered_out_count
                      , signal_scan_truncated ) =
                    if signal_only then
                      let page =
                        scan_signal_page ~exclude_automation ~offset ~limit
                          (fetch ~exclude_system:false ~exclude_automation:false)
                      in
                      ( page.sp_paged
                      , page.sp_has_more
                      , None
                      , page.sp_filtered_out_count
                      , page.sp_signal_scan_truncated )
                    else
                      let base_fetch =
                        Server_utils.board_fetch_limit ~exclude_system
                          ~exclude_automation ~limit ~offset
                      in
                      let posts =
                        fetch ~exclude_system ~exclude_automation
                          (base_fetch + 1)
                      in
                      let fetched_len = List.length posts in
                      let has_more = fetched_len > offset + limit in
                      ( posts
                        |> List.drop offset
                        |> List.take limit
                      , has_more
                      , (if has_more then None else Some fetched_len)
                      , 0
                      , false )
                  in
                  let chains =
                    on_demand ~name:"Graphql_board.boardPosts.chains" (fun () ->
                        read_succession_chains ~reader:auth.reader)
                  in
                  let karma_map =
                    on_demand ~name:"Graphql_board.boardPosts.karma" (fun () ->
                        Board_dispatch.get_all_karma ~reader:auth.reader ())
                  in
                  let karma_of author_name =
                    lazy
                      (Option.value ~default:0
                         (List.assoc_opt author_name (Lazy.force karma_map)))
                  in
                  let reaction_targets =
                    List.map
                      (fun (p : Board.post) ->
                        (Board.Reaction_post, Board.Post_id.to_string p.id))
                      paged
                  in
                  let marks = page_marks ~auth reaction_targets in
                  let post_rows =
                    List.map
                      (fun (p : Board.post) ->
                        post_row ~auth
                          ~author_karma:
                            (karma_of (Board.Agent_id.to_string p.author))
                          ~marks
                          ~chain:
                            (lazy
                              (Hashtbl.find_opt
                                 (snd (Lazy.force chains))
                                 (Board.Post_id.to_string p.id)))
                          p)
                      paged
                  in
                  {
                    pp_generated_at = Masc_domain.now_iso ();
                    pp_posts = post_rows;
                    pp_limit = limit;
                    pp_offset = offset;
                    pp_has_more = has_more;
                    pp_total = total;
                    pp_sort_by = sort_by;
                    pp_signal_only = signal_only;
                    pp_filtered_out_count = filtered_out_count;
                    pp_signal_scan_truncated = signal_scan_truncated;
                    pp_succession_chain_scope = lazy (fst (Lazy.force chains));
                  }
                in
                match
                  resolve_hearth_filter ~reader:auth.reader ~hearth ~sub_board
                with
                | Error msg -> Error (Gql_field_error.Failed msg)
                | Ok Filter_empty_sub_board ->
                    Ok
                      {
                        pp_generated_at = Masc_domain.now_iso ();
                        pp_posts = [];
                        pp_limit = limit;
                        pp_offset = offset;
                        pp_has_more = false;
                        pp_total = (if signal_only then None else Some 0);
                        pp_sort_by = sort_by;
                        pp_signal_only = signal_only;
                        pp_filtered_out_count = 0;
                        pp_signal_scan_truncated = false;
                        pp_succession_chain_scope = Lazy.from_val Chain_scope_full;
                      }
                | Ok Filter_none -> Ok (build_page ~effective_hearth:None)
                | Ok (Filter_hearth h) ->
                    Ok (build_page ~effective_hearth:(Some h))))
  in
  {
    query_fields =
      [ board_sub_boards_field; board_post_field; board_posts_field ];
    post_typ;
    comment_typ;
    sub_board_typ;
    attachment_typ;
  }
