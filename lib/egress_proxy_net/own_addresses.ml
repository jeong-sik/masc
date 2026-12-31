type t =
  | V4 of Ipaddr.V4.t
  | V6 of { address : Ipaddr.V6.t; network : Ipaddr.V6.Prefix.t }

external octets : unit -> (string * string * string) list = "masc_own_address_octets"

let ( let* ) = Result.bind

let of_octets ~interface ~address ~netmask =
  let message read =
    Result.map_error (fun (`Msg detail) -> interface ^ ": " ^ detail) read
  in
  if String.length address = 4 then
    Result.map (fun v4 -> V4 v4) (message (Ipaddr.V4.of_octets address))
  else
    let* address = message (Ipaddr.V6.of_octets address) in
    let* netmask = message (Ipaddr.V6.of_octets netmask) in
    let* network = message (Ipaddr.V6.Prefix.of_netmask ~netmask ~address) in
    Ok (V6 { address; network })

let read () =
  match octets () with
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
  | found ->
      List.fold_right
        (fun (interface, address, netmask) own ->
          let* own = own in
          let* one = of_octets ~interface ~address ~netmask in
          Ok (one :: own))
        found (Ok [])
