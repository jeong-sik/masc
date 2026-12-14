(* Eio_unix.run_in_systhread in a comment *)
(** [Eio_unix.run_in_systhread] in a doc comment *)
let in_string = "Eio_unix.run_in_systhread"
let fd_use fd f = Eio_unix.Fd.use_exn "x" fd f
include Eio_unix.Process.Make_mgr (T)
let type_path (x : Eio_unix.Private.Fork_action.blocking) = Systhread_host.run ~label:"y" (fun () -> x)
