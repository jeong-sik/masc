open Alcotest
module Priority = Server_thread_priority

external own_priority : unit -> (int * int) option = "masc_test_own_priority"

let print_own_flag = "--print-own-priority"

let print_own () =
  match own_priority () with
  | Some (priority, policy) -> Printf.printf "%d %d\n%!" priority policy
  | None -> print_endline "none"
;;

(* What a process started from here says of its own first thread. *)
let of_a_child () =
  let input = Unix.open_process_args_in Sys.executable_name [| Sys.executable_name; print_own_flag |] in
  let line = In_channel.input_line input in
  match Unix.close_process_in input, line with
  | Unix.WEXITED 0, Some line -> Scanf.sscanf line "%d %d" (fun priority policy -> priority, policy)
  | (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _ -> fail "the child did not answer"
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
    check (pair place place) "a domain and a system thread of it" (raised, raised)
      (Domain.join (Domain.spawn (fun () -> own_priority (), of_a_thread ())));
    check place "a process it starts is an ordinary one" ordinary (Some (of_a_child ()));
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
