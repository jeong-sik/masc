type page = Named of string | Unnamed

let page_of_file file =
  match Filename.chop_suffix_opt ~suffix:".md" file with
  | None -> Unnamed
  | Some topic ->
    (match Wiki_page_name.validate_page_name topic with
     | Ok name -> Named name
     | Error _ -> Unnamed)

type t =
  | Off
  | Listed of page list
  | Unlisted of string

let observe ~base_path =
  if not (Env_config_keeper.KeeperWikiContents.enabled ()) then Off
  else
    match Tool_wiki.list_pages ~base_path with
    | paths -> Listed (List.map (fun path -> page_of_file (Filename.basename path)) paths)
    | exception Sys_error detail -> Unlisted detail
