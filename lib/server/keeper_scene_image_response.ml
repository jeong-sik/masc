let headers =
  ["cache-control", "no-store"; "referrer-policy", "no-referrer"; "x-content-type-options", "nosniff"]

let send ~with_current reqd ~mime_type ~bytes =
  let respond status content_type body =
    with_current (fun () ->
      Http_server_eio.Response.bytes ~headers ~status ~content_type body reqd)
  in
  let error status code =
    respond status "application/json; charset=utf-8" (Yojson.Safe.to_string (`Assoc ["error", `String code]))
  in
  let request = Http_reqd.request reqd in
  match Server_utils.query_param request "format", Server_utils.query_param request "max_px" with
  | None, None -> respond `OK mime_type bytes
  | Some "png", Some size ->
    (match int_of_string_opt size with
     | Some max_px when max_px > 0 ->
       let blocking : Attachment_store.blocking_runner = { run_blocking = (fun f -> Systhread_host.run ~label:__FUNCTION__ f) } in
       (match Attachment_store.private_png_thumbnail ~blocking ~max_px ~bytes () with
        | Ok png -> respond `OK "image/png" png
        | Error _ -> error `Service_unavailable "scene_thumbnail_unavailable")
     | Some _ | None -> error `Bad_request "invalid_scene_image_size")
  | Some _, _ | None, Some _ -> error `Bad_request "invalid_scene_image_format"
