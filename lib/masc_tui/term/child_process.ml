let safe_close_fd fd =
  match Unix.close fd with
  | () -> ()
  | exception Unix.Unix_error _ -> ()

let kill_and_reap pid =
  (match Unix.kill pid Sys.sigkill with
   | () -> ()
   | exception Unix.Unix_error _ -> ());
  let rec reap () =
    match Unix.waitpid [] pid with
    | _, _ -> ()
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap ()
    | exception Unix.Unix_error _ -> ()
  in
  reap ()
