open Keeper_meta_contract

(* The conversation in hand, when a text sent to [target] asks its answer
   cable. The whole channel counts: a different Slack thread is still in it,
   and Slack can resolve a reply to its root. *)
let conversation_in_hand ~continuation_channel target =
  if
    Outside_text_laws.asks_answer_cable
      (Keeper_tool_effect.landing ~continuation:continuation_channel target)
  then continuation_channel
  else None
;;

(* A text the Keeper puts into the conversation it answers is one of its
   answers, so it goes only when the answer cable releases it (RFC
   connector-requests-and-human-approval §3.5). A text that still waits for
   an approval is not asked about: that can take long, and what the cable said
   before it is old by then. A text to another channel answers nobody
   here. *)
let release_text ~(release_post : Keeper_chat_writer.release_post) in_hand ~text ~parts =
  match in_hand with
  | None -> Ok ()
  | Some route ->
    release_post route ~draft:(Keeper_chat_review.draft ~private_refs:[] ~text ~parts)
    |> Result.map_error (fun detail ->
      Keeper_tool_execution.failure
        ~class_:Tool_result.Policy_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Keeper_surface_post.error_json ("Nothing was sent: " ^ detail)))
;;

(* A guest is answered by the final reply alone, which its review reads
   whole, files included (RFC connector-requests-and-human-approval §3.5).
   Nor does a text go to a writer the Keeper does not answer. Read at tool
   time: a grant can end during the turn. *)
let channel_takes_text ~(meta : keeper_meta) ~continuation_channel target =
  let refuse ~class_ message =
    Error
      (Keeper_tool_execution.failure
         ~class_
         ~effect_disposition:Tool_result.Proven_pre_effect
         (Keeper_surface_post.error_json message))
  in
  match conversation_in_hand ~continuation_channel target with
  | None -> Ok ()
  | Some _ as route ->
    match Keeper_chat_writer.takes_posts ~keeper_name:meta.name route with
    | Ok (_ : Keeper_chat_writer.t) -> Ok ()
    | Error Keeper_chat_writer.To_a_guest ->
      refuse ~class_:Tool_result.Policy_rejection
        "Answer this guest in the final reply, including any tables and files. \
         A separate post to this channel was not sent."
    | Error Keeper_chat_writer.To_someone_refused ->
      refuse ~class_:Tool_result.Policy_rejection
        "This Keeper does not answer the person it is talking with in this channel. Nothing \
         was sent."
    | Error Keeper_chat_writer.To_someone_unread ->
      refuse ~class_:Tool_result.Runtime_failure
        "Whether this Keeper answers the person it is talking with in this channel could not \
         be read. Nothing was sent."
;;
