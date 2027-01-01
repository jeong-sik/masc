let key : string option Eio.Fiber.key = Eio.Fiber.create_key ()
let turn_ref_key : Ids.Turn_ref.t option Eio.Fiber.key = Eio.Fiber.create_key ()
let causal_origin_key : Causal_origin.t option Eio.Fiber.key = Eio.Fiber.create_key ()

let in_eio_fiber () =
  match Eio.Fiber.get key with
  | Some _ | None -> true
  | exception Effect.Unhandled _ -> false

let with_keeper name f =
  if in_eio_fiber () then Eio.Fiber.with_binding key (Some name) f else f ()

let with_keeper_turn ~keeper ?turn_ref ?causal_origin f =
  if in_eio_fiber () then
    Eio.Fiber.with_binding key (Some keeper) (fun () ->
      Eio.Fiber.with_binding turn_ref_key turn_ref (fun () ->
        Eio.Fiber.with_binding causal_origin_key causal_origin f))
  else f ()

let without_turn f =
  if in_eio_fiber () then
    Eio.Fiber.with_binding key None (fun () ->
      Eio.Fiber.with_binding turn_ref_key None (fun () ->
        Eio.Fiber.with_binding causal_origin_key None f))
  else f ()

let current_keeper () =
  try Option.join (Eio.Fiber.get key) with Effect.Unhandled _ -> None

let current_turn_ref () =
  try Option.join (Eio.Fiber.get turn_ref_key) with Effect.Unhandled _ -> None

let current_causal_origin () =
  try Option.join (Eio.Fiber.get causal_origin_key) with Effect.Unhandled _ -> None
