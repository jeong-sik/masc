(* See [keeper_chat_discord_text.mli]. *)

module Rest = Discord_rest_client

let limit = Rest.message_content_limit

let send_chunks ~post content =
  let rec send chunks =
    match chunks () with
    | Seq.Nil -> Ok ()
    | Seq.Cons (chunk, remaining) ->
      (match post ~content:chunk with
       | Ok () -> send remaining
       | Error error ->
         Log.Keeper.warn "keeper_chat_discord: send_message failed: %s"
           (Format.asprintf "%a" Rest.pp_error error);
         Error error)
  in
  send (Rest.chunks (Observability_redact.redact_text content) ~limit)
;;

let has_words text = not (String.equal (String.trim text) "")

let live draft ~trail =
  let text =
    Keeper_chat_reply_draft.stable_preview draft
    |> Keeper_chat_discord_visuals.preview
    |> Observability_redact.redact_text
  in
  match trail with
  | None ->
    let text = String_util.utf8_char_prefix ~max_chars:limit text in
    text, has_words text
  | Some block ->
    let block = Observability_redact.redact_text block in
    let room = limit - String_util.utf8_length block - 1 in
    (match String_util.utf8_char_prefix ~max_chars:room text with
     | "" -> block, false
     | text -> text ^ "\n" ^ block, has_words text)
;;

let final_parts ~text ~trail =
  let chunks =
    Rest.chunks (Observability_redact.redact_text text) ~limit |> List.of_seq
  in
  match trail with
  | None -> chunks, None
  | Some block ->
    let block = Observability_redact.redact_text block in
    (match List.rev chunks with
     | [] -> [], Some block
     | last :: earlier ->
       let joined = last ^ "\n" ^ block in
       if String_util.utf8_length joined <= limit
       then List.rev (joined :: earlier), None
       else chunks, Some block)
;;
