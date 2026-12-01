(* The shared attachment route. See server_shared_attachment_http.mli. *)

open Server_utils
module Http = Http_server_eio
module Attachments = Server_routes_http_routes_attachments

type response = Server_shared_http.response

(* The Board is read as an anonymous reader, as the shared Board routes do. *)
let reader = Masc_board_handlers.Board_access.Anonymous

(* The body shape of [/api/v1/attachments] errors. *)
let error_response status code message : response =
  status, `Assoc [ "ok", `Bool false; "code", `String code; "error", `String message ]
;;

let not_found = error_response `Not_found "not_found" "attachment not found"

let unavailable =
  error_response
    `Service_unavailable
    "shared_attachment_unavailable"
    "attachment unreadable"
;;

let share_config_invalid =
  error_response
    `Service_unavailable
    "share_config_invalid"
    "The share settings of this installation cannot be read."
;;

(* A step that can end the search with its answer. *)
let ( let* ) = Result.bind

let durable_meta ~base_path ~sha256 =
  let store = Attachment_store.create ~base_path in
  match
    Eio_unix.run_in_systhread (fun () ->
      Attachment_store.get_meta_by_sha256 store ~sha256)
  with
  | Ok (Some ({ Attachment_store.retention = Attachment_store.Durable; _ } as meta)) ->
    Ok meta
  | Ok (Some { Attachment_store.retention = Attachment_store.Ephemeral _; _ }) | Ok None ->
    Error not_found
  | Error error ->
    Log.Server.warn
      "shared attachments: %s cannot be read: %s"
      sha256
      (Attachment_store.get_error_to_string error);
    Error unavailable
;;

(* The chosen post or comment that points at the attachment. *)
let board_record config (meta : Attachment_store.meta) =
  let shared_post post = Shared_post.of_post config ~reactions:[] post in
  match
    Board_dispatch.find_attachment_listing
      ~reader
      ~choose:(Shared_post.selected config)
      ~attachment_id:meta.id
  with
  | None -> None
  | Some (Board_dispatch.On_post post) ->
    Option.map (fun post -> Shared_attachment.Post post) (shared_post post)
  | Some (Board_dispatch.On_comment (post, comment)) ->
    Option.bind (shared_post post) (fun post ->
      Option.map
        (fun comment -> Shared_attachment.Comment comment)
        (Shared_comment.of_comment ~post comment))
;;

(* The first chosen wiki page that embeds the attachment. *)
let wiki_attachment config ~base_path meta =
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Server_shared_wiki_http.readable_chosen config ~base_path)
  with
  | Error _ -> Error unavailable
  | Ok pages ->
    Option.to_result
      ~none:not_found
      (List.find_map
         (fun page -> Shared_attachment.of_meta (Shared_attachment.Wiki_page page) meta)
         pages)
;;

let find config ~base_path ~id =
  let* sha256 =
    Result.map_error (fun (_ : string) -> not_found) (Attachment_store.parse_id id)
  in
  let* meta = durable_meta ~base_path ~sha256 in
  match
    Option.bind (board_record config meta) (fun record ->
      Shared_attachment.of_meta record meta)
  with
  | Some shared -> Ok shared
  | None -> wiki_attachment config ~base_path meta
;;

(* Routes. *)

let prefix = "/api/v1/shared/attachments/"

let serve state request reqd =
  let base_path = (Mcp_server.workspace_config state).base_path in
  Server_shared_http.with_settings
    state
    request
    reqd
    ~unreadable_settings:share_config_invalid
    (fun config ->
       let found =
         match extract_path_param ~prefix (Http.Request.path request) with
         | Some id -> find config ~base_path ~id
         | None -> Error not_found
       in
       match found with
       | Error answer -> Server_shared_http.respond request reqd answer
       | Ok shared ->
         Attachments.serve_stored
           ~delivery:Attachments.Shared_read
           ~store:(Attachment_store.create ~base_path)
           ~meta:(Shared_attachment.meta shared)
           request
           reqd)
;;

let add_routes routes =
  routes
  |> Server_route.prefix_get
       Server_shared_http.permission
       prefix
       (fun state _token_id request reqd -> serve state request reqd)
;;
