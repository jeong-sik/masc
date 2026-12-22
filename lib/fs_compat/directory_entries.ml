type kind = Regular | Directory | Inspect

(* Pass the actual constructors to the shared reader. The C implementation
   does not depend on OCaml variant numbering. *)
external entries :
  Unix.file_descr -> kind -> kind -> kind -> (string * kind) list
  = "caml_masc_directory_entries"

let read path =
  (* Resolve the directory through the caller's capability. The trailing
     [.] requires a directory even if the name changed since it was listed.
     Filesystems that cannot open a directory for input still provide
     [read_dir]. Errors after acquiring a descriptor propagate to the caller. *)
  let native =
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
                     Eio_unix.Fd.use_exn "directory-entries" descriptor (fun fd ->
                       entries fd Regular Directory Inspect))))
  in
  match native with
  | Some rows -> rows
  | None -> List.map (fun name -> name, Inspect) (Eio.Path.read_dir path)
