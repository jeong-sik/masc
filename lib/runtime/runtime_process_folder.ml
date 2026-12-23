(* See the .mli. *)

let prefix = "masc-process-"

let create ~purpose =
  Filename.temp_dir ~perms:0o700
    (Printf.sprintf "%s%d-%s-" prefix (Unix.getpid ()) purpose)
    ""
;;

let owner name =
  if not (String.starts_with ~prefix name)
  then None
  else (
    let start = String.length prefix in
    match String.index_from_opt name start '-' with
    | None -> None
    | Some stop ->
      let written = String.sub name start (stop - start) in
      (match int_of_string_opt written with
       | Some pid when pid > 0 && String.equal written (string_of_int pid) -> Some pid
       | Some _ | None -> None))
;;
