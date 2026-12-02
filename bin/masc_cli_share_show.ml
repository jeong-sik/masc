(* [masc share show]. See masc_cli_share_show.mli. *)

module Share_preview = Masc.Share_preview

let refuse message =
  prerr_endline message;
  1
;;

let no_server base_path =
  Printf.sprintf
    "No server holds %s. The preview counts the posts, pages and artifacts in the running \
     server, so start it and run this again."
    base_path
;;

let ask ~base_path ~port ~agent =
  Masc_cli_runtime_config_remote.with_client (fun ~clock ->
    match Masc_cli_runtime_config_remote.find_to_ask ~clock ~base_path ~port ~agent with
    | Error message -> Error message
    | Ok Masc_cli_runtime_config_remote.No_server -> Error (no_server base_path)
    | Ok (Masc_cli_runtime_config_remote.Running_server server) ->
      Masc_cli_runtime_config_remote.ask
        ~clock
        server
        ~path:Server_share_preview_http.path)
;;

let run ~base_path ~port ~agent =
  match Unix.realpath base_path with
  | exception Unix.Unix_error (error, _, _) ->
    refuse
      (Printf.sprintf "The base path %s cannot be resolved: %s." base_path (Unix.error_message error))
  | real_base_path ->
    (match Result.bind (ask ~base_path:real_base_path ~port ~agent) Share_preview.of_yojson with
     | Error message -> refuse message
     | Ok preview ->
       List.iter print_endline (Share_preview.render preview);
       if Share_preview.needs_attention preview then 1 else 0)
;;
