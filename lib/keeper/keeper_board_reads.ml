type t =
  { own_recent_posts : Keeper_meta_contract.keeper_meta -> Board.post list
  ; post : post_id:string -> (Board.post, Board.board_read_error) result
  ; post_for_evidence : post_id:string -> (Board.post, Board.board_read_error) result
  ; comments : post_id:string -> (Board.comment list, Board.board_read_error) result
  ; posts_after : float * string option -> Board.post list
  ; newest_post : unit -> float * string option
  ; sources_readable : unit -> (unit, Board.board_read_error) result
  }

module Message_scope = Keeper_world_observation_message_scope

let own_recent_posts (meta : Keeper_meta_contract.keeper_meta) =
  let limit = File_setting.(read own_board_posts_max) in
  if limit <= 0
  then []
  else (
    let self_ids = Message_scope.self_ids meta in
    Board_dispatch.list_recent_posts_matching_author_unchecked ~limit
      ~author_matches:(fun author ->
        Message_scope.is_self_author ~self_ids (Board.Agent_id.to_string author))
      ())
;;

let of_store =
  { own_recent_posts
  ; post = Board_dispatch.read_post_unchecked
  ; post_for_evidence = Board_dispatch.read_post_for_evidence_unchecked
  ; comments = Board_dispatch.read_comments_unchecked
  ; posts_after = Board_dispatch.list_posts_after_cursor_unchecked
  ; newest_post = Board_dispatch.current_post_cursor
  ; sources_readable =
      (fun () ->
        Board_dispatch.require_persisted_sources_readable ()
        |> Result.map_error (fun error -> Board.Read_source_unavailable error))
  }
;;

let installed = Atomic.make of_store
let current () = Atomic.get installed
let install reads = Atomic.set installed reads
