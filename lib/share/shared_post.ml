(* A Board post as the shared routes show it. See shared_post.mli. *)

type t =
  { id : string
  ; title : string
  ; body : string
  ; author : string
  ; hearth : string
  ; post_kind : string
  ; is_signal : bool
  ; created_at : float
  ; updated_at : float
  ; votes_up : int
  ; votes_down : int
  ; comment_count : int
  ; pinned : bool
  ; closed : (string * float) option
  ; reactions : (string * int) list
  ; attachment_ids : string list
  }

(* The only place that decides. Each visibility is written out, so a new
   visibility stops the build here instead of taking a default. *)
let chosen_hearth config (post : Board.post) =
  match post.visibility with
  | Board.Direct -> None
  | Board.Public | Board.Unlisted | Board.Internal ->
    (match post.hearth with
     | Some hearth when Share_config.mem_hearth config hearth -> Some hearth
     | Some _ | None -> None)
;;

let selected config post = Option.is_some (chosen_hearth config post)

let closed_of_post (post : Board.post) =
  match post.closed with
  | Some { closed_by; closed_at; successor_id = _; summary = _ } ->
    Some (Board.Agent_id.to_string closed_by, closed_at)
  | None -> None
;;

let of_post config ~reactions (post : Board.post) =
  Option.map
    (fun hearth ->
       { id = Board.Post_id.to_string post.id
       ; title = post.title
       ; body = post.body
       ; author = Board.Agent_id.to_string post.author
       ; hearth
       ; post_kind = Board.post_kind_to_string post.post_kind
       ; is_signal = Board.is_signal_post post
       ; created_at = post.created_at
       ; updated_at = post.updated_at
       ; votes_up = post.votes_up
       ; votes_down = post.votes_down
       ; comment_count = post.reply_count
       ; pinned = post.pinned
       ; closed = closed_of_post post
       ; reactions =
           List.map
             (fun (summary : Board.reaction_summary) -> summary.emoji, summary.count)
             reactions
       ; attachment_ids = post.attachment_ids
       })
    (chosen_hearth config post)
;;

let id t = t.id
let attachment_ids t = t.attachment_ids

let hearth_counts config posts =
  let add counts post =
    match chosen_hearth config post with
    | None -> counts
    | Some hearth ->
      let so_far = Option.value (List.assoc_opt hearth counts) ~default:0 in
      (hearth, so_far + 1) :: List.remove_assoc hearth counts
  in
  List.fold_left add [] posts
  |> List.sort (fun (name_a, count_a) (name_b, count_b) ->
    match Int.compare count_b count_a with
    | 0 -> String.compare name_a name_b
    | by_count -> by_count)
;;

let to_yojson ~attachment_meta t : Yojson.Safe.t =
  `Assoc
    [ "id", `String t.id
    ; "title", `String t.title
    ; "body", `String t.body
    ; "author", `String t.author
    ; "hearth", `String t.hearth
    ; "post_kind", `String t.post_kind
    ; "is_signal", `Bool t.is_signal
    ; "created_at", `Float t.created_at
    ; "updated_at", `Float t.updated_at
    ; "votes_up", `Int t.votes_up
    ; "votes_down", `Int t.votes_down
    ; "comment_count", `Int t.comment_count
    ; "pinned", `Bool t.pinned
    ; ( "closed"
      , (match t.closed with
         | None -> `Null
         | Some (closed_by, closed_at) ->
           `Assoc [ "closed_by", `String closed_by; "closed_at", `Float closed_at ]) )
    ; ( "reactions"
      , `List
          (List.map
             (fun (emoji, count) -> `Assoc [ "emoji", `String emoji; "count", `Int count ])
             t.reactions) )
    ; "attachment_ids", `List (List.map (fun id -> `String id) t.attachment_ids)
    ; "attachments", Shared_attachment_ref.to_yojson ~attachment_meta t.attachment_ids
    ]
;;
