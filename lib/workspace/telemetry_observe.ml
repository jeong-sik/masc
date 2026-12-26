let observe_silent f =
  try f ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | _ -> ()
