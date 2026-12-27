(* See the .mli. *)

(* A program that has it as its temporary folder ({!environment}) may be masc
   again, and makes its folder in the same one. *)
let private_dir_in temp_dir =
  let name = Printf.sprintf "masc-%d" (Unix.geteuid ()) in
  if String.equal (Filename.basename temp_dir) name
  then temp_dir
  else Filename.concat temp_dir name
;;

let ensure_private_dir_in temp_dir =
  let dir = private_dir_in (Unix.realpath temp_dir) in
  (match Unix.mkdir dir 0o700 with
   | () -> ()
   | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let stat = Unix.lstat dir in
  if stat.Unix.st_kind <> Unix.S_DIR || stat.Unix.st_uid <> Unix.geteuid ()
  then
    raise
      (Sys_error
         (dir ^ " is not a folder of the current user, and masc keeps there what its programs read"));
  Unix.chmod dir 0o700;
  dir
;;

let ensure_private_dir () = ensure_private_dir_in (Filename.get_temp_dir_name ())

let error_text error operation path =
  Printf.sprintf "%s: %s: %s" operation path (Unix.error_message error)
;;

let private_dir () =
  match ensure_private_dir () with
  | dir -> Ok dir
  | exception Sys_error detail -> Error detail
  | exception Unix.Unix_error (error, operation, path) ->
    Error (error_text error operation path)
;;

(* What [Filename.get_temp_dir_name] gives in a program that has no TMPDIR. *)
let temp_dir_without_variable = "/tmp"

let private_dirs () =
  Result.map
    (fun dir ->
       match ensure_private_dir_in temp_dir_without_variable with
       | other when String.equal other dir -> [ dir ]
       | other -> [ dir; other ]
       (* Such a program fails the same way and keeps nothing there. *)
       | exception (Sys_error _ | Unix.Unix_error _) -> [ dir ])
    (private_dir ())
;;

let environment inherited =
  let variable = "TMPDIR=" in
  Result.map
    (fun dir ->
       Array.to_list inherited
       |> List.filter (fun entry -> not (String.starts_with ~prefix:variable entry))
       |> List.cons (variable ^ dir)
       |> Array.of_list)
    (private_dir ())
;;

(* The names of this folder and of those in it are short: a program may put a
   socket there, and macOS takes 103 bytes for the whole path. The folder is a
   new one, so nothing that was in the private folder before is in it. The
   lock is held over system calls only: no fiber gives way in it. *)
let root_mutex = Stdlib.Mutex.create ()
let root = ref None

let process_root () =
  Stdlib.Mutex.protect root_mutex (fun () ->
    let private_dir = ensure_private_dir () in
    let dir =
      match !root with
      | Some dir when String.equal (Filename.dirname dir) private_dir && Sys.file_exists dir -> dir
      | Some _ | None ->
        let dir =
          Filename.temp_dir ~temp_dir:private_dir ~perms:0o700
            (Printf.sprintf "%d-" (Unix.getpid ()))
            ""
        in
        root := Some dir;
        dir
    in
    Runtime_empty_repository.ensure dir;
    dir)
;;

let temp_dir () =
  match process_root () with
  | dir -> dir
  | exception Unix.Unix_error (error, operation, path) ->
    raise (Sys_error (error_text error operation path))
;;

let create ~purpose = Filename.temp_dir ~temp_dir:(temp_dir ()) ~perms:0o700 (purpose ^ "-") ""

let owner name =
  match String.index_opt name '-' with
  | None -> None
  | Some stop ->
    let written = String.sub name 0 stop in
    (match int_of_string_opt written with
     | Some pid when pid > 0 && String.equal written (string_of_int pid) -> Some pid
     | Some _ | None -> None)
;;
