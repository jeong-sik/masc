type kind = Regular | Directory | Inspect

(* Pass the actual constructors to the shared reader. The C implementation
   does not depend on OCaml variant numbering. *)
external entries :
  Unix.file_descr -> kind -> kind -> kind -> (string * kind) list
  = "caml_masc_directory_entries"

let with_native path f =
  (* Resolve the directory through the caller's capability. The trailing
     [.] requires a directory even if the name changed since it was listed.
     Filesystems that cannot open a directory for input still provide
     [read_dir]. Errors after acquiring a descriptor propagate to the caller. *)
  Eio.Switch.run (fun sw ->
    match Eio.Path.open_in ~sw Eio.Path.(path / ".") with
    | exception Eio.Io _ -> None
    | flow ->
        match Eio_unix.Resource.fd_opt flow with
        | None -> None
        | Some descriptor ->
            Some
              (Fs_compat_internal.Systhread_host.run ~label:"directory-entries"
                 (fun () ->
                   Eio_unix.Fd.use_exn "directory-entries" descriptor f)))

let read path =
  match with_native path (fun fd -> entries fd Regular Directory Inspect) with
  | Some rows -> rows
  | None -> List.map (fun name -> name, Inspect) (Eio.Path.read_dir path)

module Leaf = Fs_compat_internal.Capability_leaf

external open_entry : Unix.file_descr -> Leaf.t -> Unix.file_descr
  = "caml_masc_owned_entry_open"

external open_directory : Unix.file_descr -> Leaf.t -> Unix.file_descr
  = "caml_masc_owned_directory_open"

let fold_regular_files path ~accept ~init ~native ~portable =
  let rec walk ~at_root acc dir =
    let visit acc (name, kind) =
      let file = kind <> Directory && accept ~at_root name in
      let group = kind <> Regular in
      if not (file || group) then acc
      else match Leaf.of_string name with
        | None -> acc
        | Some leaf ->
            (* An unknown entry can be a group even if its name is excluded
               for files. Never open an excluded file as a regular file. *)
            let open_child = if file then open_entry else open_directory in
            match open_child dir leaf with
            | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR | Unix.ELOOP | Unix.EINVAL), _, _) ->
                acc
            | child ->
                Fun.protect ~finally:(fun () -> Unix.close child) (fun () ->
                  let stat = Unix.fstat child in
                  if group && stat.st_kind = Unix.S_DIR then walk ~at_root:false acc child
                  else if file && stat.st_kind = Unix.S_REG then native acc child stat
                  else acc)
    in
    List.fold_left visit acc (entries dir Regular Directory Inspect)
  in
  (* A name can be replaced between inspecting and opening it. Check the
     actual open object, then operate through that object, including when
     descending into a directory. The supplied root can itself be a link. *)
  let if_named acc path kind (held : Eio.File.Stat.t) f =
    match Eio.Path.stat ~follow:false path with
    | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> acc
    | current when current.kind <> kind -> acc
    | current when held.kind = kind && current.dev = held.dev && current.ino = held.ino -> f ()
    | _ -> raise (Sys_error "directory entry changed while opening it")
  in
  let rec fallback ~at_root acc dir =
    let visit acc name =
      let path = Eio.Path.(dir / name) in
      match Eio.Path.kind ~follow:false path with
      | `Directory ->
          Eio.Switch.run (fun sw ->
            match Eio.Path.open_dir ~sw path with
            | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> acc
            | child ->
                let held = Eio.Path.stat ~follow:false Eio.Path.(child / ".") in
                if_named acc path `Directory held (fun () -> fallback ~at_root:false acc child))
      | `Regular_file when accept ~at_root name ->
          Eio.Switch.run (fun sw ->
            match Eio.Path.open_in ~sw path with
            | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> acc
            | flow ->
                if_named acc path `Regular_file (Eio.File.stat flow) (fun () -> portable acc flow))
      | _ -> acc
    in
    match Eio.Path.read_dir dir with
    | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> acc
    | names -> List.fold_left visit acc names
  in
  match with_native path (walk ~at_root:true init) with
  | Some result -> result
  | None -> fallback ~at_root:true init path
