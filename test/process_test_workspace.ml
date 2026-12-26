(* [cat] returns when the last write end of its input closes, and only the test
   has one. The directory is passed in the environment: in the command line it
   would make the shell a process to kill. A terminal's interrupt reaches the
   shell too, which has its work to do then. *)
let clear_up =
  {|trap '' HUP INT TERM
cat
pkill -KILL -f -- "$workspace"
rm -rf -- "$workspace"|}
;;

let create ~prefix =
  let workspace = Unix.realpath (Filename.temp_dir prefix "") in
  let test_ended, _held_until_this_process_ends = Unix.pipe ~cloexec:true () in
  let environment = Array.append (Unix.environment ()) [| "workspace=" ^ workspace |] in
  ignore
    (Unix.create_process_env "/bin/sh" [| "/bin/sh"; "-c"; clear_up |] environment test_ended
       Unix.stdout Unix.stderr
     : int);
  Unix.close test_ended;
  workspace
;;
