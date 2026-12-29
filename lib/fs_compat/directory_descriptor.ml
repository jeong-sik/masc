external open_root : string -> Unix.file_descr = "caml_masc_owned_directory_root"
external open_child : Unix.file_descr -> string -> Unix.file_descr
  = "caml_masc_owned_directory_open"
external search_child : Unix.file_descr -> string -> Unix.file_descr
  = "caml_masc_owned_directory_search"
external open_entry : Unix.file_descr -> string -> Unix.file_descr
  = "caml_masc_owned_entry_open"
external names : Unix.file_descr -> string list = "caml_masc_owned_directory_names"
external volume_uuid_bytes : Unix.file_descr -> string option
  = "caml_masc_owned_directory_volume_uuid"

let volume_uuid directory = Option.bind (volume_uuid_bytes directory) Uuidm.of_binary_string

let child open_at directory name =
  if not (Capability_leaf.is_valid name) then invalid_arg "expected one child name";
  open_at directory name
;;

let open_child = child open_child
let open_entry = child open_entry

external rename_noreplace_at : Unix.file_descr -> string -> Unix.file_descr -> string -> unit
  = "caml_masc_rename_noreplace_at"

let rename_noreplace parent source destination leaf =
  if not (Capability_leaf.is_valid source && Capability_leaf.is_valid leaf)
  then invalid_arg "expected two leaf names";
  rename_noreplace_at parent source destination leaf
;;

external search_root : string -> Unix.file_descr = "caml_masc_owned_directory_search_root"

let with_directory path f =
  let root = Filename.dir_sep in
  let use fd work = Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> work fd) in
  let rec walk ancestors directories parent =
    match directories with
    | directory :: rest ->
      use (child search_child parent (Filename.basename directory)) (fun child ->
        walk ((directory, Unix.fstat child) :: ancestors) rest child)
    | [] -> f ~parents:(List.rev ancestors) parent
  in
  match Owned_directory_chain.paths ~ownership_root:root path with
  | Ok directories when
      let canonical = List.fold_left (fun _ directory -> directory) root directories in
      String.equal canonical path ->
    use (search_root root) (walk [] directories)
  | Ok _ | Error _ -> invalid_arg "expected a canonical directory path"
;;

let directory_chain path = with_directory path (fun ~parents _ -> parents)

let with_parent path f =
  let parent = Filename.dirname path and leaf = Filename.basename path in
  if String.equal path Filename.dir_sep then raise (Unix.Unix_error (Unix.EINVAL, "openat", path));
  if not (String.equal (Filename.concat parent leaf) path) then invalid_arg "expected a canonical file path";
  with_directory parent (fun ~parents dir -> f ~parents dir leaf)
;;

external read_link_at : Unix.file_descr -> string -> string = "caml_masc_owned_read_link"

external stored_name_at : Unix.file_descr -> string -> string = "caml_masc_owned_stored_name"

type alias = Link of { name : string; destination : string } | Same_entry

let read_alias ~resolved path =
  with_parent path (fun ~parents parent requested ->
    let name = child stored_name_at parent requested in
    match child read_link_at parent name with
    | destination -> parents, Link { name; destination }
    | exception Unix.Unix_error (Unix.EINVAL, _, _)
      when String.equal resolved (Filename.concat (Filename.dirname path) name) ->
      parents, Same_entry)
;;

let absent path =
  with_parent path (fun ~parents:_ parent name ->
    match open_entry parent name with
    | fd -> Unix.close fd; None
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Some (Unix.fstat parent)
    | exception Unix.Unix_error ((Unix.ELOOP | Unix.EINVAL), _, _) -> None)
;;

let with_regular_file path f =
  with_parent path (fun ~parents parent name ->
    let fd = open_entry parent name in
    Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
      let stat = Unix.fstat fd in
      if stat.st_kind <> Unix.S_REG then
        raise (Unix.Unix_error (Unix.EINVAL, "openat", path));
      f ~parents fd stat))
;;
