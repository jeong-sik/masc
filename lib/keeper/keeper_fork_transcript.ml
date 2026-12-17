module Store = Keeper_fork_store
module D = Keeper_fork_dialogue
module Chat = Keeper_chat_types
module Key = Keeper_chat_delivery_identity
module Lines = Keeper_chat_store_append_once
module Codec = Keeper_chat_store_row_codec
module Paths = Keeper_chat_store_paths

let ( let* ) = Result.bind

let terminal d (outcome:Keeper_fork.outcome) =
  let verified (draft:Keeper_fork.draft) = D.verified d ~answer:draft.text in
  match Keeper_fork_laws.channel_history verified outcome with
  | Some (Spoken draft) -> Ok (Chat.Role.Assistant,draft.text)
  | Some Reply_failed -> Ok (Chat.Role.Request_failure,"채널 답변을 전달하지 못했습니다.")
  | Some Reply_unknown -> Ok (Chat.Role.Request_failure,"채널 답변의 전달 여부를 확인하지 못했습니다.")
  | Some Reply_cancelled -> Ok (Chat.Role.Request_failure,"채널 답변을 취소했습니다.")
  | None -> Error "channel answer has no matching confirmation"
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

let verify ~base_dir ~keeper_name ~still_current ~delivery_key lines existing =
  let module Captured = Keeper_chat_store_transcript_rows in
  let select (m:Chat.chat_message) =
    Option.exists (fun (p:Key.delivery_provenance) ->
      Key.delivery_key_equal delivery_key p.delivery_key) m.delivery_provenance in
  let* rows = Keeper_chat_store_transcript_load.load_captured_result ~base_dir ~keeper_name ~select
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
  else if still_current () then Ok () else Error "Keeper changed during transcript verification"
;;

let commit ~base_dir ~keeper_name ~still_current ~receipt
    (s:Keeper_chat_operation_payload.decoded_source) ~message ~response =
  (* The settlement receipt binds both slots to the exact immutable input,
     answer and external proof. Append missing lines in one durable batch. *)
  let* delivery_key = Keeper_chat_store_delivery_rules.fork_delivery_key ~receipt in
  let route = Lazy.from_val Lines.Row_route.{surface=Some s.surface;conversation_id=s.conversation_id} in
  Paths.ensure_dir_once ~base_dir;
  let redaction = Keeper_chat_store_redaction.redaction_for ~base_dir ~keeper_name in
  let scrub = Keeper_secret_redaction.redact_text redaction in
  let ts = Time_compat.now () in
  let line transcript_slot render =
    let row_id = Codec.mint_message_id ~ts in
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
      ~mentions:[] ~disposition:Fork_exchange ()) in
  let role,answer = response in
  let result = line Terminal_result (fun ~message_id ~provenance ->
    Codec.encode_line ~role ~message_id ~ts ~content:(scrub answer) ~provenance
      ~surface:s.surface ?conversation_id:s.conversation_id ~disposition:Fork_exchange ()) in
  if not (still_current ()) then Error "Keeper changed before transcript handoff"
  else
    let lines = [user;result] in
    let verify = verify ~base_dir ~keeper_name ~still_current ~delivery_key lines in
    let* _ = Lines.append_verified_once (Paths.chat_path ~base_dir ~keeper_name)
        ~delivery_key ~result_slot:Terminal_result ~verify lines |> Lines.announce_if_appended ~base_dir ~keeper_name ~route in
    Ok receipt
;;

let deliver ~base_path (row:Store.row) ~receipt =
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
      else commit ~base_dir:base_path ~keeper_name:keeper ~still_current ~receipt
          source ~message ~response in
    (match Keeper_shutdown_intake_fence.run_durable_intake_if_open ~base_path ~keeper_name:keeper write with
     | Intake_committed result -> result
     | Intake_shutdown_reserved op -> Error (Keeper_registry_event_queue.shutdown_reserved_detail op))
  | (Dialogue _ | Thought _ | Panel _ | Panel_delivery _),_,_ ->
    Error "channel transcript does not have an exact settlement"
;;
