open Alcotest
module Priority = Server_thread_priority

external own_priority : unit -> (int * int) option = "masc_test_own_priority"

let print_own_flag = "--print-own-priority"

let print_own () =
  match own_priority () with
  | Some (priority, policy) -> Printf.printf "%d %d\n%!" priority policy
  | None -> print_endline "none"
;;

let print_own_argv = [ Sys.executable_name; print_own_flag ]

(* What this program says of its own first thread when [run] executes it with
   that output and waits for it to end. *)
let of_a_child run =
  let path = Filename.temp_file "own_priority" ".txt" in
  Fun.protect ~finally:(fun () -> Sys.remove path) @@ fun () ->
  let output = Unix.openfile path [ Unix.O_WRONLY; Unix.O_CLOEXEC ] 0 in
  let status = Fun.protect ~finally:(fun () -> Unix.close output) (fun () -> run output) in
  match status, In_channel.with_open_bin path In_channel.input_line with
  | Unix.WEXITED 0, Some line ->
    Scanf.sscanf line "%d %d" (fun priority policy -> Some (priority, policy))
  | (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _ -> fail "the child did not answer"
;;

let forked output =
  match Unix.fork () with
  | 0 ->
    (try
       Unix.dup2 output Unix.stdout;
       Unix.execv Sys.executable_name (Array.of_list print_own_argv)
     with
     | Unix.Unix_error _ -> Unix._exit 127)
  | pid -> snd (Unix.waitpid [] pid)
;;

(* As the server starts the programs it runs. *)
let spawned output =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  match
    Posix_spawn_detached.spawn ~sw ~argv:print_own_argv ~env:(Unix.environment ()) ~output
  with
  | Error error -> fail error
  | Ok child ->
    (match Eio.Promise.await child.Posix_spawn_detached.exited with
     | Some status -> status
     | None -> fail "something else waited for the child")
;;

let of_a_thread () =
  let seen = ref None in
  Thread.join (Thread.create (fun () -> seen := own_priority ()) ());
  !seen
;;

let place = option (pair int int)

let test_every_later_thread_is_raised () =
  let ordinary = own_priority () in
  match Priority.raise_all () with
  | Priority.Refused error -> fail (Unix.error_message error)
  | Priority.Not_mac -> check place "nothing is read either" None ordinary
  | Priority.Raised ->
    let raised = own_priority () in
    (match ordinary, raised with
     | Some (before, _), Some (after, _) ->
       check bool "the calling thread is above ordinary threads" true (after > before)
     | None, _ | _, None -> fail "the priority of this thread was not read");
    check place "a system thread" raised (of_a_thread ());
    (* Before the first domain, after which OCaml refuses to fork. *)
    check place "a program run from a forked child is an ordinary one" ordinary
      (of_a_child forked);
    check (pair place place) "a domain and a system thread of it" (raised, raised)
      (Domain.join (Domain.spawn (fun () -> own_priority (), of_a_thread ())));
    check place "so is a program the server starts" ordinary (of_a_child spawned);
    check bool "asked again it answers the same" true (Priority.raise_all () = Priority.Raised);
    check place "and a later thread still starts" raised (of_a_thread ())
;;

let () =
  if Array.exists (String.equal print_own_flag) Sys.argv
  then print_own ()
  else
    run "server thread priority"
      [ ( "macOS"
        , [ test_case "every thread started later is raised" `Quick
              test_every_later_thread_is_raised
          ] )
      ]
;;
