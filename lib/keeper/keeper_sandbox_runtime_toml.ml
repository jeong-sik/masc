let path ~base_path =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  if Sys.file_exists path then Some path else None
;;

(* The file is the whole runtime configuration, and a sandbox lane reads it
   again for every call it serves, so that an edit reaches the next one. A
   worker reads and parses it. *)
let read path =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    Runtime_toml.parse_file path
    |> Result.map_error (fun errors ->
      errors |> List.map Runtime_toml.show_parse_error |> String.concat "; "))
;;
