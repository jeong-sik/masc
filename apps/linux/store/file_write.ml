let folder_perm = 0o700
let temporary_suffix = ".tmp"

let replace ~perm folder name contents =
  let temporary = Eio.Path.(folder / (name ^ temporary_suffix)) in
  match
    Eio.Path.mkdirs ~exists_ok:true ~perm:folder_perm folder;
    (match Eio.Path.unlink temporary with
     | () -> ()
     | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> ());
    Eio.Path.save ~create:(`Exclusive perm) temporary contents;
    Eio.Path.rename temporary Eio.Path.(folder / name)
  with
  | () -> Ok ()
  | exception (Eio.Io _ as error) -> Error (Printexc.to_string error)
