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
  | Question_failed of Lsp_questions.error

(* The pool knows only that the server's output ended; the session's trailer
   knows whether the shim ended it at the budget or it ended on its own. Any
   other failure stands as the question's: the trailer of a session masc left
   on purpose says nothing about why the question failed. *)
let classify (error : Lsp_questions.error) (completion : Request.completion) =
  match error with
  | Lsp_questions.Server
      (Lsp_workspace_pool.Server_failed
         { lang_id = _; failure = Lsp_workspace_pool.Server_output_ended }) ->
    (match completion.execution with
     | Keeper_sandbox_remote.Execution_observed (_receipt, trailer) ->
       if trailer.timed_out
       then Session_budget_expired
       else Server_exited { exit = trailer.exit; signal = trailer.signal }
     | Keeper_sandbox_remote.Execution_unavailable _ -> Question_failed error)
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
    let lang_id = Lsp_process_manager.lang_id_of_language language in
    let run ~input ~output =
      let proc =
        Lsp_process_manager.borrowed ~lang_id ~to_server:output ~from_server:input
      in
      match
        Lsp_workspace_pool.with_borrowed ~clock ~language ~workspace_root proc (fun pool ->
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
     | Error Stdio.Host_timeout -> Error Session_budget_expired
     | Error
         (( Stdio.Refused _ | Stdio.Dispatch_declined _ | Stdio.Process_unavailable _
          | Stdio.Guest_unavailable _ | Stdio.Runtime_unavailable _ ) as failure) ->
       Error (Session_failed failure))
;;
