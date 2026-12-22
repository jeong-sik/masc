(* See the interface. *)

module Line = Keeper_slack_guest_inbox_line
module Conversation = Keeper_slack_guest_conversation
module Inbox = Keeper_slack_guest_inbox
module Walk = Keeper_slack_guest_walk
module Notice = Server_slack_guest_notice
module Gateway = Server_slack_in_process_gateway

let ( let* ) = Result.bind

type recheck =
  | Still_admitted
  | Refused of
      { notice : Notice.t option
      ; detail : string
      }
  | Undecided of string

type host =
  { host : Keeper_turn_driver.guest_host
  ; runtime_id : string
  ; persona : string
  }

type host_failure =
  | Host_undecided of string
  | No_guest_host of string
  | Persona_unreadable of string

type walk_run =
  { answer : (string, Walk.failure) result
  ; stopped_at : Conversation.bad_row option
  ; cleanup : (unit, Walk.cleanup_failure) result
  }

type patch_run =
  { answer : (string, string) result
  ; stopped_at : Conversation.bad_row option
  }

type patch_walk = Line.received -> guest:Conversation.turn -> patch_run

type deps =
  { recheck : Line.received -> recheck
  ; patch_walk : engine_name:string -> (patch_walk option, string) result
  ; resolve_host : engine_name:string -> (host, host_failure) result
  ; walk :
      host:host -> key:Conversation.key -> guest:Conversation.turn -> walk_id:string -> walk_run
  ; send :
      authorize:(app_workspace:string -> bool)
      -> keeper_name:string
      -> channel_id:string
      -> thread_ts:string
      -> text:Keeper_chat_slack.Guest_reply.text
      -> (string, Gateway.reply_failure) result
  ; send_ephemeral :
      authorize:(app_workspace:string -> bool)
      -> keeper_name:string
      -> channel_id:string
      -> user_id:string
      -> thread_ts:string option
      -> text:string
      -> (unit, Gateway.reply_failure) result
  }

(* ---------------------------------------------------------------- *)
(* What goes to Slack                                               *)
(* ---------------------------------------------------------------- *)

(* A DM keeps one conversation across threads. Use the original thread
   for replies, and the message itself for a new top-level question. *)
let reply_thread (received : Line.received) =
  match received.conversation.thread with
  | Conversation.Thread root_ts -> root_ts
  | Conversation.Direct_message ->
    (match received.dm_thread with
     | Some (Line.Direct_reply root | Line.Messages_tab root) -> Line.Ts.to_string root
     | None -> Line.Ts.to_string received.ts)
;;

let deliver_notice deps (received : Line.received) notice =
  let text = Notice.text notice in
  let { Conversation.channel_id; thread; sender; engine_name; team_id; _ } = received.conversation in
  (* A refusal can be delivered after the grant ends. Its destination is
     still the same installation. It carries no answer or attachments. *)
  let authorize ~app_workspace = String.equal team_id app_workspace in
  match thread with
  | Conversation.Direct_message ->
    let text = Keeper_chat_slack.Guest_reply.prepare text in
    deps.send ~authorize ~keeper_name:engine_name ~channel_id ~thread_ts:(reply_thread received) ~text
    |> Result.map (fun (_ : string) -> ())
  | Conversation.Thread root_ts ->
    let thread_ts =
      (* The message that starts its thread: no reply there yet. *)
      if String.equal root_ts (Line.Ts.to_string received.ts) then None else Some root_ts
    in
    deps.send_ephemeral
      ~authorize ~keeper_name:engine_name
      ~channel_id
      ~user_id:(Authz_types.Slack_user_id.to_string sender.user)
      ~thread_ts
      ~text
;;

let tell deps ~engine_name (received : Line.received) notice =
  let event = Line.Event_id.to_string received.event_id in
  match deliver_notice deps received notice with
  | Ok () -> ()
  | Error failure ->
    Log.Keeper.warn
      ~keeper_name:engine_name
      "slack guest notice not sent keeper=%s event=%s: %s"
      engine_name
      event
      (Gateway.reply_failure_to_string failure)
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    Log.Keeper.error
      ~keeper_name:engine_name
      "slack guest notice raised keeper=%s event=%s: %s"
      engine_name
      event
      (Printexc.to_string exn)
;;

(* ---------------------------------------------------------------- *)
(* One message                                                      *)
(* ---------------------------------------------------------------- *)

let withdrawn = function
  | Gateway.Reply_not_sent Slack_rest_client.Delivery_withdrawn -> true
  | Gateway.Reply_too_long
  | Gateway.Reply_app_unreachable _
  | Gateway.Reply_not_sent (Network _ | Http_status _ | Slack_api _ | Other _) -> false
;;

(* Which row the message still needs when the runner leaves it. *)
type exit_line =
  | Before_answering
  | After_answering  (** The answer may have gone out. *)
  | Closed  (** A row that ends the runner's hold is written. *)

let bad_row_reported ~engine_name ~event stopped_at =
  Option.iter
    (fun { Conversation.offset; error } ->
       Log.Keeper.warn
         ~keeper_name:engine_name
         "slack guest conversation read stopped at a bad row keeper=%s event=%s offset=%d: %s"
         engine_name
         event
         offset
         (Conversation.row_error_to_string error))
    stopped_at
;;

let walk_reported ~engine_name ~event ~walk_id (run : walk_run) =
  bad_row_reported ~engine_name ~event run.stopped_at;
  match run.cleanup with
  | Ok () -> ()
  | Error failure ->
    (* What is left stays for the start-up sweep; the guest's answer does not
       depend on it. *)
    Log.Keeper.warn
      ~keeper_name:engine_name
      "slack guest walk left files keeper=%s event=%s walk=%s: %s"
      engine_name
      event
      walk_id
      (Walk.cleanup_failure_to_string failure)
;;

let process deps ~base_path inbox ~engine_name ({ Inbox.claim; received } : Inbox.claimed) =
  (* The inbox persists the grant beside the Slack address. Both walk paths
     and the successful answer must use that same history partition. *)
  let conversation = Conversation.for_grant received.conversation ~grant_id:received.grant_id in
  let received = { received with conversation } in
  let event = Line.Event_id.to_string received.event_id in
  let stage = ref Before_answering in
  let tell = tell deps ~engine_name received in
  let not_written what error =
    Log.Keeper.error
      ~keeper_name:engine_name
      "slack guest inbox row not written keeper=%s event=%s row=%s: %s"
      engine_name
      event
      what
      (Inbox.error_to_string error)
  in
  let failed what reason =
    match Inbox.fail inbox claim reason with
    | Ok () ->
      stage := Closed;
      true
    | Error error ->
      not_written what error;
      false
  in
  (* The guest hears [notice] only once the row is durable. *)
  let close reason ~notice = if failed "failed" reason then Option.iter tell notice in
  (* Before [answering]: back to the inbox, or [failed] when the walk acted,
     as the table decides. Gives the notice the guest is owed. A table that
     has the message as [answering] while this runner never sent proves an
     [answering] append reported a failure, yet its row landed: only
     [failed] closes it, and the guest, who heard nothing, is told. *)
  let close_before_answer what cause =
    match Inbox.close_before_answer inbox claim cause with
    | Error error ->
      not_written what error;
      None
    | Ok Inbox.Put_back ->
      stage := Closed;
      None
    | Ok Inbox.Closed_after_acting ->
      stage := Closed;
      Some Notice.Cannot_answer
    | Ok Inbox.Already_answering ->
      if failed "exit after a landed answering" Line.Executor_failure.Exit_after_answering
      then Some Notice.Cannot_answer
      else None
  in
  let put_back cause = Option.iter tell (close_before_answer "released" cause) in
  (* The row of a way out that wrote none, and the notice it owes. *)
  let leave () =
    match !stage with
    | Closed -> None
    | Before_answering ->
      close_before_answer "exit before answering" Line.Before_answer_cause.Exit_without_state
    | After_answering ->
      ignore (failed "exit after answering" Line.Executor_failure.Exit_after_answering : bool);
      None
  in
  (* The row of a way out by an exception, and the notice it owes. Before
     [answering] the message is closed: released, it would raise again
     ahead of each newer message of the Keeper. *)
  let raised () =
    match !stage with
    | Closed -> None
    | Before_answering ->
      if failed "executor raised" Line.Executor_failure.Executor_raised
      then Some Notice.Cannot_answer
      else None
    | After_answering -> leave ()
  in
  let refused ~step ~notice ~detail =
    Log.Keeper.info
      ~keeper_name:engine_name
      "slack guest refused on %s keeper=%s event=%s: %s"
      step
      engine_name
      event
      detail;
    close Line.Executor_failure.Refused_on_recheck ~notice
  in
  let judged_again ~step on_admitted =
    match deps.recheck received with
    | Still_admitted -> on_admitted ()
    | Refused { notice; detail } -> refused ~step ~notice ~detail
    | Undecided detail ->
      Log.Keeper.warn
        ~keeper_name:engine_name
        "slack guest not judged on %s keeper=%s event=%s: %s"
        step
        engine_name
        event
        detail;
      put_back Line.Before_answer_cause.Zone_uncertain
  in
  (* Steps 5-8. The posted ts is read before the exchange is kept, so the
     conversation never keeps an answer the inbox cannot record. *)
  let send_answer ~guest raw_answer =
    let text = Keeper_chat_slack.Guest_reply.prepare raw_answer in
    let answer = (text :> string) in
    match Inbox.answering inbox claim ~text:answer with
    | Error error -> not_written "answering" error
    | Ok () ->
      stage := After_answering;
      (* The REST client accepts a boolean. Keep the decision that stopped
         this attempt, without asking the gate a second time afterwards. *)
      let refusal = ref None in
      let authorize ~app_workspace =
        String.equal app_workspace received.conversation.team_id
        && match deps.recheck received with
           | Still_admitted -> true
           | Refused { notice; detail } ->
             refusal := Some (notice, detail);
             false
           | Undecided _ -> false
      in
      let result =
        deps.send ~authorize
          ~keeper_name:received.conversation.engine_name
          ~channel_id:received.conversation.channel_id
          ~thread_ts:(reply_thread received)
          ~text
      in
      let failed_send failure =
        Log.Keeper.warn
          ~keeper_name:engine_name
          "slack guest answer delivery failed keeper=%s event=%s: %s"
          engine_name
          event
          (Gateway.reply_failure_to_string failure)
      in
      (match result, !refusal with
       | Error Gateway.Reply_too_long, _ ->
         close Line.Executor_failure.Send_not_applied ~notice:(Some Notice.Answer_too_long)
       | Error failure, Some (notice, detail) when withdrawn failure ->
         refused ~step:"delivery" ~notice ~detail
       | Error (Gateway.Reply_app_unreachable _ as failure), _ ->
         (* An absent app cannot deliver a notice. *)
         failed_send failure;
         close Line.Executor_failure.Send_not_applied ~notice:None
       | Error (Gateway.Reply_not_sent error as failure), _ ->
         failed_send failure;
         (match Slack_rest_client.send_effect error with
          | Not_sent | Refused { code = _ } ->
            close Line.Executor_failure.Send_not_applied ~notice:(Some Notice.Cannot_answer)
          | Maybe_sent -> close Line.Executor_failure.Send_failed ~notice:None)
       | Ok posted_ts, _ ->
         let recorded =
           let* reply_ts = Line.Ts.of_string posted_ts in
           let* keeper =
             Conversation.turn ~text:answer ~ts:posted_ts
             |> Result.map_error Conversation.turn_error_to_string
           in
           let* () =
             Conversation.append ~base_path received.conversation { Conversation.guest; keeper }
             |> Result.map_error Conversation.error_to_string
           in
           Ok reply_ts
         in
         (match recorded with
          | Error detail ->
            Log.Keeper.error
              ~keeper_name:engine_name
              "slack guest answer sent but not recorded keeper=%s event=%s ts=%s: %s"
              engine_name
              event
              posted_ts
              detail;
            close Line.Executor_failure.Exit_after_answering ~notice:None
          | Ok reply_ts ->
            (match Inbox.answered inbox claim ~reply_ts with
             | Ok () -> stage := Closed
             | Error error -> not_written "answered" error)))
  in
  let walk_failed failure =
    Log.Keeper.warn
      ~keeper_name:engine_name
      "slack guest walk gave no answer keeper=%s event=%s: %s"
      engine_name
      event
      (Walk.failure_to_string failure);
    match failure with
    | Walk.Size_refused (_ : Agent_core.Error.t) ->
      let notice =
        match received.conversation.thread with
        | Conversation.Thread (_ : string) -> Notice.Thread_too_long
        | Conversation.Direct_message -> Notice.Direct_message_too_long
      in
      close Line.Executor_failure.Size_refused ~notice:(Some notice)
    | Walk.Runtime_refused (_ : Walk.refusal) ->
      close Line.Executor_failure.Runtime_refused ~notice:(Some Notice.Cannot_answer)
    | Walk.Account_busy { account_id = _ } -> put_back Line.Before_answer_cause.Account_busy
    | Walk.Account_undecided (Walk.Zone_uncertain | Walk.Log_not_bootstrapped) ->
      (* The inbox has one cause for an account check that could not decide. *)
      put_back Line.Before_answer_cause.Zone_uncertain
    | Walk.Walk_base_refused (_ : string)
    | Walk.Walk_base_unmade { path = _; detail = _ }
    | Walk.Guest_prompt_unavailable (_ : string)
    | Walk.Conversation_unreadable (_ : Conversation.error)
    | Walk.Blank_answer
    | Walk.Walk_failed (_ : Agent_core.Error.t) ->
      close Line.Executor_failure.Walk_failed ~notice:(Some Notice.Cannot_answer)
  in
  let guest_walk host guest =
    let walk_id = Random_id.uuid_v7 () in
    let run = deps.walk ~host ~key:received.conversation ~guest ~walk_id in
    walk_reported ~engine_name ~event ~walk_id run;
    match run.answer with
    | Error failure -> walk_failed failure
    | Ok answer -> judged_again ~step:"send" (fun () -> send_answer ~guest answer)
  in
  let no_patch_answer detail =
    Log.Keeper.warn
      ~keeper_name:engine_name
      "slack guest got no answer from the patch keeper=%s event=%s: %s"
      engine_name
      event
      detail;
    close Line.Executor_failure.Walk_failed ~notice:(Some Notice.Cannot_answer)
  in
  (* Patches run only operator Keepers. Where the patches could not be read,
     one of them may name a reviewer for this Keeper's guests, so the guest
     walk, which has none, does not answer in its place. A file that was
     opened and refused is no patch, and there the guest walk answers. *)
  let walk (host : host) guest =
    match host.host with
    | Keeper_turn_driver.Person_host { owner = _; keeper_id = _; engine_name = _ } ->
      guest_walk host guest
    | Keeper_turn_driver.Operator_host { keeper_name = _ } ->
      (match deps.patch_walk ~engine_name with
       | Error detail -> no_patch_answer detail
       | Ok None -> guest_walk host guest
       | Ok (Some patch_walk) ->
         let { answer; stopped_at } = patch_walk received ~guest in
         bad_row_reported ~engine_name ~event stopped_at;
         (match answer with
          | Error detail -> no_patch_answer detail
          | Ok answer -> judged_again ~step:"send" (fun () -> send_answer ~guest answer)))
  in
  let body () =
    judged_again ~step:"claim" (fun () ->
      match deps.resolve_host ~engine_name with
      | Error (Host_undecided detail) ->
        Log.Keeper.warn
          ~keeper_name:engine_name
          "slack guest host not judged keeper=%s event=%s: %s"
          engine_name
          event
          detail;
        put_back Line.Before_answer_cause.Zone_uncertain
      | Error (No_guest_host detail) ->
        Log.Keeper.warn
          ~keeper_name:engine_name
          "slack guest has no host to answer as keeper=%s event=%s: %s"
          engine_name
          event
          detail;
        close Line.Executor_failure.Runtime_refused ~notice:(Some Notice.Cannot_answer)
      | Error (Persona_unreadable detail) ->
        Log.Keeper.error
          ~keeper_name:engine_name
          "slack guest host persona unreadable keeper=%s event=%s: %s"
          engine_name
          event
          detail;
        close Line.Executor_failure.Walk_failed ~notice:(Some Notice.Cannot_answer)
      | Ok host ->
        (match Conversation.turn ~text:received.text ~ts:(Line.Ts.to_string received.ts) with
         | Error error ->
           (* The gateway keeps no message without text; a row that has none
              cannot be a walk's user message. *)
           Log.Keeper.warn
             ~keeper_name:engine_name
             "slack guest message has no text keeper=%s event=%s: %s"
             engine_name
             event
             (Conversation.turn_error_to_string error);
           close Line.Executor_failure.Walk_failed ~notice:(Some Notice.Cannot_answer)
         | Ok guest -> walk host guest))
  in
  (* The exit row is written even while the fiber is cancelled. *)
  let protected what f ~otherwise =
    match Eio.Cancel.protect f with
    | value -> value
    | exception exn ->
      Log.Keeper.error
        ~keeper_name:engine_name
        "slack guest exit row raised keeper=%s event=%s row=%s: %s"
        engine_name
        event
        what
        (Printexc.to_string exn);
      otherwise
  in
  (* A cancelled fiber tells nothing: the server is stopping. *)
  let leave_cancelled () =
    ignore (protected "exit on cancel" leave ~otherwise:None : Notice.t option)
  in
  match body () with
  | () -> Option.iter tell (protected "exit" leave ~otherwise:None)
  | exception (Eio.Cancel.Cancelled _ as cancelled) ->
    let backtrace = Printexc.get_raw_backtrace () in
    leave_cancelled ();
    Printexc.raise_with_backtrace cancelled backtrace
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (* Eio keeps a fiber's own exception over [Cancelled], so a walk
       cancelled at shutdown may raise something else. Raised while the
       fiber is cancelled, it leaves as a cancellation: closed here as
       [Executor_raised], the message would never run again. *)
    (match Eio.Fiber.check () with
     | exception (Eio.Cancel.Cancelled _ as cancelled) ->
       Log.Keeper.warn
         ~keeper_name:engine_name
         "slack guest message raised while cancelled keeper=%s event=%s: %s"
         engine_name
         event
         (Printexc.to_string exn);
       leave_cancelled ();
       raise cancelled
     | () ->
       let notice = protected "exit on exception" raised ~otherwise:None in
       Option.iter tell notice;
       Printexc.raise_with_backtrace exn backtrace)
;;
