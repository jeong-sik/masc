external octets : unit -> string list = "masc_own_address_octets"

let of_octets octets =
  if String.length octets = 4 then Ipaddr.V4 (Ipaddr.V4.of_octets_exn octets)
  else Ipaddr.V6 (Ipaddr.V6.of_octets_exn octets)

let read () =
  match octets () with
  | found -> Ok (List.map of_octets found)
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
