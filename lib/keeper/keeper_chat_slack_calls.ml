(* See [keeper_chat_slack_calls.mli]. *)

module Pacing = Keeper_chat_reply_draft.Pacing
module Post = Keeper_chat_slack_post
module Stream = Keeper_chat_slack_stream
module String_map = Map.Make (String)

type t =
  { session_turn : Slack_session_turn.t option
  ; send_status : (status:Post.session_status -> (unit, Post.error) result) option
  ; starts : Pacing.t
  ; appends : Pacing.t
  ; stops : Pacing.t
  ; mutable status : Post.session_status option
  ; mutable status_failure_logged : bool
  ; mutable stop_post : Slack_rest_client.post_state option
  ; mutable unclosed : Post.error String_map.t
  ; mutable cleanup : (unit, Post.error) result
  }

let create ?now ?session_turn ?send_status () =
  { session_turn
  ; send_status
  ; starts = Pacing.create ?now ()
  ; appends = Pacing.create ?now ()
  ; stops = Pacing.create ?now ()
  ; status = None
  ; status_failure_logged = false
  ; stop_post = None
  ; unclosed = String_map.empty
  ; cleanup = Ok ()
  }
;;

(* ------------------------------------------------------------------ *)
(* Calls *)

(* Slack limits each method independently across messages. Wait_once
   already consumed the REST client's retry, so remember any 429 it
   returned without renewing the deadline on a local refusal. *)
let paced pacing request =
  let remaining = Pacing.remaining pacing in
  if remaining > 0.
  then Error (Slack_chat_stream.Rate_limited { retry_after_sec = Some remaining })
  else (
    let result = request () in
    (match result with
     | Error (Slack_chat_stream.Rate_limited { retry_after_sec = Some seconds }) ->
       Pacing.defer pacing ~seconds
     | Ok _
     | Error
         ( Slack_chat_stream.Rate_limited { retry_after_sec = None }
         | Slack_chat_stream.Not_in_streaming_state
         | Slack_chat_stream.Stopped_by_user
         | Slack_chat_stream.Streaming_mode_mismatch
         | Slack_chat_stream.Rejected _
         | Slack_chat_stream.Server_error _
         | Slack_chat_stream.Transport _ ) -> ());
    result)
;;

let closed t ts = t.unclosed <- String_map.remove ts t.unclosed
let transport t ~on_post make : Stream.stream_transport =
  let on_stop_post state =
    t.stop_post <- Some state;
    on_post state
  in
  let slack : Stream.stream_transport = make ~on_post ~on_stop_post in
  let start_stream ~chunks = paced t.starts (fun () -> slack.start_stream ~chunks)
  and append_stream ~ts ~chunks =
    paced t.appends (fun () -> slack.append_stream ~ts ~chunks)
  and stop_stream ~wait ~ts ~chunks ~blocks ~session_status =
    let result =
      paced t.stops (fun () ->
        Slack_session_turn.stop t.session_turn ~requested:session_status (fun ~status ->
          let result =
            slack.stop_stream ~wait ~ts ~chunks ~blocks ~session_status:status
          in
          Result.iter (fun () -> t.status <- Some status) result;
          result))
    in
    t.stop_post <- None;
    (match result with
     | Ok () -> closed t ts
     | Error error ->
       (match Stream.stream_refusal error with
        | Stream.Ended_by_slack -> closed t ts
        | Stream.Method_paused
        | Stream.Applied_nothing
        | Stream.Stop_delivery _
        | Stream.Maybe_applied _ ->
          t.unclosed <- String_map.add ts (Post.error_of_stream error) t.unclosed));
    result
  and delete_stream ~ts =
    let result = slack.delete_stream ~ts in
    Result.iter (fun () -> closed t ts) result;
    if Result.is_ok t.cleanup then t.cleanup <- result;
    result
  in
  { start_stream; append_stream; stop_stream; delete_stream }
;;

let stop_was_posted t = Option.is_some t.stop_post
let stop_waits_out_a_limit t = t.stop_post = Some Slack_rest_client.Rejected_429

let unfinished_cleanup t =
  match t.cleanup, String_map.choose_opt t.unclosed with
  | Error error, _ -> Some ("chat.delete", error)
  | Ok (), Some (_, error) -> Some ("chat.stopStream", error)
  | Ok (), None -> None
;;

(* ------------------------------------------------------------------ *)
(* The pace of a growing text *)

let preview_is_due t ~starting =
  match Pacing.plan (if starting then t.starts else t.appends) Connector_laws.Preview with
  | Pacing.Send -> true
  | Pacing.Merge | Pacing.Wait _ -> false
;;

let preview_sent t = Pacing.sent t.appends
let restart_preview t = Pacing.restart t.appends

(* ------------------------------------------------------------------ *)
(* The agent session *)

let set_status t requested =
  let result =
    Slack_session_turn.update t.session_turn ~previous:t.status ~requested (fun ~status ->
      t.status <- Some status;
      match t.send_status with
      | None -> Ok ()
      | Some send -> send ~status)
  in
  match result with
  | Ok () -> ()
  | Error error ->
    if not t.status_failure_logged
    then (
      t.status_failure_logged <- true;
      Log.Keeper.warn
        "keeper_chat_slack: agent session status update failed: %s"
        (Format.asprintf "%a" Post.pp_error error))
;;

let resume t =
  match t.status with
  | Some Post.Session_suspended -> set_status t Post.Session_processing
  | Some (Post.Session_processing | Post.Session_active | Post.Session_closed) | None -> ()
;;

(* The session stays [processing], and its stop button shown, until the
   turn ends: Slack does not end it when a reply arrives. [setStatus] creates a
   session it does not find, so only a turn that entered one moves it on. *)
let end_session t status =
  match t.status with
  | Some (Post.Session_processing | Post.Session_suspended) -> set_status t status
  | Some (Post.Session_active | Post.Session_closed) | None -> ()
;;
