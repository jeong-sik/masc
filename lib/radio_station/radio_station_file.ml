let others_may_write = 0o022
let others_may_do_anything = 0o077

let load path ~single_link ~most =
  let path = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path in
  match
    Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ()) ~single_link
      ~ownership_root:(Filename.dirname path) path
  with
  | Error reason -> Error (Fs_compat.owned_regular_file_read_error_to_string reason)
  | Ok (Some (file : Fs_compat.owned_regular_file_contents)) when String.length file.content > most ->
    Error (Printf.sprintf "%s is larger than %d bytes" path most)
  | Ok file -> Ok file

let may (file : Fs_compat.owned_regular_file_contents) others = file.snapshot.permissions land others <> 0

let read path ~most =
  match load path ~single_link:false ~most with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some file) when may file others_may_write -> Error (path ^ " can be written by others")
  | Ok (Some file) -> Ok (Some file.content)

let secret path ~most =
  match load path ~single_link:true ~most with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some file) when may file others_may_do_anything -> Error (path ^ " can be read by others")
  | Ok (Some { content = ""; _ }) -> Error (path ^ " is empty")
  | Ok (Some file) -> Ok (Some file.content)
