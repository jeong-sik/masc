external open_root : string -> Unix.file_descr = "caml_masc_owned_directory_root"
external open_child : Unix.file_descr -> string -> Unix.file_descr
  = "caml_masc_owned_directory_open"
external search_child : Unix.file_descr -> string -> Unix.file_descr
  = "caml_masc_owned_directory_search"
external open_entry : Unix.file_descr -> string -> Unix.file_descr
  = "caml_masc_owned_entry_open"
external names : Unix.file_descr -> string list = "caml_masc_owned_directory_names"

let child open_at directory name =
  if not (Capability_leaf.is_valid name) then invalid_arg "expected one child name";
  open_at directory name
;;

let open_child = child open_child
let open_entry = child open_entry

let with_regular_file path f =
  let root = Filename.dir_sep in
  if String.equal path root then raise (Unix.Unix_error (Unix.EINVAL, "openat", path));
  let use fd work = Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> work fd) in
  let rec walk ancestors directories parent =
    match directories with
    | directory :: rest ->
      use (child search_child parent (Filename.basename directory)) (fun child ->
        walk ((directory, Unix.fstat child) :: ancestors) rest child)
    | [] ->
      use (open_entry parent (Filename.basename path)) (fun fd ->
        let stat = Unix.fstat fd in
        if stat.st_kind <> Unix.S_REG then
          raise (Unix.Unix_error (Unix.EINVAL, "openat", path));
        f ~parents:(List.rev ancestors) fd stat)
  in
  let parent = Filename.dirname path in
  match Owned_directory_chain.paths ~ownership_root:root parent with
  | Ok directories when
      let canonical = List.fold_left (fun _ directory -> directory) root directories in
      String.equal (Filename.concat canonical (Filename.basename path)) path ->
    use (open_root root) (walk [] directories)
  | Ok _ | Error _ -> invalid_arg "expected a canonical file path"
;;
