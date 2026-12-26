open Alcotest
module Priority = Server_thread_priority

external own_priority : unit -> (int * int) option = "masc_test_own_priority"
external own_nice : unit -> int = "masc_test_own_nice"

let print_own_flag = "--print-own-priority"
let raise_flag = "--raise-and-print-own-priority"

(* The priority macOS gives an ordinary thread, xnu's BASEPRI_DEFAULT, and the
   one the server gives its own, BASEPRI_USER_INITIATED. *)
let ordinary_priority = 31
let server_priority = 37

let print_own () =
  match own_priority () with
  | Some (priority, policy) -> Printf.printf "%d %d\n%!" priority policy
  | None -> print_endline "none"
;;

let raise_and_print_own () =
  let before = own_priority () in
  match Priority.raise_all () with
  | Priority.Kept when own_priority () = before -> print_own ()
  | Priority.Kept -> failwith "the priority was kept and is another one"
  | Priority.Raised -> failwith "the priority was raised"
  | Priority.Not_mac -> failwith "this is no Mac"
  | Priority.Refused error -> failwith (Unix.error_message error)
;;

let print_own_argv = [ Sys.executable_name; print_own_flag ]
let niced_argv = [ "/usr/bin/nice"; "-n"; "10"; Sys.executable_name; raise_flag ]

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

let forked argv output =
  match Unix.fork () with
  | 0 ->
    (try
       Unix.dup2 output Unix.stdout;
       Unix.execv (List.hd argv) (Array.of_list argv)
     with
     | Unix.Unix_error _ -> Unix._exit 127)
  | pid -> snd (Unix.waitpid [] pid)
;;

(* As the server starts the programs it runs. *)
let spawned output =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  match
    Posix_spawn_detached.spawn ~sw ~argv:print_own_argv ~env:(Unix.environment ()) ~stdin:None ~stdout:output ~stderr:output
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

let outcome_name = function
  | Priority.Not_mac -> "Not_mac"
  | Priority.Raised -> "Raised"
  | Priority.Kept -> "Kept"
  | Priority.Refused error -> "Refused: " ^ Unix.error_message error
;;

let place_name = function
  | Some (priority, policy) -> Printf.sprintf "%d (policy %d)" priority policy
  | None -> "not read"
;;

let test_every_later_thread_is_raised () =
  let nice = own_nice () in
  let ordinary = own_priority () in
  let outcome = Priority.raise_all () in
  (* On a Mac two answers can pass, so the log says which one it was. *)
  Printf.printf "nice %d, priority %s; raise_all: %s; priority %s\n%!" nice
    (place_name ordinary) (outcome_name outcome)
    (place_name (own_priority ()));
  match outcome with
  | Priority.Refused error -> fail (Unix.error_message error)
  | Priority.Not_mac -> check place "nothing is read either" None ordinary
  | Priority.Kept ->
    check place "the priority is the one it had" ordinary (own_priority ());
    check bool "only a process started with a priority of its own keeps it" true
      (nice <> 0 || Option.map fst ordinary <> Some ordinary_priority)
  | Priority.Raised ->
    let raised = own_priority () in
    (match ordinary, raised with
     | Some (before, policy), Some (after, _) ->
       check int
         (Printf.sprintf "the calling thread, which had %d under policy %d, is raised" before
            policy)
         server_priority after
     | None, _ | _, None -> fail "the priority of this thread was not read");
    check place "a system thread" raised (of_a_thread ());
    (* Before the first domain, after which OCaml refuses to fork. *)
    check place "a program run from a forked child is an ordinary one" ordinary
      (of_a_child (forked print_own_argv));
    check place "a program started with nice keeps its priority" ordinary
      (of_a_child (forked niced_argv));
    check (pair place place) "a domain and a system thread of it" (raised, raised)
      (Domain.join (Domain.spawn (fun () -> own_priority (), of_a_thread ())));
    check place "so is a program the server starts" ordinary (of_a_child spawned);
    check bool "asked again it answers the same" true (Priority.raise_all () = Priority.Raised);
    check place "and a later thread still starts" raised (of_a_thread ())
;;

let () =
  if Array.exists (String.equal print_own_flag) Sys.argv
  then print_own ()
  else if Array.exists (String.equal raise_flag) Sys.argv
  then raise_and_print_own ()
  else
    run ~verbose:true "server thread priority"
      [ ( "macOS"
        , [ test_case "every thread started later is raised" `Quick
              test_every_later_thread_is_raised
          ] )
      ]
;;
