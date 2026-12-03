(* A new folder for one test under the system's temporary directory; the
   store's folder [app] inside it does not exist yet. *)
let with_folder test =
  Eio_posix.run @@ fun env ->
  let base = Filename.temp_dir "masc-desktop-store-" "" in
  test env base Eio.Path.(Eio.Stdenv.fs env / base / "app")

let mode path = (Unix.stat path).Unix.st_perm
