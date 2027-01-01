module Ssh = Keeper_ssh_connection

type answer =
  | Enough
  | Only of int
  | Unanswered of string

(* Has its session until it reads a line. *)
let command = Printf.sprintf "echo %s && exec head -n 1" Keeper_sandbox_remote.ready_line
let request = "\n"

(* For either half of the command. The endpoint has just answered a preflight,
   so only one that hangs takes [within_sec]. *)

(* What went wrong with a command that was not refused. *)
let trouble ~within_sec = function
  | Ssh.Exited { connection = Some ended; _ } | Ssh.Not_ready { connection = Some ended; _ } ->
    Some ("the connection ended: " ^ Ssh.ended_to_string ended)
  | Ssh.Not_ready { connection = None; cause; stderr } ->
    let why = Keeper_sandbox_remote.request_not_ready ~waited_sec:within_sec cause in
    Some (String.trim (why ^ "\n" ^ stderr))
  | Ssh.Exited { connection = None; status; stderr; stdout = _ } ->
    if status = Unix.WEXITED 0
    then None
    else
      Some
        (Printf.sprintf "a command %s: %s" (Process_exit_text.of_status status)
           (String.trim stderr))
  | Ssh.Timed_out _ -> Some (Printf.sprintf "a command did not end within %.0fs" within_sec)
  | Ssh.Broken { reason; stdout = _; stderr = _ } -> Some reason
;;

let ask connections ~sessions =
  let within_sec = Env_config_sandbox.Runtime.answer_timeout_sec () in
  Eio.Switch.run @@ fun sw ->
  match Ssh.borrow ~sw connections with
  | Error no_lease -> Unanswered (Ssh.no_lease_to_string no_lease)
  | Ok lease ->
    let commands = sessions - 1 in
    let without_answer = ref commands in
    let all_answered, set_all_answered = Eio.Promise.create () in
    let answered () =
      decr without_answer;
      if !without_answer = 0 then Eio.Promise.resolve set_all_answered ()
    in
    (* A command that got its session keeps it until every other one got one or
       was refused. *)
    let run_one () =
      let has_session = ref false in
      let outcome =
        Ssh.run lease ~command ~ready_line:Keeper_sandbox_remote.ready_line
          ~ready_within_sec:within_sec
          ~request:(fun () -> Ok { Ssh.text = request; timeout_sec = within_sec })
          ~on_request_write:(fun () ->
            has_session := true;
            answered ();
            Eio.Promise.await all_answered)
          ~on_stdout_chunk:ignore ~on_stderr_chunk:ignore ~on_ended:ignore
      in
      if not !has_session then answered ();
      outcome
    in
    let outcomes = Eio.Fiber.List.map run_one (List.init commands ignore) in
    let refused, others = List.partition Ssh.refused outcomes in
    (match List.find_map (trouble ~within_sec) others, refused with
     | Some detail, _ -> Unanswered detail
     | None, [] -> Enough
     | None, _ :: _ -> Only (sessions - List.length refused))
;;
