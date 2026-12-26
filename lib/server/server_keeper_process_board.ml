module Wire = Keeper_process_wire
module Json = Masc_board_handlers.Board_content_json

let error_to_wire : Board.board_error -> Wire.board_error = function
  | Invalid_id detail -> Invalid_id detail
  | Post_not_found id -> Post_not_found id
  | Comment_not_found id -> Comment_not_found id
  | Io_error detail -> Io_error detail
  | Validation_error detail -> Validation_error detail
  | Already_voted detail -> Already_voted detail
  | Already_exists detail -> Already_exists detail
  | Unauthorized detail -> Unauthorized detail
  | Recipient_lookup_failed detail -> Recipient_lookup_failed detail
;;

let error_of_wire : Wire.board_error -> Board.board_error = function
  | Invalid_id detail -> Invalid_id detail
  | Post_not_found id -> Post_not_found id
  | Comment_not_found id -> Comment_not_found id
  | Io_error detail -> Io_error detail
  | Validation_error detail -> Validation_error detail
  | Already_voted detail -> Already_voted detail
  | Already_exists detail -> Already_exists detail
  | Unauthorized detail -> Unauthorized detail
  | Recipient_lookup_failed detail -> Recipient_lookup_failed detail
;;

let read_error_to_wire : Board.board_read_error -> Wire.board_read_error = function
  | Read_invalid_id detail -> Read_invalid_id detail
  | Read_post_not_found id -> Read_post_not_found id
  | Read_comment_not_found id -> Read_comment_not_found id
  | Read_source_unavailable error -> Read_source_unavailable (error_to_wire error)
;;

let read_error_of_wire : Wire.board_read_error -> Board.board_read_error = function
  | Read_invalid_id detail -> Read_invalid_id detail
  | Read_post_not_found id -> Read_post_not_found id
  | Read_comment_not_found id -> Read_comment_not_found id
  | Read_source_unavailable error -> Read_source_unavailable (error_of_wire error)
;;

let posts posts = Wire.Posts (List.map Json.persisted_post_to_yojson posts)

let answered answer = function
  | Ok value -> answer value
  | Error error -> Wire.Not_read (read_error_to_wire error)
;;

let read ~config ~keeper_name : Wire.board_read -> Wire.board_answer =
  let store = Keeper_board_reads.of_store in
  function
  | Own_recent_posts ->
    (match Keeper_meta_store.read_effective_meta config keeper_name with
     | Ok (Some meta) -> posts (store.own_recent_posts meta)
     | Ok None -> Read_failed "the Keeper has no meta"
     | Error detail -> Read_failed detail)
  | Post post_id -> store.post ~post_id |> answered (fun post -> posts [ post ])
  | Post_for_evidence post_id ->
    store.post_for_evidence ~post_id |> answered (fun post -> posts [ post ])
  | Comments post_id ->
    store.comments ~post_id
    |> answered (fun comments ->
      Wire.Comments_of_post (List.map Json.persisted_comment_to_yojson comments))
  | Posts_after { updated_at; post_id } -> posts (store.posts_after (updated_at, post_id))
  | Newest_post ->
    let updated_at, post_id = store.newest_post () in
    Newest { updated_at; post_id }
  | Sources_readable -> store.sources_readable () |> answered (fun () -> Wire.Readable)
;;

let answer ~config ~keeper_name question =
  match read ~config ~keeper_name question with
  | answer -> answer
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Read_failed (Printexc.to_string exn)
;;

exception Board_not_read of string

let failed fmt = Printf.ksprintf (fun detail -> raise (Board_not_read detail)) fmt

let decoded what decode json =
  match (decode json).Json.value with
  | Some value -> value
  | None -> failed "a %s the server sent does not decode" what
;;

let reads ask =
  let ask (question : Wire.board_read) =
    match ask question with
    | Wire.Read_failed detail -> failed "%s" detail
    | (Posts _ | Comments_of_post _ | Newest _ | Readable | Not_read _) as answer -> answer
  in
  let unfit () = failed "the server's answer does not fit the question" in
  let posts (question : Wire.board_read) =
    match ask question with
    | Posts posts -> Ok (List.map (decoded "post" Json.post_of_yojson) posts)
    | Not_read error -> Error (read_error_of_wire error)
    | Comments_of_post _ | Newest _ | Readable | Read_failed _ -> unfit ()
  in
  let one_post (question : Wire.board_read) =
    match posts question with
    | Ok [ post ] -> Ok post
    | Error _ as error -> error
    | Ok ([] | _ :: _ :: _) -> unfit ()
  in
  let every_post (question : Wire.board_read) =
    match posts question with
    | Ok posts -> posts
    | Error _ -> unfit ()
  in
  { Keeper_board_reads.own_recent_posts =
      (fun (_ : Keeper_meta_contract.keeper_meta) -> every_post Own_recent_posts)
  ; post = (fun ~post_id -> one_post (Post post_id))
  ; post_for_evidence = (fun ~post_id -> one_post (Post_for_evidence post_id))
  ; comments =
      (fun ~post_id ->
        match ask (Comments post_id) with
        | Comments_of_post comments ->
          Ok (List.map (decoded "comment" Json.comment_of_yojson) comments)
        | Not_read error -> Error (read_error_of_wire error)
        | Posts _ | Newest _ | Readable | Read_failed _ -> unfit ())
  ; posts_after = (fun (updated_at, post_id) -> every_post (Posts_after { updated_at; post_id }))
  ; newest_post =
      (fun () ->
        match ask Newest_post with
        | Newest { updated_at; post_id } -> updated_at, post_id
        | Posts _ | Comments_of_post _ | Readable | Not_read _ | Read_failed _ -> unfit ())
  ; sources_readable =
      (fun () ->
        match ask Sources_readable with
        | Readable -> Ok ()
        | Not_read error -> Error (read_error_of_wire error)
        | Posts _ | Comments_of_post _ | Newest _ | Read_failed _ -> unfit ())
  }
;;
