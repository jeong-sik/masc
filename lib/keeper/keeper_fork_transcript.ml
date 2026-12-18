module Store = Keeper_fork_store
module D = Keeper_fork_dialogue
module Chat = Keeper_chat_types
module Key = Keeper_chat_delivery_identity
module Lines = Keeper_chat_store_append_once
module Codec = Keeper_chat_store_row_codec
module Paths = Keeper_chat_store_paths

let ( let* ) = Result.bind

let answer_row ~receipt = "msg-fork-" ^ Keeper_fork.digest (`String receipt)

(* The spoken answer's row is named by the receipt of its send. Other
   lines get a freshly minted id. *)
let spoken_row (outcome:Keeper_fork.outcome) = match outcome with
  | Keeper_fork_laws.Applied (_,receipt) -> Some (answer_row ~receipt)
  | Proposed _ | Failed _ | Cancelled | Uncertain _ -> None
;;

let terminal d (outcome:Keeper_fork.outcome) =
  let verified (draft:Keeper_fork.draft) = D.verified d ~answer:draft.text in
  match Keeper_fork_laws.channel_history verified outcome with
  | Some (Spoken draft) -> Ok (Chat.Role.Assistant,draft.text,spoken_row outcome)
  | Some Reply_unknown -> Ok (Chat.Role.Request_failure,"채널 답변의 전달 여부를 확인하지 못했습니다.",None)
  | Some Reply_cancelled -> Ok (Chat.Role.Request_failure,"채널 답변을 취소했습니다.",None)
  | None -> Error "channel answer has no transcript line"
;;

(* Ignore only identities freshly minted for this append. Compare the
   original encoded fields, including the surface, blocks, role and
   redacted content. Comparing read-time projections alone would miss a
   change hidden by a newer redaction rule. *)
let fields raw =
  match Yojson.Safe.from_string raw with
  | `Assoc values ->
    Some (`Assoc (List.filter (fun (k,_) -> k <> "id" && k <> "ts") values))
  | _ | exception Yojson.Json_error _ -> None
;;

let verify ~path ~redaction ~delivery_key lines existing bytes =
  let module Captured = Keeper_chat_store_transcript_rows in
  let select (m:Chat.chat_message) =
    Option.exists (fun (p:Key.delivery_provenance) ->
      Key.delivery_key_equal delivery_key p.delivery_key) m.delivery_provenance in
  let* rows = Captured.parse_transcript_captures_result ~path ~redaction ~select bytes
    |> Result.map_error (fun _ -> "cannot verify original channel exchange") in
  let matches (slot,id) (row:Captured.captured_row) =
    let candidate = List.find_opt (fun (line:Lines.append_once_line) ->
      Key.transcript_slot_equal slot line.transcript_slot) lines in
    String.equal row.captured_message.id id &&
    Option.exists (fun (line:Lines.append_once_line) ->
      match fields (Lazy.force line.line),fields row.raw_line with
      | Some expected,Some stored -> Yojson.Safe.equal expected stored
      | _ -> false) candidate in
  if List.compare_lengths existing rows <> 0 || not (List.for_all2 matches existing rows)
  then Error "channel exchange conflicts with its receipt"
  else Ok ()
;;

let commit ~before_replay ~base_dir ~keeper_name ~still_current ~receipt
    (s:Keeper_chat_operation_payload.decoded_source) ~message ~response =
  (* The settlement receipt binds both slots to the exact immutable input,
     answer and external proof. Append missing lines in one durable batch. *)
  let* delivery_key = Keeper_chat_store_delivery_rules.fork_delivery_key ~receipt in
  let route = Lazy.from_val Lines.Row_route.{surface=Some s.surface;conversation_id=s.conversation_id} in
  Paths.ensure_dir_once ~base_dir;
  let redaction = Keeper_chat_store_redaction.redaction_for ~base_dir ~keeper_name in
  let scrub = Keeper_secret_redaction.redact_text redaction in
  let ts = Time_compat.now () in
  let line ?row_id transcript_slot render =
    let row_id = match row_id with Some id -> id | None -> Codec.mint_message_id ~ts in
    let provenance = Key.{delivery_key;transcript_slot} in
    Lines.{transcript_slot;row_id;line=lazy (render ~message_id:row_id ~provenance)} in
  let speaker : Chat.speaker =
    {speaker_authority=External;speaker_id=Some s.channel_user_id;
     speaker_name=Env_config_core.trim_opt (Some s.channel_user_name)} in
  let content = scrub message in
  let user = line Accepted_user (fun ~message_id ~provenance ->
    Codec.encode_line ~role:User ~message_id ~ts ~content ~provenance
      ~speaker ~surface:s.surface ?conversation_id:s.conversation_id
      ?workspace_id:s.workspace_id ?external_message_id:s.external_message_id
      ?sender_workspace_id:(Keeper_continuation_channel.slack_sender_team_id s.continuation_channel)
      ~mentions:[] ~disposition:Fork_exchange ()) in
  let role,answer,row_id = response in
  let result = line ?row_id Terminal_result (fun ~message_id ~provenance ->
    Codec.encode_line ~role ~message_id ~ts ~content:(scrub answer) ~provenance
      ~surface:s.surface ?conversation_id:s.conversation_id ~disposition:Fork_exchange ()) in
  if not (still_current ()) then Error "Keeper changed before transcript handoff"
  else
    let lines = [user;result] in
    let path = Paths.chat_path ~base_dir ~keeper_name in
    let verify rows =
      before_replay ();
      verify ~path ~redaction ~delivery_key lines rows in
    let* _ = Lines.append_verified_once path ~delivery_key ~result_slot:Terminal_result
        ~current:still_current ~verify lines
      |> Lines.announce_if_appended ~base_dir ~keeper_name ~route in
    Ok receipt
;;

let deliver ~before_replay ~base_path (row:Store.row) ~receipt =
  let keeper = row.input.keeper and message = row.input.context in
  match row.input.source,Store.receipt row,Keeper_fork_laws.settled row.phase with
  | Dialogue d, Some original, Some outcome when String.equal receipt original ->
    let* source = Keeper_fork_channel.validate ~keeper ~message d in
    let* response = terminal d outcome in
    (* A later policy change must not erase a send that already happened.
       Require the original Keeper and its lifetime to own the transcript. *)
    let write _ =
      let* owner,still_current = Keeper_fork_access.observe_owner ~base_path ~keeper in
      if not (String.equal row.input.trace (Keeper_id.Trace_id.to_string owner.meta.runtime.trace_id)
              && Option.exists (fun uid -> String.equal d.uid (Keeper_id.Uid.to_string uid))
                   owner.meta.keeper_id)
      then Error "transcript belongs to a different Keeper"
      else commit ~before_replay ~base_dir:base_path ~keeper_name:keeper ~still_current ~receipt
          source ~message ~response in
    (match Keeper_shutdown_intake_fence.run_durable_intake_if_open ~base_path ~keeper_name:keeper write with
     | Intake_committed result -> result
     | Intake_shutdown_reserved op -> Error (Keeper_registry_event_queue.shutdown_reserved_detail op))
  | (Dialogue _ | Thought _ | Panel _ | Panel_delivery _),_,_ ->
    Error "channel transcript does not have an exact settlement"
;;

module For_testing = struct
  let deliver = deliver
end

let deliver = deliver ~before_replay:ignore
;;
