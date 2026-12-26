(* See [keeper_chat_discord_receipt.mli]. *)

module Calls = Keeper_chat_discord_calls
module Laws = Connector_laws
module Rest = Discord_rest_client

type t =
  { tell : answer:Ids.Turn_ref.t option -> (unit, Laws.failed_reply) result -> unit
  ; text_flight : Calls.flight
  ; mutable reply : Laws.reply_receipt
  ; mutable text : Laws.reply_receipt
  }

let create tell =
  { tell
  ; text_flight = Calls.flight ()
  ; reply = Laws.No_receipt
  ; text = Laws.No_receipt
  }
;;

let text_flight t = t.text_flight

let record t evidence =
  t.text <- Laws.record_part t.text evidence;
  t.reply <- Laws.record_part t.reply evidence
;;

let observe ?(may_exist = false) t result =
  record t
    (match result with
     | Ok () -> Laws.Committed
     | Error error when (not may_exist) && Rest.rejected_before_effect error ->
       Laws.No_evidence
     | Error _ -> Laws.Uncertain);
  result
;;

let unless_cancelled t ~may_exist request =
  match request () with
  | result -> result
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    record t
      (if Calls.in_flight t.text_flight || may_exist
       then Laws.Uncertain
       else Laws.No_evidence);
    raise exn
;;

let uploaded t report = t.reply <- Connector_upload.record t.reply report
let text_complete t = Laws.body_complete t.text

let finish t ~answer =
  match t.reply with
  | Laws.No_receipt -> ()
  | Laws.Reply_complete -> t.tell ~answer (Ok ())
  | Laws.Reply_failed failure -> t.tell ~answer:None (Error failure)
;;
