module Access = Keeper_fork_access
module D = Keeper_fork_dialogue
module Fork = Keeper_fork
module Store = Keeper_fork_store
module Runner = Keeper_fork_runner
module Capture = External_activity_capture
module Reactions = Server_slack_turn_reactions
module Discord = Channel_gate_discord_state

open Result.Syntax
let check condition message = if condition then Ok () else Error message

let compose ~base_path ~keeper (address : D.address) raw =
  let* decision = Keeper_fork_reply.of_text raw in
  match decision with
  | Hand_over reason -> Error ("left to the Keeper's own turn: " ^ reason)
  | Reply text ->
    let secrets = Keeper_secret_redaction.snapshot ~base_path ~keeper_name:keeper in
    let text =
      Keeper_secret_redaction.redact_text secrets text
      |> Observability_redact.redact_text |> String.trim in
    let* () = check (text <> "") "the answer is empty without its secrets" in
    let wire, fits = match address.route with
      | Slack _ ->
        let wire = Keeper_chat_slack_text.markdown_of_text ~mentionable:[address.speaker] text in
        wire, Slack_limits.utf_16_units wire <= Slack_limits.markdown_text_chars
      | Discord _ ->
        text, String_util.utf8_length text <= Discord_rest_client.message_content_limit in
    let* () = check fits "the answer does not fit in one message" in
    Ok (text, wire)
;;

let slack_failure (error : Slack_rest_client.error) =
  let detail = Format.asprintf "%a" Slack_rest_client.pp_error error in
  match Keeper_chat_slack_post.effect_disposition error with
  | Proven_pre_effect -> Runner.Not_applied detail
  | Proven_post_effect | Effect_outcome_unknown -> Runner.Unconfirmed detail
;;

let discord_failure (error : Discord.send_error) =
  let detail = Format.asprintf "%a" Discord.pp_send_error error in
  match error with
  | Missing_token -> Runner.Not_applied detail
  | Rest_error why when Discord_rest_client.rejected_before_effect why -> Runner.Not_applied detail
  | Rest_error _ | Partially_posted _ -> Runner.Unconfirmed detail
;;

(* Keep the private store diagnostic at the read site. Only a fixed,
   caller-safe reason may reach the fork journal or a failed turn. *)
let unverifiable subject detail =
  Log.Server.warn "fork %s check failed: %s" subject detail;
  Discord_rest_client.Unverifiable, "the fork " ^ subject ^ " could not be verified"
;;

let authorize_discord ~base_path ~keeper ~parent (address : D.address) ~check:reservation () =
  let binding () =
    Discord.check_recipient ~base_path ~keeper_name:keeper ~channel_id:address.channel
      ~parent_channel_id:parent ~guild_id:(Some address.workspace)
    |> Result.map_error (function
      | Discord_rest_client.Withdrawn as why ->
        why, "the Discord channel no longer belongs to this Keeper"
      | Unverifiable as why -> why, "the Discord channel binding could not be verified")
  in
  let* () = reservation ~binding in
  (* The workspace or channel may have changed while the journal was read. *)
  binding ()
;;

(* One provider call can check several times, including after a 429. A
   denial ends that call. It cannot replace a provider error or hide an
   already posted part. *)
let send_discord ~check send =
  let denied = ref None in
  let authorize () =
    check () |> Result.map_error (fun (why, detail) -> denied := Some detail; why)
  in
  let outcome = send ~authorize in
  match outcome, !denied with
  | Ok posted, _ -> Ok posted
  | Error (Discord.Rest_error _), Some reason -> Error (Runner.Not_applied reason)
  | Error (Discord.Rest_error _ as error), None
  | Error ((Missing_token | Partially_posted _) as error), _ -> Error (discord_failure error)
;;

(* Check the journal after the Keeper's profile and channel binding, so
   a stop committed during those reads is seen. *)
let may_send ~base_path (row : Store.row) ~binding =
  let* runner = Keeper_fork_workspace.find ~base_path
      |> Option.to_result ~none:(Discord_rest_client.Withdrawn, "the fork supervisor is no longer serving") in
  let* _ = Access.recheck ~base_path row.input |> Result.map_error (unverifiable "profile") in
  let* () = binding () in
  let* allowed = Eio_guard.run_in_systhread ~label:"keeper-fork-intent" (fun () ->
      Store.can_issue (Runner.store runner) row Authorized)
    |> Result.map_error (fun error -> unverifiable "journal" (Store.describe error)) in
  if allowed then Ok ()
  else Error (Discord_rest_client.Withdrawn, "the fork reservation is no longer active")
;;

let authorize_slack = Slack_sender_access.authorize_reply

let send_once ~check ~binding send =
  match check ~binding with
  | Error (_, why) -> Error (Runner.Not_applied why)
  | Ok () -> send ()
;;

(* Slack can still be loading its app files. Wait for the token before the
   intent is durable, where a stop ends the wait. *)
let sender ~clock ~base_path ~keeper ~continuation_channel (address : D.address) wire =
  let channel_id = address.channel in
  match address.route with
  | Slack { root; _ } ->
    let* token = Slack_apps.await_delivery_token ~clock ~keeper_name:keeper
      |> Result.map_error Slack_app.token_error_to_string in
    Ok (fun ~check ->
      let authorize () =
        Result.is_ok (check ~binding:(fun () -> Ok ()))
        && authorize_slack ~keeper ~token continuation_channel ()
      in
      Slack_rest_client.send_message ~authorize ~clock ~token ~channel_id ~text:wire ~thread_ts:root ()
      |> Result.map_error slack_failure)
  | Discord { parent; _ } ->
    Ok (fun ~check ->
      let check = authorize_discord ~base_path ~keeper ~parent address ~check in
      send_discord ~check (fun ~authorize ->
        Discord.send_message ~authorize ~clock ~channel_id ~content:wire
          ~reply_to_message_id:address.message ()))
;;

let observer ~base_path (row : Store.row) (d : D.t) =
  let keeper = row.input.keeper in
  let* source = Keeper_fork_channel.validate ~keeper ~message:row.input.context d in
  let channel : External_activity.channel = match d.address.route with
    | Slack _ -> Capture.post_channel `Slack ~channel_id:d.address.channel
                   (Some source.continuation_channel)
    | Discord _ -> Discord { guild_id = Some d.address.workspace } in
  let observe = Capture.chat ~base_path ~keeper ?room:(Capture.room source.surface)
      ~key:row.id channel in
  Ok (source.continuation_channel,
      fun ?source:record outcome -> observe ?source:record (External_activity.Reply outcome))
;;

(* No chat adapter carries a fork's answer, so the answer passes its
   conversation's cable here, before its intent is durable. *)
let release ~config (row : Store.row) =
  Keeper_connector_answer.release_post
    ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
    ~config ~keeper_name:row.input.keeper ~operation_id:row.id ~message:row.input.context
;;

let reply ~sender ~release ~base_path (row : Store.row) (d : D.t) (decided : Fork.draft) =
  let keeper = row.input.keeper in
  let* text, wire = compose ~base_path ~keeper d.address decided.text in
  let* continuation_channel, observe = observer ~base_path row d in
  let* () = release row continuation_channel ~draft:(Keeper_chat_review.text text) in
  let* send = sender ~keeper ~continuation_channel d.address wire in
  let issue sending =
      match send ~check:(may_send ~base_path sending) with
      | Error (Runner.Unconfirmed _ as unknown) -> observe Unconfirmed; unknown
      | Error ((Not_applied _ | Confirmed _) as settled) -> settled
      | Ok posted ->
        match D.receipt d ~answer:text ~posted with
        | Ok receipt ->
          (* A fork has no turn to point at. It names the transcript row
             that this receipt gives the answer, so the timeline shows the
             text once the row joins. *)
          let message_id = Keeper_fork_transcript.answer_row ~receipt in
          observe ~source:(External_activity.Posted_message {message_id}) Confirmed;
          Runner.Confirmed receipt
        | Error why -> observe Confirmed; Runner.Unconfirmed why in
  Ok ({decided with text}, issue)
;;

let final_mark : Fork.outcome -> Reactions.mark option = function
  | Applied _ -> Some Answered
  | Uncertain _ -> Some Failed
  | Cancelled -> Some Stopped
  (* The Keeper's own turn answers this message and marks it. *)
  | Failed _ | Proposed _ -> None
;;

let settled reactions (row : Store.row) =
  match row.input.source, Fork.Laws.settled row.phase with
  | Dialogue ({ address = { route = Slack _; message; _ }; _ } as dialogue), Some outcome ->
    let keeper = row.input.keeper in
    (match final_mark outcome,
           Keeper_fork_channel.validate ~keeper ~message:row.input.context dialogue with
     | Some mark, Ok source ->
       Reactions.target ~message_ts:message source.continuation_channel
       |> Option.iter (fun target -> Reactions.show reactions ~keeper_name:keeper target mark)
     | None, _ | Some _, Error _ -> ())
  | Dialogue { address = { route = Slack _; _ }; _ }, None
  | Dialogue { address = { route = Discord _; _ }; _ }, _
  | (Thought _ | Panel _ | Panel_delivery _), _ -> ()
;;

let channel ~sw ~clock ~(config : Workspace.config) : Keeper_fork_service.channel =
  let base_path = config.base_path in
  let reactions = Reactions.start ~sw ~clock in
  { reply = reply ~sender:(sender ~clock ~base_path) ~release:(release ~config) ~base_path
  ; settled = settled reactions
  }
;;

module For_testing = struct
  let compose = compose
  let slack_failure = slack_failure
  let discord_failure = discord_failure
  let authorize_slack = authorize_slack
  let authorize_discord = authorize_discord
  let send_discord = send_discord

  let reply ~base_path ~release ~send =
    reply ~base_path ~release ~sender:(fun ~keeper:_ ~continuation_channel:_ address wire ->
      Ok (fun ~check -> send_once ~check ~binding:(fun () -> Ok ()) (fun () -> send address wire)))
end
