module Request = Keeper_sandbox_remote.Stdio_request
module Stdio = Keeper_sandbox_remote_stdio

type 'e failure =
  | Not_prepared of Request.refusal
  | Session_failed of 'e Stdio.failure
  | Session_budget_expired
  | Server_exited of
      { exit : int option
      ; signal : int option
      }
  | Shim_failed of { shim_error : string }
  | Question_failed of Lsp_questions.error

(* How the session ended, as the shim recorded it. *)
let session_record error (completion : Request.completion) =
  match completion.execution with
  | Keeper_sandbox_remote.Execution_observed
      (_receipt, { Exec_ssh_protocol.shim_error = Some shim_error; _ }) ->
    Shim_failed { shim_error }
  | Keeper_sandbox_remote.Execution_observed
      (_receipt, { Exec_ssh_protocol.shim_error = None; timed_out = true; _ }) ->
    Session_budget_expired
  | Keeper_sandbox_remote.Execution_observed
      (_receipt, { Exec_ssh_protocol.shim_error = None; timed_out = false; exit; signal; _ }) ->
    Server_exited { exit; signal }
  | Keeper_sandbox_remote.Execution_unavailable _ -> Question_failed error
;;

(* The pool saw the server's side end first -- its output ended, or a write
   to it failed -- but not why. The session's record says why. Any other
   failure is the question's: masc left the session first, and the record of
   a session masc ended says nothing about the question. *)
let classify (error : Lsp_questions.error) (completion : Request.completion) =
  match error with
  | Lsp_questions.Server
      (Lsp_workspace_pool.Server_failed
         { lang_id = _
         ; failure = Lsp_workspace_pool.(Server_output_ended | Server_write_failed _)
         }) -> session_record error completion
  | Lsp_questions.Server
      (Lsp_workspace_pool.Server_failed
         { lang_id = _
         ; failure =
             Lsp_workspace_pool.(
               ( Server_not_started _ | Request_timed_out _ | Server_disconnected _
               | Server_answered_error _ ))
         })
  | Lsp_questions.Server (Lsp_workspace_pool.Server_unavailable _)
  | Lsp_questions.Unreadable_file _
  | Lsp_questions.Unparsed_answer _ -> Question_failed error
;;

let ask
      ~endpoint
      ~timeout_sec
      ~clock
      ~servers
      ~language
      ~workspace_root
      ~path
      ~line
      ~character
      ~question
      ~on_dispatch
  =
  let _command, argv = servers language in
  match
    Request.prepare
      ~mode:Exec_ssh_protocol.Effect
      ~timeout_sec
      endpoint
      ~argv
      ~env:[||]
      ~cwd:(Some workspace_root)
  with
  | Error refusal -> Error (Not_prepared refusal)
  | Ok prepared ->
    let run ~input ~output =
      match
        Lsp_workspace_pool.with_borrowed ~clock ~language ~workspace_root
          ~to_server:output ~from_server:input (fun pool ->
          Lsp_questions.ask pool ~language ~workspace_root ~path ~line ~character ~question)
      with
      | Ok answered -> answered
      | Error pool_error -> Error (Lsp_questions.Server pool_error)
    in
    (match
       Stdio.with_stdio
         prepared
         ~on_dispatch
         ~on_receipt:(fun _observation -> ())
         ~on_stderr_chunk:(fun _chunk -> ())
         ~on_stdout_tail:(fun _tail -> ())
         run
     with
     | Ok (Ok answer, _completion) -> Ok answer
     | Ok (Error error, completion) -> Error (classify error completion)
     | Error (Stdio.Host_timeout | Stdio.Guest_unavailable Keeper_guest_socket.Budget_spent) ->
       Error Session_budget_expired
     | Error
         (( Stdio.Refused _ | Stdio.Dispatch_declined _ | Stdio.Process_unavailable _
          | Stdio.Guest_unavailable
              Keeper_guest_socket.(
                ( Invalid_request _ | Not_connected _ | Ended_before_exit | Invalid_chunk _
                | Unexpected_hello | Read_failed _ | Write_failed _ | Shutdown_failed _ ))
          | Stdio.Runtime_unavailable _ ) as failure) ->
       Error (Session_failed failure))
;;
