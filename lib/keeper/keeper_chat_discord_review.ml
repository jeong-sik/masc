module Review = Keeper_chat_review

type part = Review.part

let embed (value : Discord_rest_client.embed) : part =
  Embed { link = Option.map Review.destination value.url
        ; image = Option.map Review.destination value.image
        ; title = value.title; description = value.description
        ; fields = List.map (fun (name, text, _) -> name, text) value.fields }

let file ~media_type ~bytes ~description:title : part =
  File { name = None; title; media_type; bytes; stand_in = None }

let audio ~message_text : part = Block (Audio { message_text })
let unavailable : part = Unavailable

let release review ~text ~parts ~private_refs =
  let withheld =
    Error (Discord_rest_client.Other
      { request_id = "keeper_chat_discord.not_released"
      ; reason = "Discord reply was not released"; body_bytes = 0 })
  in
  if text = "" && parts = [] then Ok ()
  else
    try
      let draft = Review.draft ~text ~parts ~private_refs in
      match review ~draft with Ok () -> Ok () | Error _ -> withheld
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | _ -> withheld
