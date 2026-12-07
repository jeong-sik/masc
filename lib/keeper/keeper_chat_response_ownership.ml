type owner = Keeper_chat_events.response_identity

type t = {
  admitted : owner option;
  closed : owner option;
}

type admission =
  | Admitted of t
  | Server_written of t
  | Stale

let create () = { admitted = None; closed = None }

let owner_order (a : owner) (b : owner) =
  let generation = Int.compare a.response_generation b.response_generation in
  if generation = 0 then Int.compare a.response_scope b.response_scope
  else generation

let admit t (response : Keeper_chat_events.text_response) =
  match response with
  | Keeper_chat_events.Server_text -> Server_written t
  | Keeper_chat_events.Observed_response owner ->
    let closed_out =
      match t.closed with
      | Some closed -> owner_order owner closed <= 0
      | None -> false in
    let precedes_current =
      match t.admitted with
      | Some current -> owner_order owner current < 0
      | None -> false in
    if closed_out || precedes_current then Stale
    else match t.admitted with
      | Some current when owner_order owner current = 0 -> Admitted t
      | Some _ | None -> Admitted {t with admitted=Some owner}

let retire_attempt t =
  let closed = match t.admitted with
   | Some owner ->
     Some
       (match t.closed with
        | Some closed when owner_order closed owner >= 0 -> closed
        | Some _ | None -> owner)
   | None -> t.closed in
  {admitted=None; closed}
