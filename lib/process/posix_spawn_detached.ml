external darwin_start : int -> string option = "masc_process_start_time"

(* starttime counts from boot, so the boot names it too. *)
let linux_start pid =
  match
    ( Linux_proc_stat.parse (Linux_proc_stat.read pid)
    , In_channel.with_open_bin "/proc/sys/kernel/random/boot_id" In_channel.input_all )
  with
  | exception (Unix.Unix_error (_, _, _) | Sys_error _) -> None
  | Some line, boot -> Some (Printf.sprintf "proc:%s:%s" (String.trim boot) line.Linux_proc_stat.start)
  | None, _ -> None

let process_start pid =
  match darwin_start pid with
  | Some _ as started -> started
  | None -> linux_start pid

external sigchld_has_handler : unit -> bool = "masc_process_sigchld_has_handler"

let sigchld_install = Mutex.create ()

(* Only a backend that installs a SIGCHLD handler broadcasts the condition a
   reaper waits on. eio_posix installs one when its loop starts; eio_linux
   reaps through process descriptors and installs none, so there the wait
   never ended and the child stayed defunct (#33807).

   The handler is installed when a spawn finds none, not on every spawn:
   [Sys.set_signal] writes the runtime's handler table, which another domain
   reads while it polls for signals (#51395). Whether one is there is read
   from the kernel, so a handler removed since the last spawn is installed
   again. The lock makes a second domain's spawn wait for an installation
   under way instead of installing too. Nothing inside it yields. *)
let ensure_sigchld_handler () =
  Mutex.protect sigchld_install (fun () ->
    if not (sigchld_has_handler ()) then Eio_unix.Process.install_sigchld_handler ())

(* kill(2) reads 0 as the caller's own group and -1 as every process the
   caller may signal, so neither is a group here. EPERM is either a group of
   another account's processes or, on Darwin, one whose members are all
   exiting or zombies (Process_group_members); the kernel's member snapshot
   tells them apart, and without one the group is taken to be there. *)
let group_id_has_members group =
  group > 1
  &&
  match Unix.kill (-group) 0 with
  | () ->
    (* kill(2) also reaches zombies, which are not processes left running. *)
    (match Process_group_members.proc_live_member_left group with
     | Some false -> false
     | Some true | None -> true)
  | exception Unix.Unix_error (Unix.ESRCH, _, _) -> false
  | exception Unix.Unix_error (Unix.EPERM, _, _) ->
    Option.value ~default:true (Process_group_members.live_member_left group)
