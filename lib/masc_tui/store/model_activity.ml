open Masc_tui_protocol

type t =
  | Waiting_for_content
  | Receiving_delta of Wire_chat_stream.model_content_channel
  | Receiving_response of {
      owner : Wire_chat_journal.response_owner;
      blocks : Wire_chat_stream.model_content_activity list;
    }
  | Response_stopped of Wire_chat_journal.response_owner

let idle = Waiting_for_content

let current_channel = function
  | Waiting_for_content | Response_stopped _ -> None
  | Receiving_delta channel -> Some channel
  | Receiving_response { blocks; _ } ->
      List.find_map
        (fun (block : Wire_chat_stream.model_content_activity) ->
          match block.content_state with
          | Content_observed -> Some block.channel
          | Content_ended -> None)
        blocks

let response_owner = function
  | Receiving_response { owner; _ } | Response_stopped owner -> Some owner
  | Waiting_for_content | Receiving_delta _ -> None

let start_response owner = Receiving_response { owner; blocks = [] }

let note_content current (event : Wire_chat_stream.model_content_activity) =
  let compare = Wire_chat_journal.compare_response_owner in
  let start () = Some (Receiving_response { owner = event.owner; blocks = [ event ] }) in
  match current with
  | Waiting_for_content | Receiving_delta _ -> start ()
  | Response_stopped owner -> if compare event.owner owner > 0 then start () else None
  | Receiving_response { owner; blocks } ->
      let order = compare event.owner owner in
      if order < 0 then None
      else if order > 0 then start ()
      else
        let same_block (block : Wire_chat_stream.model_content_activity) =
          Int.equal block.block_index event.block_index
        in
        match blocks with
        | latest :: _ when same_block latest
                           && latest.content_state = event.content_state
                           && latest.channel = event.channel ->
            Some current
        | _ :: _ | [] -> (
            match List.find_opt same_block blocks with
            | Some block when block.content_state = Content_ended || block.channel <> event.channel ->
                None
            | Some _ | None ->
                Some
                  (Receiving_response
                     { owner; blocks = event :: List.filter (fun block -> not (same_block block)) blocks }))

let note_delta current channel delta =
  match current with
  | Waiting_for_content | Receiving_delta _ ->
      if String.equal delta "" then current else Receiving_delta channel
  | Receiving_response _ | Response_stopped _ -> current

let stop_response current owner =
  match current with
  | Receiving_response { owner = prev; _ } ->
      if Wire_chat_journal.compare_response_owner owner prev = 0 then Response_stopped owner else current
  | Response_stopped _ -> current
  | Waiting_for_content | Receiving_delta _ -> Response_stopped owner

let end_unowned = function
  | Waiting_for_content | Receiving_delta _ -> Waiting_for_content
  | (Receiving_response _ | Response_stopped _) as current -> current

let retire = function
  | Waiting_for_content | Receiving_delta _ -> Waiting_for_content
  | Receiving_response { owner; _ } | Response_stopped owner -> Response_stopped owner
