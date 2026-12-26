(* See the .mli. *)

let mkdir_if_missing dir =
  match Unix.mkdir dir 0o700 with
  | () -> ()
  | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ()
;;

let ensure dir =
  let git = Filename.concat dir ".git" in
  let head = Filename.concat git "HEAD" in
  List.iter mkdir_if_missing
    [ git; Filename.concat git "objects"; Filename.concat git "refs" ];
  if not (Sys.file_exists head)
  then (
    (* Another process may read it now, so it appears whole. *)
    let staged = Filename.temp_file ~temp_dir:git "HEAD-" "" in
    Out_channel.with_open_bin staged (fun out ->
      Out_channel.output_string out "ref: refs/heads/main\n");
    Unix.rename staged head)
;;
