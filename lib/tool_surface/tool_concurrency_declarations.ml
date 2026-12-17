let max_concurrency_of_declaration ~path ~name ~contents =
  match Tool_definition_toml.load ~name ~contents with
  | Error message ->
    failwith (Printf.sprintf "tool concurrency declarations: %s: %s" path message)
  | Ok loaded -> loaded.Tool_definition_toml.max_concurrency
;;

module String_map = Map.Make (String)

let table : int option String_map.t =
  List.fold_left
    (fun table path ->
       match Filename.dirname path, Filename.extension path with
       | "tools", ".toml" ->
         let name = Filename.remove_extension (Filename.basename path) in
         (match Embedded_config.read path with
          | None -> table
          | Some contents ->
            String_map.add name
              (max_concurrency_of_declaration ~path ~name ~contents) table)
       | _, _ -> table)
    String_map.empty Embedded_config.file_list
;;

let declared name = String_map.find_opt name table
