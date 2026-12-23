let observe_silent ~kind:_ f =
  try f ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | _ -> ()
