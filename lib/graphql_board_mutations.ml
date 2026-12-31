open Result.Syntax
module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Failure = Board.Post_publication_failure

type entry_ref =
  | Post_entry of Board_types.Post_id.t
  | Comment_entry of Board_types.Comment_id.t

let wrong_id name expected =
  Error
    (Gql_field_error.Failed
       (Printf.sprintf "%s is not the id of a %s" name expected))

let read_post_id name id =
  match Graphql_node_ref.decode_board id with
  | Some (Post post_id) -> Ok post_id
  | Some (Comment _ | Sub_board _) | None -> wrong_id name "BoardPost"

let read_comment_id name id =
  match Graphql_node_ref.decode_board id with
  | Some (Comment comment_id) -> Ok comment_id
  | Some (Post _ | Sub_board _) | None -> wrong_id name "BoardComment"

let read_entry_ref name id =
  match Graphql_node_ref.decode_board id with
  | Some (Post post_id) -> Ok (Post_entry post_id)
  | Some (Comment comment_id) -> Ok (Comment_entry comment_id)
  | Some (Sub_board _) | None -> wrong_id name "BoardPost or a BoardComment"

let detail_of_error = function
  | Board.Post_not_found _ -> "This post is no longer on the Board."
  | Board.Comment_not_found _ -> "This comment is no longer on the Board."
  | ( Board.Invalid_id _
    | Board.Io_error _
    | Board.Validation_error _
    | Board.Already_voted _
    | Board.Already_exists _
    | Board.Unauthorized _
    | Board.Recipient_lookup_failed _ ) as error ->
      Board_tool_format.board_error_to_string error

(* Even an Admin cannot read a Direct post between others. A write must
   not disclose whether a hidden post exists. *)
let require_visible (auth : Graphql_board.authorized) ~post_id =
  Board_dispatch.read_post_for_evidence ~reader:auth.reader ~post_id
  |> Result.map (fun (_ : Board.post) -> ())
  |> Result.map_error Board.board_error_of_read_error

let check_revision ~expected post =
  if String.equal expected (Graphql_board.author_revision post) then Ok ()
  else Error (Board.Validation_error "The post changed. Read it again before submitting.")

let edit_post (auth : Graphql_board.authorized) ~post_id ~expected ~title ~body =
  let* () = require_visible auth ~post_id in
  if String_util.is_blank title || String_util.is_blank body then
    Error (Board.Validation_error "A post needs both a title and a body.")
  else
    Board_dispatch.update_post_with_unresolved ~post_id ~editor:auth.actor
      ~content:body ~title ~body ~check_current:(check_revision ~expected) ()

type closure_change =
  | Close of { summary : string; successor : string option }
  | Reopen

let change_closure (auth : Graphql_board.authorized) ~post_id ~expected change =
  let* actor = Board.Agent_id.of_string auth.actor in
  let action = match change with Close _ -> `Close | Reopen -> `Reopen in
  (* The dashboard acts on the decision it showed the author. The writer
     calls this with the current row under the same lock as the change. *)
  let authorize post =
    let* () =
      Masc_board_handlers.Board_access.authorize_closure
        ~reader:auth.reader ~action ~actor post
    in
    let* () = check_revision ~expected post in
    match change, post.closed with
    | Close _, None | Reopen, Some _ -> Ok ()
    | Close _, Some _ -> Error (Board.Validation_error "This post is already closed.")
    | Reopen, None -> Error (Board.Validation_error "This post is already open.")
  in
  match change with
  | Reopen -> Board_dispatch.reopen ~authorize ~post_id
  | Close { summary; successor } ->
      let* successor =
        match successor with
        | None -> Ok Board.No_successor
        | Some next ->
            let* () = require_visible auth ~post_id:next in
            Ok (Board.Successor next)
      in
      Board_dispatch.set_closed ~authorize ~post_id ~closed_by:auth.actor
        ~successor ~summary ()

let set_pinned auth ~post_id ~pinned =
  let* () = require_visible auth ~post_id in
  Board_dispatch.set_pinned ~post_id ~pinned

let delete_post auth ~post_id =
  let* () = require_visible auth ~post_id in
  Board_dispatch.delete_post ~authorization:Board.Operator_deletion ~post_id

let cast_vote (auth : Graphql_board.authorized) target direction =
  let voted =
    match target with
    | Post_entry id ->
        Board_dispatch.vote ~reader:auth.reader ~voter:auth.actor
          ~post_id:(Board.Post_id.to_string id) ~direction
    | Comment_entry id ->
        Board_dispatch.vote_comment ~reader:auth.reader ~voter:auth.actor
          ~comment_id:(Board.Comment_id.to_string id) ~direction
  in
  match voted with
  (* The caller's vote already stands the way they ask for it. *)
  | Ok (_ : int) | Error (Board.Already_voted _) -> Ok ()
  | Error
      (( Board.Invalid_id _
       | Board.Post_not_found _
       | Board.Comment_not_found _
       | Board.Io_error _
       | Board.Validation_error _
       | Board.Already_exists _
       | Board.Unauthorized _
       | Board.Recipient_lookup_failed _ ) as error) ->
      Error error

let reaction_target_args = function
  | Post_entry id -> (Board.Reaction_post, Board.Post_id.to_string id)
  | Comment_entry id -> (Board.Reaction_comment, Board.Comment_id.to_string id)

let toggle_reaction (auth : Graphql_board.authorized) target emoji =
  let target_type, target_id = reaction_target_args target in
  Board_dispatch.toggle_reaction ~reader:auth.reader ~target_type ~target_id
    ~user_id:auth.actor ~emoji
  |> Result.map (fun (_ : Board_dispatch.reaction_write) -> ())

let set_reaction (auth : Graphql_board.authorized) target emoji active =
  let target_type, target_id = reaction_target_args target in
  Board_dispatch.set_reaction ~reader:auth.reader ~target_type ~target_id
    ~user_id:auth.actor ~emoji ~active
  |> Result.map (fun (_ : Board_dispatch.reaction_write) -> ())

let add_comment (auth : Graphql_board.authorized) ~post_id ~parent_id ~content
    ~uploads =
  let post_id = Board.Post_id.to_string post_id in
  let parent_id = Option.map Board.Comment_id.to_string parent_id in
  let* () =
    if String.equal (String.trim content) "" then
      Error "Content must not be empty"
    else Ok ()
  in
  let* attachment_ids =
    match uploads with
    | [] -> Ok []
    | uploads ->
        (* An upload is kept from here on, so the comment's place is checked
           first. *)
        let* visibility =
          Board_dispatch.require_readable_reply_target ~reader:auth.reader
            ~post_id ~parent_id ~promotes_attachments:true
          |> Result.map_error detail_of_error
        in
        (* A durable upload can be read by any member who has its id. *)
        (match visibility with
         | Board.Direct -> Error "Direct replies cannot include workspace attachments."
         | Board.Internal | Board.Public | Board.Unlisted ->
             Board_tool_attachment.promote_uploads ~reader:auth.reader
               ~base_path:auth.base_path uploads)
  in
  Board_dispatch.add_comment ~reader:auth.reader ~post_id ~author:auth.actor
    ~content ?parent_id ~attachment_ids ()
  |> Result.map_error detail_of_error

type creation =
  | Created of Board.post
  | Unconfirmed of string
  | Not_created of string

type publication =
  | Workspace_post of string list
  | Direct_post of string list * Board.Direct_submission.t option

let direct_submission = function
  | None -> Ok None
  | Some (raw, mode) ->
      let+ id =
        Board.Direct_submission.of_string raw
        |> Result.map_error (fun _ -> "The Direct submission id must be a UUIDv7.")
      in
      Some
        (match mode with
         | `Publish -> Board.Direct_submission.Publish id
         | `Recover -> Board.Direct_submission.Recover id)

let rec reader_ids acc = function
  | [] -> Ok (List.rev acc)
  | raw :: rest ->
      let* id = Board.Agent_id.of_string raw |> Result.map_error detail_of_error in
      reader_ids (id :: acc) rest

let create_post (auth : Graphql_board.authorized) ~title ~body ~hearth publication =
  if String.equal (String.trim title) "" || String.equal (String.trim body) "" then
    Not_created "A post needs both a title and a body."
  else
    let prepare = function
      | Workspace_post uploads ->
          let+ ids =
            Board_tool_attachment.promote_uploads ~reader:auth.reader
              ~base_path:auth.base_path uploads
          in
          Board.Internal, None, None, ids
      | Direct_post (names, submission) ->
          let+ targets = reader_ids [] names in
          Board.Direct, Some targets, submission, []
    in
    match prepare publication with
    | Error detail -> Not_created detail
    | Ok (visibility, confirmed_direct_targets, submission, attachment_ids) -> (
        match
          Board_dispatch.create_post_with_unresolved ?confirmed_direct_targets ?submission
            ~author:auth.actor ~title
            ~body ~content:body ~post_kind:Board.Human_post
            ~visibility
            ~ttl_hours:Board.Limits.default_ttl_hours
            ?hearth:(String_util.option_trim hearth) ~attachment_ids ()
        with
        | Ok (creation : Board.post_creation) ->
            (match creation.publication with
             | Board.Published -> Created creation.post
             | Board.Recovered ->
                 if Masc_board_handlers.Board_access.can_read ~reader:auth.reader creation.post
                 then Created creation.post
                 else Not_created "This Direct post is unavailable.")
        | Error failure -> (
            let detail =
              match Failure.cause failure with
              | Failure.Board_error error -> detail_of_error error
              | Failure.Raised _ -> Failure.to_string failure
            in
            match
              (Failure.committed failure, Failure.effect_disposition failure)
            with
            | None, Failure_effect.Proven_pre_effect ->
                (* A failed lookup says nothing about the earlier write. *)
                (match submission, Failure.cause failure with
                 | Some (Board.Direct_submission.Recover _),
                   (Failure.Board_error (Board.Io_error _ | Board.Recipient_lookup_failed _)
                   | Failure.Raised _) -> Unconfirmed detail
                 | (None | Some (Board.Direct_submission.Publish _)), _
                 | Some (Board.Direct_submission.Recover _),
                   Failure.Board_error (Board.Invalid_id _ | Board.Post_not_found _
                     | Board.Comment_not_found _ | Board.Validation_error _
                     | Board.Already_voted _ | Board.Already_exists _ | Board.Unauthorized _) ->
                     Not_created detail)
            | Some (_ : Board.post_creation), _
            | ( None
              , ( Failure_effect.Proven_post_effect
                | Failure_effect.Effect_outcome_unknown ) ) ->
                Unconfirmed detail))

(* The change is made by the time it is read back. A read that fails leaves the
   object out of the answer; it does not make the change a failure. *)
let read_back = function
  | Graphql_node_ref.Found row -> Some row
  | Graphql_node_ref.Hidden | Graphql_node_ref.Forbidden _
  | Graphql_node_ref.Failed _ ->
      None

let create_sub_board (auth : Graphql_board.authorized) ~slug ~name ~description
    ~access ~members =
  if String.equal (String.trim name) "" then
    Error (Board.Validation_error "A sub-board needs a name")
  else
    match access, members with
    | Board.Members_only, [] ->
        Error (Board.Validation_error "Name at least one member who can write")
    | (Board.Open | Board.Owner_only), _ :: _ ->
        Error (Board.Validation_error "Only a members-only board takes a member list")
    | Board.Members_only, _ :: _ | (Board.Open | Board.Owner_only), [] ->
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Board_dispatch.create_sub_board ~reader:auth.reader ~owner:auth.actor
              ~slug ~name ~description ~access ~members ())

let make_fields ~authorize (board : _ Graphql_board.bundle) =
  let failed_typ =
    Schema.obj "BoardWriteFailed"
      ~doc:
        "The Board did not confirm the change. The detail tells a person why."
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let entry_written_typ =
    Schema.obj "BoardEntryWritten"
      ~fields:
        [ Schema.field "entry"
            ~doc:
              "The post or comment after the change. Null when it cannot be \
               read back; the change is made all the same."
            ~typ:board.entry_typ
            ~args:Arg.[]
            ~resolve:(fun _ entry -> entry)
        ]
  in
  let entry_result_typ : (_, [ `BoardEntryWriteResult ]) Schema.abstract_typ =
    Schema.union "BoardEntryWriteResult"
  in
  let entry_result_as_written =
    Schema.add_type entry_result_typ entry_written_typ
  in
  let entry_result_as_failed = Schema.add_type entry_result_typ failed_typ in
  let entry_result auth target = function
    | Error error -> entry_result_as_failed (detail_of_error error)
    | Ok () ->
        entry_result_as_written
          (match target with
           | Post_entry id ->
               read_back (Graphql_board.load_post auth id)
               |> Option.map board.post_as_entry
           | Comment_entry id ->
               read_back (Graphql_board.load_comment auth id)
               |> Option.map board.comment_as_entry)
  in
  let comment_added_typ =
    Schema.obj "BoardCommentAdded"
      ~fields:
        [ Schema.field "comment"
            ~typ:(Schema.non_null board.comment_typ)
            ~args:Arg.[]
            ~resolve:(fun _ comment -> comment)
        ]
  in
  let comment_result_typ : (_, [ `AddBoardCommentResult ]) Schema.abstract_typ =
    Schema.union "AddBoardCommentResult"
  in
  let comment_result_as_added =
    Schema.add_type comment_result_typ comment_added_typ
  in
  let comment_result_as_failed =
    Schema.add_type comment_result_typ failed_typ
  in
  let post_created_typ =
    Schema.obj "BoardPostCreated"
      ~fields:
        [ Schema.field "post"
            ~typ:(Schema.non_null board.post_typ)
            ~args:Arg.[]
            ~resolve:(fun _ post -> post)
        ]
  in
  let post_unconfirmed_typ =
    Schema.obj "BoardPostCreationUnconfirmed"
      ~doc:
        "The post may be on the Board, so sending it again can post it twice."
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let creation_result_typ :
      (_, [ `CreateBoardPostResult ]) Schema.abstract_typ =
    Schema.union "CreateBoardPostResult"
  in
  let creation_as_created =
    Schema.add_type creation_result_typ post_created_typ
  in
  let creation_as_unconfirmed =
    Schema.add_type creation_result_typ post_unconfirmed_typ
  in
  let creation_as_failed = Schema.add_type creation_result_typ failed_typ in
  let sub_board_result :
      (_, [ `CreateBoardSubBoardResult ]) Schema.abstract_typ =
    Schema.union "CreateBoardSubBoardResult"
  in
  let sub_board_created = Schema.add_type sub_board_result board.sub_board_typ in
  let sub_board_unconfirmed =
    Schema.add_type sub_board_result
      (Schema.obj "BoardSubBoardCreationUnconfirmed"
         ~fields:
           [ Schema.field "detail" ~typ:(Schema.non_null Schema.string)
               ~args:Arg.[] ~resolve:(fun _ (detail : string) -> detail) ])
  in
  let sub_board_failed = Schema.add_type sub_board_result failed_typ in
  let access_arg =
    Arg.enum "BoardSubBoardAccess"
      ~values:
        (List.map
           (fun access ->
             Schema.enum_value
               (String.uppercase_ascii (Board.sub_board_access_to_string access))
               ~value:access)
           Board_types.all_of_sub_board_access)
  in
  let edited_typ =
    Schema.obj "BoardPostEdited"
      ~fields:
        [ Schema.field "post"
            ~typ:(Schema.non_null board.post_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (post, _) -> post)
        ; Schema.field "unresolvedRecipients"
            ~doc:"Names mentioned in the saved text that did not identify a recipient."
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (_, names) -> names)
        ]
  in
  let edit_result_typ : (_, [ `EditBoardPostResult ]) Schema.abstract_typ =
    Schema.union "EditBoardPostResult"
  in
  let edit_as_edited = Schema.add_type edit_result_typ edited_typ in
  let edit_as_failed = Schema.add_type edit_result_typ failed_typ in
  let post_deleted_typ =
    Schema.obj "BoardPostDeleted"
      ~fields:
        [ Schema.field "deletedId"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (id : string) -> id)
        ]
  in
  let deletion_pending_typ =
    Schema.obj "BoardPostDeletionPending"
      ~doc:
        "The deletion was asked for and its record is not certain yet. Asking \
         again does not settle it."
      ~fields:
        [ Schema.field "deletedId"
            ~doc:"Null while the post is still on the Board."
            ~typ:Schema.guid
            ~args:Arg.[]
            ~resolve:(fun _ (id, _) -> id)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ ((_, detail) : _ * string) -> detail)
        ]
  in
  let deletion_result_typ :
      (_, [ `DeleteBoardPostResult ]) Schema.abstract_typ =
    Schema.union "DeleteBoardPostResult"
  in
  let deletion_as_deleted =
    Schema.add_type deletion_result_typ post_deleted_typ
  in
  let deletion_as_pending =
    Schema.add_type deletion_result_typ deletion_pending_typ
  in
  let deletion_as_failed = Schema.add_type deletion_result_typ failed_typ in
  (* The permission row is found by the name the field has. *)
  let mutation name ~typ ~input resolve =
    Schema.io_field name
      ~typ:(Schema.non_null typ)
      ~args:Arg.[ arg "input" ~typ:(non_null input) ]
      ~resolve:(fun info () input ->
        let* auth = authorize info.Schema.ctx ~field:name in
        resolve auth input)
  in
  let publish auth ~body ~hearth ~title publication =
    Ok
      (match create_post auth ~title ~body ~hearth publication with
       | Created post -> creation_as_created (Graphql_board.row_of_post auth post)
       | Unconfirmed detail -> creation_as_unconfirmed detail
       | Not_created detail -> creation_as_failed detail)
  in
  let submission_mode =
    Arg.enum "BoardDirectSubmissionMode"
      ~values:[
        Schema.enum_value "PUBLISH" ~value:`Publish;
        Schema.enum_value "RECOVER" ~value:`Recover;
      ]
  in
  let submission_input =
    Arg.obj "BoardDirectSubmissionInput"
      ~coerce:(fun id mode -> (id, mode))
      ~fields:Arg.[
        arg "id" ~typ:(non_null string);
        arg "mode" ~typ:(non_null submission_mode);
      ]
  in
  [ mutation "createDirectBoardPost" ~typ:creation_result_typ
      ~input:
        (Arg.obj "CreateDirectBoardPostInput"
           ~coerce:(fun body targets hearth submission title ->
             (body, targets, hearth, submission, title))
           ~fields:
             Arg.
               [ arg "body" ~typ:(non_null string)
               ; arg "confirmedTargets" ~typ:(non_null (list (non_null string)))
               ; arg "hearth" ~typ:string
               ; arg "submission" ~typ:submission_input
               ; arg "title" ~typ:(non_null string)
               ])
      (fun auth (body, targets, hearth, submission, title) ->
        match direct_submission submission with
        | Error reason -> Ok (creation_as_failed reason)
        | Ok submission ->
            publish auth ~body ~hearth ~title (Direct_post (targets, submission)))
  ; mutation "createBoardPost" ~typ:creation_result_typ
      ~input:
        (Arg.obj "CreateBoardPostInput"
           ~coerce:(fun uploads body hearth title ->
             (Option.value ~default:[] uploads, body, hearth, title))
           ~fields:
             Arg.
               [ arg "attachmentIds" ~typ:(list (non_null string))
               ; arg "body" ~typ:(non_null string)
               ; arg "hearth" ~typ:string
               ; arg "title" ~typ:(non_null string)
               ])
      (fun auth (uploads, body, hearth, title) ->
        publish auth ~body ~hearth ~title (Workspace_post uploads))
  ; mutation "createBoardSubBoard" ~typ:sub_board_result
      ~input:
        (Arg.obj "CreateBoardSubBoardInput"
           ~coerce:(fun access description members name slug ->
             (access, Option.value ~default:"" description, members, name, slug))
           ~fields:
             Arg.
               [ arg "access" ~typ:(non_null access_arg)
               ; arg "description" ~typ:string
               ; arg "members" ~typ:(non_null (list (non_null string)))
               ; arg "name" ~typ:(non_null string)
               ; arg "slug" ~typ:(non_null string)
               ])
      (fun auth (access, description, members, name, slug) ->
        Ok
          (match create_sub_board auth ~slug ~name ~description ~access ~members with
           | Ok created -> sub_board_created created
           (* An I/O error can follow an append. Only a new read can settle it. *)
           | Error (Board.Io_error _ as error) ->
               sub_board_unconfirmed (detail_of_error error)
           | Error
               (( Board.Invalid_id _
                | Board.Post_not_found _
                | Board.Comment_not_found _
                | Board.Validation_error _
                | Board.Already_voted _
                | Board.Already_exists _
                | Board.Unauthorized _
                | Board.Recipient_lookup_failed _ ) as error) ->
               sub_board_failed (detail_of_error error)))
  ; mutation "editBoardPost" ~typ:edit_result_typ
      ~input:
        (Arg.obj "EditBoardPostInput"
           ~coerce:(fun body expected id title -> (body, expected, id, title))
           ~fields:
             Arg.
               [ arg "body" ~typ:(non_null string)
               ; arg "expectedAuthorRevision" ~typ:(non_null string)
               ; arg "postId" ~typ:(non_null guid)
               ; arg "title" ~typ:(non_null string)
               ])
      (fun auth (body, expected, id, title) ->
        let+ post_id = read_post_id "postId" id in
        match edit_post auth ~post_id:(Board.Post_id.to_string post_id)
                ~expected ~title ~body with
        | Ok (post, names) -> edit_as_edited (Graphql_board.row_of_post auth post, names)
        | Error error -> edit_as_failed (detail_of_error error))
  ; mutation "addBoardComment" ~typ:comment_result_typ
      ~input:
        (Arg.obj "AddBoardCommentInput"
           ~coerce:(fun uploads content parent_id post_id ->
             (Option.value ~default:[] uploads, content, parent_id, post_id))
           ~fields:
             Arg.
               [ arg "attachmentIds" ~typ:(list (non_null string))
               ; arg "content" ~typ:(non_null string)
               ; arg "parentId" ~typ:guid
               ; arg "postId" ~typ:(non_null guid)
               ])
      (fun auth (uploads, content, parent_id, post_id) ->
        let* post_id = read_post_id "postId" post_id in
        let+ parent_id =
          match parent_id with
          | None -> Ok None
          | Some id -> Result.map Option.some (read_comment_id "parentId" id)
        in
        match add_comment auth ~post_id ~parent_id ~content ~uploads with
        | Ok comment ->
            comment_result_as_added
              (Graphql_board.row_of_comment auth comment
                 ~post:(fun loaded -> Ok (read_back loaded)))
        | Error detail -> comment_result_as_failed detail)
  ; mutation "castBoardVote" ~typ:entry_result_typ
      ~input:
        (Arg.obj "CastBoardVoteInput"
           ~coerce:(fun direction target_id -> (direction, target_id))
           ~fields:
             Arg.
               [ arg "direction"
                   ~typ:
                     (non_null
                        (enum "BoardVoteDirection"
                           ~values:
                             [ Schema.enum_value "UP" ~value:Board.Up
                             ; Schema.enum_value "DOWN" ~value:Board.Down
                             ]))
               ; arg "targetId" ~typ:(non_null guid)
               ])
      (fun auth (direction, target_id) ->
        let+ target = read_entry_ref "targetId" target_id in
        entry_result auth target (cast_vote auth target direction))
  ; mutation "toggleBoardReaction" ~typ:entry_result_typ
      ~input:
        (Arg.obj "ToggleBoardReactionInput"
           ~coerce:(fun emoji target_id -> (emoji, target_id))
           ~fields:
             Arg.
               [ arg "emoji" ~typ:(non_null string)
               ; arg "targetId" ~typ:(non_null guid)
               ])
      (fun auth (emoji, target_id) ->
        let+ target = read_entry_ref "targetId" target_id in
        entry_result auth target (toggle_reaction auth target emoji))
  ; mutation "setBoardReaction" ~typ:entry_result_typ
      ~input:
        (Arg.obj "SetBoardReactionInput"
           ~coerce:(fun active emoji target_id -> (active, emoji, target_id))
           ~fields:
             Arg.
               [ arg "active" ~typ:(non_null bool)
               ; arg "emoji" ~typ:(non_null string)
               ; arg "targetId" ~typ:(non_null guid)
               ])
      (fun auth (active, emoji, target_id) ->
        let+ target = read_entry_ref "targetId" target_id in
        entry_result auth target (set_reaction auth target emoji active))
  ; mutation "closeBoardPost" ~typ:entry_result_typ
      ~input:
        (Arg.obj "CloseBoardPostInput"
           ~coerce:(fun expected id successor summary ->
             (expected, id, Close { summary; successor }))
           ~fields:
             Arg.
               [ arg "expectedAuthorRevision" ~typ:(non_null string)
               ; arg "postId" ~typ:(non_null guid)
               ; arg "successorPostId" ~typ:string
               ; arg "summary" ~typ:(non_null string)
               ])
      (fun auth (expected, id, change) ->
        let+ post_id = read_post_id "postId" id in
        entry_result auth (Post_entry post_id)
          (change_closure auth ~post_id:(Board.Post_id.to_string post_id) ~expected change))
  ; mutation "reopenBoardPost" ~typ:entry_result_typ
      ~input:
        (Arg.obj "ReopenBoardPostInput"
           ~coerce:(fun expected id -> (expected, id))
           ~fields:
             Arg.
               [ arg "expectedAuthorRevision" ~typ:(non_null string)
               ; arg "postId" ~typ:(non_null guid)
               ])
      (fun auth (expected, id) ->
        let+ post_id = read_post_id "postId" id in
        entry_result auth (Post_entry post_id)
          (change_closure auth ~post_id:(Board.Post_id.to_string post_id) ~expected Reopen))
  ; mutation "setBoardPostPinned" ~typ:entry_result_typ
      ~input:
        (Arg.obj "SetBoardPostPinnedInput"
           ~coerce:(fun pinned post_id -> (pinned, post_id))
           ~fields:
             Arg.
               [ arg "pinned" ~typ:(non_null bool)
               ; arg "postId" ~typ:(non_null guid)
               ])
      (fun auth (pinned, post_id) ->
        let+ post_id = read_post_id "postId" post_id in
        entry_result auth (Post_entry post_id)
          (set_pinned auth ~post_id:(Board.Post_id.to_string post_id) ~pinned))
  ; mutation "deleteBoardPost" ~typ:deletion_result_typ
      ~input:
        (Arg.obj "DeleteBoardPostInput" ~coerce:Fun.id
           ~fields:Arg.[ arg "postId" ~typ:(non_null guid) ])
      (fun auth id ->
        let+ post_id = read_post_id "postId" id in
        match delete_post auth ~post_id:(Board.Post_id.to_string post_id) with
        | Ok Board.Durable_deletion -> deletion_as_deleted id
        | Ok (Board.Deletion_persistence_pending detail) ->
            deletion_as_pending (Some id, detail)
        | Ok (Board.Deletion_decision_pending detail) ->
            deletion_as_pending (None, detail)
        | Error error -> deletion_as_failed (detail_of_error error))
  ]
