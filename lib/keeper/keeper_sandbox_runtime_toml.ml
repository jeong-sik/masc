let path ~base_path =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  if Sys.file_exists path then Some path else None
;;

let read path =
  Runtime_toml.parse_file path
  |> Result.map_error (fun errors ->
    errors |> List.map Runtime_toml.show_parse_error |> String.concat "; ")
;;
