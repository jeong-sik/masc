(* See [keeper_chat_discord_calls.mli]. *)

module Pacing = Keeper_chat_reply_draft.Pacing
module Rest = Discord_rest_client
module Text = Keeper_chat_discord_text

type transport =
  { post : nonce:Rest.nonce -> content:string -> (string, Rest.error) result
  ; edit : message_id:string -> content:string -> (unit, Rest.error) result
  ; delete : message_id:string -> (unit, Rest.error) result
  ; send : content:string -> (unit, Rest.error) result
  ; send_embed : Rest.embed -> (unit, Rest.error) result
  ; prepare_files :
      (files:Rest.upload * Rest.upload list ->
       (unit -> (string, Rest.error) result, string) result)
        option
  }

type t =
  { transport : transport
  ; authorize : Rest.authorization
  ; sleep : (float -> unit) option
  ; pacing : Pacing.t
  ; mutable limited : Rest.error option  (* the 429 whose delay is still running *)
  }

let create ?now ?sleep ?clock ~authorize transport =
  let sleep =
    match sleep, clock with
    | (Some _ as sleep), _ -> sleep
    | None, Some clock -> Some (Eio.Time.sleep clock)
    | None, None -> None
  in
  { transport; authorize; sleep; pacing = Pacing.create ?now (); limited = None }
;;

let withdrawn = function
  | Rest.Delivery_withdrawn | Rest.Delivery_unverified -> true
  | Rest.Request_refused _
  | Rest.Network _
  | Rest.Http_status _
  | Rest.Discord_api _
  | Rest.Rate_limited _
  | Rest.Other _ -> false
;;

let permitted t request = Rest.if_authorized ~authorize:t.authorize request

(* ------------------------------------------------------------------ *)
(* Whether a request is out *)

type flight = bool ref

let flight () = ref false
let in_flight flight = !flight

(* No request is in flight during the 429 wait or reauthorization. *)
let tracked t flight request =
  permitted t (fun () ->
    flight := true;
    let outcome = request () in
    flight := false;
    outcome)
;;

let post t flight ~nonce ~content =
  tracked t flight (fun () -> t.transport.post ~nonce ~content)
;;

let edit t flight ~message_id ~content =
  tracked t flight (fun () -> t.transport.edit ~message_id ~content)
;;

(* ------------------------------------------------------------------ *)
(* The provider's pause *)

let remember_limit t error =
  match error with
  | Rest.Rate_limited { retry_after_sec; _ } ->
    t.limited <- Some error;
    Pacing.defer t.pacing ~seconds:retry_after_sec
  | Rest.Request_refused _
  | Rest.Delivery_withdrawn
  | Rest.Delivery_unverified
  | Rest.Network _
  | Rest.Http_status _
  | Rest.Discord_api _
  | Rest.Other _ -> ()
;;

(* An outstanding delay and a fresh 429 follow the same policy. A skipped
   preview cleanup leaves the provider deadline for the final answer. *)
let after_pause t ~wait seconds request =
  if Rest.wait_after_limit ?sleep:t.sleep wait seconds
  then (
    t.limited <- None;
    request ())
  else (
    match t.limited with
    | Some error -> Error error
    | None -> request ())
;;

(* Drafts, embeds and audio use the same create-message route. Only a
   request that reached the transport can establish a new deadline. *)
let deliver ?(wait = Rest.Deliver_reply) t request =
  let write () =
    let result = Rest.with_rate_limit_wait ?sleep:t.sleep ~wait request in
    Result.iter_error (remember_limit t) result;
    result
  in
  match Pacing.plan t.pacing Connector_laws.Settle with
  | Pacing.Wait seconds -> after_pause t ~wait seconds write
  | Pacing.Send | Pacing.Merge ->
    t.limited <- None;
    write ()
;;

let delete t ~message_id =
  deliver ~wait:Rest.Best_effort t (fun () -> t.transport.delete ~message_id)
;;

let send_text t flight content =
  Text.send_chunks content ~post:(fun ~content ->
    deliver t (fun () -> tracked t flight (fun () -> t.transport.send ~content)))
;;

let send_remark t content =
  Text.send_chunks content ~post:(fun ~content ->
    deliver t (fun () -> permitted t (fun () -> t.transport.send ~content)))
;;

let send_embed t flight embed =
  deliver t (fun () -> tracked t flight (fun () -> t.transport.send_embed embed))
;;

let send_files t flight ~files =
  match t.transport.prepare_files with
  | None -> Error (Rest.Request_refused "upload transport unavailable")
  | Some prepare ->
    (match prepare ~files with
     | Error detail -> Error (Rest.Request_refused detail)
     | Ok post -> deliver t (fun () -> tracked t flight post))
;;

(* ------------------------------------------------------------------ *)
(* The pace of a live draft *)

let restart_preview t = Pacing.restart t.pacing
let preview_sent t = Pacing.sent t.pacing

let preview_delay t ~retire =
  let intent = if retire then Connector_laws.Retire else Connector_laws.Preview in
  match Pacing.plan t.pacing intent with
  | Pacing.Merge -> None
  | Pacing.Wait seconds -> Some seconds
  | Pacing.Send ->
    t.limited <- None;
    Some 0.
;;

let edit_preview t flight ~retire ~delay ~message_id ~content =
  let write () =
    let send () = edit t flight ~message_id ~content in
    let result =
      if retire
      then Rest.with_rate_limit_wait ?sleep:t.sleep ~wait:Rest.Best_effort send
      else send ()
    in
    Result.iter_error
      (fun error ->
         remember_limit t error;
         preview_sent t)
      result;
    result
  in
  if delay > 0. then after_pause t ~wait:Rest.Best_effort delay write else write ()
;;
