(* The shared published-artifact routes. See server_shared_artifact_http.mli. *)

open Server_utils
module Http = Http_server_eio
module Store = Published_artifact_store
module Published = Server_routes_http_routes_published_artifacts

type response = Server_shared_http.response

let error_response status code message : response =
  status, Server_refusal.json ~code message
;;

let not_found = error_response `Not_found Server_refusal.Code.Not_found "Not found."

let unavailable =
  error_response
    `Service_unavailable
    Server_refusal.Code.(Artifact Shared_artifacts_unavailable)
    "The artifacts cannot be read."
;;

let share_config_invalid =
  error_response
    `Service_unavailable
    Server_refusal.Code.(Artifact Share_config_invalid)
    "The share settings of this installation cannot be read."
;;

let log_unreadable what error =
  Log.Server.warn
    "shared artifacts: %s cannot be read: %s"
    what
    (Store.error_message error)
;;

let log_no_such_artifact id =
  Log.Server.warn "shared artifacts: chosen artifact %s does not exist" id
;;

(* The latest revision of each chosen id. With no artifact chosen the store is
   not read. *)
let chosen_latest config ~base_path =
  match Share_config.artifacts config with
  | [] -> Ok []
  | _ :: _ as ids ->
    Eio_unix.run_in_systhread (fun () -> Store.latest_revisions ~base_path ~ids)
;;

(* A step that can end the request with its answer. *)
let ( let* ) result continue =
  match result with
  | Ok value -> continue value
  | Error (answer : response) -> answer
;;

(* Refused as [/api/v1/published-artifacts] refuses it. *)
let requested_revision text =
  Result.map_error
    (fun error : response ->
       let body, status = Published.public_error_response error in
       status, body)
    (Published.parse_revision text)
;;

let newest_first left right =
  match
    String.compare (Shared_artifact.created_at right) (Shared_artifact.created_at left)
  with
  | 0 -> String.compare (Shared_artifact.id left) (Shared_artifact.id right)
  | order -> order
;;

let artifacts config ~base_path : response =
  match chosen_latest config ~base_path with
  | Error error ->
    log_unreadable "the artifact directory" error;
    unavailable
  | Ok results ->
    let readable =
      List.filter_map
        (fun (id, result) ->
           match result with
           | Ok latest -> Shared_artifact.of_latest config ~id latest
           | Error Store.Missing ->
             log_no_such_artifact id;
             None
           | Error
               ((Store.Invalid _ | Store.Conflict _ | Store.Unavailable _
                | Store.Commit_uncertain _) as error) ->
             log_unreadable id error;
             None)
        results
    in
    ( `OK
    , `Assoc
        [ ( "artifacts"
          , `List
              (List.map Shared_artifact.to_yojson (List.sort newest_first readable)) )
        ; "diagnostics", `List []
        ] )
;;

(* What the list above does with each chosen id, for the preview of the
   [share] table. Only the metadata is read, as the list reads it. *)
let chosen_states config ~base_path =
  let ids = Share_config.artifacts config in
  match chosen_latest config ~base_path with
  | Error error ->
    log_unreadable "the artifact directory" error;
    List.map (fun id -> id, Share_preview.Unreadable) ids
  | Ok results ->
    List.map
      (fun (id, result) ->
         let state =
           match result with
           | Ok latest ->
             (* [of_latest] refuses only an id that was not chosen, and these
                were. *)
             (match Shared_artifact.of_latest config ~id latest with
              | Some _ -> Share_preview.Found
              | None -> Share_preview.Missing)
           | Error Store.Missing -> Share_preview.Missing
           | Error
               ((Store.Invalid _ | Store.Conflict _ | Store.Unavailable _
                | Store.Commit_uncertain _) as error) ->
             (* The cause goes to the log, as the list logs it. The preview
                says only that the artifact cannot be read. *)
             log_unreadable id error;
             Share_preview.Unreadable
         in
         id, state)
      results
;;

let artifact config ~base_path ~id ~revision : response =
  if not (Shared_artifact.selected config ~id)
  then not_found
  else (
    let* wanted = requested_revision revision in
    match
      Eio_unix.run_in_systhread (fun () -> Store.read ~base_path ~id ~revision:None)
    with
    | Error Store.Missing ->
      log_no_such_artifact id;
      not_found
    | Error
        ((Store.Invalid _ | Store.Conflict _ | Store.Unavailable _
         | Store.Commit_uncertain _) as error) ->
      log_unreadable id error;
      unavailable
    | Ok (_, latest, content) ->
      let* shared =
        Option.to_result ~none:not_found (Shared_artifact.of_latest config ~id latest)
      in
      (match wanted with
       | Some number when number <> Shared_artifact.revision shared -> not_found
       | Some _ | None ->
         ( `OK
         , `Assoc
             [ "artifact", Shared_artifact.to_yojson shared
             ; "content", `String content
             ; "revisions", `List []
             ] )))
;;

(* Routes. *)

let list_path = "/api/v1/shared/artifacts"
let artifact_prefix = "/api/v1/shared/artifacts/"

let answer state request reqd handle =
  let base_path = (Mcp_server.workspace_config state).base_path in
  Server_shared_http.answer
    state
    request
    reqd
    ~unreadable_settings:share_config_invalid
    (fun config -> handle config ~base_path)
;;

let add_routes routes =
  routes
  |> Server_route.get
       Server_shared_http.permission
       list_path
       (fun state _token_id request reqd -> answer state request reqd artifacts)
  |> Server_route.prefix_get
       Server_shared_http.permission
       artifact_prefix
       (fun state _token_id request reqd ->
          answer state request reqd (fun config ~base_path ->
            match
              extract_path_param ~prefix:artifact_prefix (Http.Request.path request)
            with
            | Some id ->
              artifact config ~base_path ~id ~revision:(query_param request "revision")
            | None -> not_found))
;;
