(* The preview of the [share] table. See server_share_preview_http.mli. *)

type response = Server_shared_http.response

let path = "/api/v1/share/preview"

(* The operator reads the Board as the operator, so a Direct post of a chosen
   hearth is there to be counted as one that is never shown. *)
let reader = Masc_board_handlers.Board_access.Operator

let unavailable : response =
  ( `Service_unavailable
  , Server_refusal.json
      ~code:Server_refusal.Code.(Shared_board Shared_board_unavailable)
      "The Board cannot be read." )
;;

let in_chosen_hearth config (post : Board.post) =
  match post.hearth with
  | Some hearth -> Share_config.mem_hearth config hearth
  | None -> false
;;

(* The posts of the chosen hearths, Direct ones too, and the sub-boards, read
   on a worker as the shared Board routes read. With no hearth chosen the
   Board is not read. *)
let board_hearths config =
  match Share_config.board_hearths config with
  | [] -> Ok []
  | _ :: _ ->
    let read =
      Pool_work.submit
        (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
           Result.map
             (fun boards ->
                ( boards
                , Board_dispatch.list_posts
                    ~reader
                    ~choose:(in_chosen_hearth config)
                    ~sort_by:Board_dispatch.Recent
                    ~limit:max_int
                    () ))
             (Board_dispatch.list_sub_boards ~reader ())))
    in
    (match read with
     | Error error ->
       Log.Server.warn
         "share preview: the sub-boards cannot be listed: %s"
         (Board_tool.board_error_to_string error);
       Error unavailable
     | Ok (boards, posts) ->
       Ok
         (Share_preview.hearth_rows
            config
            ~sub_board_slugs:(List.map (fun (board : Board.sub_board) -> board.slug) boards)
            posts))
;;

(* The table as the file is now. A table the server holds that differs from it
   is [restart_needed]. *)
let preview ~base_path : response =
  let on_disk = Share_config.load ~base_path in
  let restart_needed =
    Share_preview.restart_needed ~active:(Share_config.active ~base_path) ~on_disk
  in
  match on_disk with
  | Error message ->
    `OK, Share_preview.to_yojson (Share_preview.unreadable_table ~restart_needed message)
  | Ok config ->
    (match board_hearths config with
     | Error answer -> answer
     | Ok board_hearths ->
       let wiki_pages =
         Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
           Server_shared_wiki_http.chosen_states config ~base_path)
       in
       ( `OK
       , Share_preview.to_yojson
           { Share_preview.table = Share_preview.Table_read
           ; restart_needed
           ; board_hearths
           ; wiki_pages
           ; artifacts = Server_shared_artifact_http.chosen_states config ~base_path
           } ))
;;

let add_routes routes =
  Server_route.get
    (Server_route.Token_permission Masc_domain.CanAdmin)
    path
    (fun state _token_id request reqd ->
       let base_path = (Mcp_server.workspace_config state).base_path in
       Server_shared_http.respond request reqd (preview ~base_path))
    routes
;;
