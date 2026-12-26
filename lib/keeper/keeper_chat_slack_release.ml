(* See [keeper_chat_slack_release.mli]. *)

type file =
  { filename : string
  ; title : string option
  ; content_type : string
  ; size_bytes : int
  ; stand_in : Keeper_chat_review.block option
  }

type reply =
  { stage : Keeper_chat_run_signal.reply_stage
  ; text : string
  ; blocks : Keeper_chat_review.block list
  ; files : file list
  ; unavailable_files : int
  }

let file hide (item : Keeper_chat_reply_media.item) : file =
  { filename = hide item.filename
  ; title = Option.map hide item.title
  ; content_type = item.content_type
  ; size_bytes = String.length item.bytes
  ; stand_in = None
  }
;;

let ask release ~private_refs ~stage ~text ~blocks ~items ~unavailable_files =
  (* Report omissions to the reviewer only when there is something
     to release. An unavailable file cannot authorize a message. *)
  if String.equal text "" && List.is_empty blocks && List.is_empty items
  then Ok ()
  else (
    let hide = Keeper_chat_review.hide_refs private_refs in
    let reply =
      { stage
      ; text = hide text
      ; blocks = List.map (Keeper_chat_review.map_block hide) blocks
      ; files = List.map (file hide) items
      ; unavailable_files
      }
    in
    (* Catch only the review callback. The ordinary refusal path settles the
       delivery once, even when the review fails after yielding. *)
    match release reply with
    | result -> result
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception _ -> Error "Slack reply review failed")
;;
