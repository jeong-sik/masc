let guide = "docs/guides/upgrade-0.90-to-0.91.ko.md"

let filename = Masc_entry.(name Runtime_params)

let path ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) filename

let refused ~path found =
  Error
    (Printf.sprintf
       "%s %s. Settings are read from runtime.toml alone now. Write them there \
        (%s lists where each one goes), move or delete this file, and start again"
       path found guide)

let check ~base_path =
  let path = path ~base_path in
  match Fs_compat.load_file_opt path with
  | exception Sys_error detail -> refused ~path ("may hold settings and cannot be read: " ^ detail)
  | None -> Ok ()
  | Some text when String.equal (String.trim text) "" -> Ok ()
  | Some text ->
    (match Yojson.Safe.from_string text with
     | exception Yojson.Json_error detail ->
       refused ~path ("may hold settings and is not JSON: " ^ detail)
     | `Assoc [] -> Ok ()
     | `Assoc settings ->
       refused ~path ("still holds " ^ String.concat ", " (List.map fst settings))
     | _ -> refused ~path "may hold settings and is not a JSON object")
