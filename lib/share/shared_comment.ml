(* A Board comment as the shared routes show it. See shared_comment.mli. *)

type t =
  { id : string
  ; post_id : string
  ; parent_id : string option
  ; author : string
  ; body : string
  ; created_at : float
  ; votes_up : int
  ; votes_down : int
  ; attachment_ids : string list
  }

let of_comment ~post (comment : Board.comment) =
  let post_id = Board.Post_id.to_string comment.post_id in
  if String.equal post_id (Shared_post.id post)
  then
    Some
      { id = Board.Comment_id.to_string comment.id
      ; post_id
      ; parent_id = Option.map Board.Comment_id.to_string comment.parent_id
      ; author = Board.Agent_id.to_string comment.author
      ; body = comment.content
      ; created_at = comment.created_at
      ; votes_up = comment.votes_up
      ; votes_down = comment.votes_down
      ; attachment_ids = comment.attachment_ids
      }
  else None
;;

let attachment_ids t = t.attachment_ids

let to_yojson ~attachment_meta t : Yojson.Safe.t =
  `Assoc
    [ "id", `String t.id
    ; "post_id", `String t.post_id
    ; ( "parent_id"
      , (match t.parent_id with
         | Some parent_id -> `String parent_id
         | None -> `Null) )
    ; "author", `String t.author
    ; "body", `String t.body
    ; "created_at", `Float t.created_at
    ; "votes_up", `Int t.votes_up
    ; "votes_down", `Int t.votes_down
    ; "attachment_ids", `List (List.map (fun id -> `String id) t.attachment_ids)
    ; "attachments", Shared_attachment_ref.to_yojson ~attachment_meta t.attachment_ids
    ]
;;
