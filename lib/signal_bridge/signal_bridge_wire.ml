module Read = Signal_triggers.Read

let rec next reader decode =
  match decode (Cstruct.to_string (Eio.Buf_read.peek reader)) 0 with
  | Read.Read (value, used) -> Eio.Buf_read.consume reader used; Ok value
  | Read.Refused why -> Error why
  | Read.Short bytes -> Eio.Buf_read.ensure reader bytes; next reader decode
  | Read.Bad_offset _ -> invalid_arg "Signal_bridge.Wire.next: the decoder refused the start of the bytes"
