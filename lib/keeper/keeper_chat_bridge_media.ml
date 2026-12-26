(* See [keeper_chat_bridge_media.mli]. *)

module Events = Keeper_chat_events
module State = Keeper_chat_bridge_state
module Store = Keeper_chat_media_store

(* [media.chunks] already holds [chunk]. *)
let grow (t : State.t) ~index (media : State.media) chunk =
  let encoded_bytes =
    media.encoded_bytes + String.length (Agent_core.Types.media_source_payload chunk)
  in
  if encoded_bytes > t.max_media_bytes
  then
    State.says
      (State.set_block t index (Non_tool Broken_media))
      [ State.protocol_error ~index ~raw_bytes:encoded_bytes
          ~reason:
            (Printf.sprintf
               "generated media payload too large: size_bytes=%d max_bytes=%d"
               encoded_bytes t.max_media_bytes)
          Media_payload_too_large
      ]
  else State.silent (State.set_block t index (Non_tool (Media { media with encoded_bytes })))
;;

let delta t ~scope ~index ~media_type chunk =
  let misplaced reason =
    State.says t [ State.protocol_error ~index ~reason Media_delta_invalid_block ]
  in
  State.outside_tools t ~scope ~index ~delta:"media" (function
    | None ->
      let chunks = Agent_core.Types.media_chunks_start chunk in
      grow t ~index { media_type; chunks; encoded_bytes = 0 } chunk
    | Some (Media media) ->
      let chunks =
        if String.equal media.media_type media_type
        then Agent_core.Types.media_chunks_add media.chunks chunk
        else None
      in
      (match chunks with
       | Some chunks -> grow t ~index { media with chunks } chunk
       | None -> misplaced "media delta metadata changed for active media block")
    | Some (Content _) -> misplaced "media delta arrived for an occupied non-tool block"
    | Some Broken_media -> State.silent t)
;;

let error_kind : Store.persist_error -> Events.stream_protocol_error_kind = function
  | Unsupported_source_type _ -> Media_source_unsupported
  | Invalid_base64 _ -> Media_decode_failed
  | Media_too_large _ -> Media_payload_too_large
  | Write_failed _ -> Media_persist_failed
;;

let error_reason : Store.persist_error -> string = function
  | Write_failed _ -> "failed to persist generated media"
  | (Unsupported_source_type _ | Invalid_base64 _ | Media_too_large _) as error ->
    Store.persist_error_to_string error
;;

let store ~redact_text ~base_dir ~index ~response ({ media_type; chunks; _ } : State.media) =
  let source = Agent_core.Types.media_chunks_source chunks in
  match Store.persist_media_source_result ~base_dir ~media_type ~source with
  | Ok (_token, media_ref) ->
    Events.Agent_core_media_delta
      { index
      ; media_type
      ; source_type = Llm_provider.Types.media_source_kind_of_source source
      ; media_ref
      ; response
      }
  | Error error ->
    State.protocol_error ~index
      ~raw_bytes:(String.length (Agent_core.Types.media_source_payload source))
      ~reason:(redact_text (error_reason error))
      (error_kind error)
;;
