(* A Board sub-board as the shared routes show it. See shared_sub_board.mli. *)

type t =
  { id : string
  ; slug : string
  ; name : string
  ; description : string
  ; post_count : int
  }

let selected config (sub_board : Board.sub_board) =
  Share_config.mem_hearth config sub_board.slug
;;

let of_sub_board config ~post_count (sub_board : Board.sub_board) =
  if selected config sub_board
  then
    Some
      { id = Board.Sub_board_id.to_string sub_board.id
      ; slug = sub_board.slug
      ; name = sub_board.name
      ; description = sub_board.description
      ; post_count
      }
  else None
;;

let to_yojson t : Yojson.Safe.t =
  `Assoc
    [ "id", `String t.id
    ; "slug", `String t.slug
    ; "name", `String t.name
    ; "description", `String t.description
    ; "post_count", `Int t.post_count
    ]
;;
