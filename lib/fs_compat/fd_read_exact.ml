let read fd ~length =
  let bytes = Bytes.create length in
  let rec fill offset =
    if offset = length then Some (Bytes.unsafe_to_string bytes)
    else
      match Unix.read fd bytes offset (length - offset) with
      | 0 -> None
      | count -> fill (offset + count)
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> fill offset
  in
  fill 0
