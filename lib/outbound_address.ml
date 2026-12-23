let is_loopback_or_unspecified_host host =
  Host_address.is_loopback_host host
  || Host_address.is_unspecified_host host

let port_of_uri uri =
  match Uri.port uri with
  | Some port -> port
  | None -> (
      match Option.map String.lowercase_ascii (Uri.scheme uri) with
      | Some "https" -> 443
      | Some _ | None -> 80)

type host_refusal =
  | Missing_host
  | Local_host_name
  | No_address
  | Resolver_failed of string
  | Refused_address of Public_address.refusal
  | Non_ip_address

let host_refusal_to_string = function
  | Missing_host -> "missing host"
  | Local_host_name -> "host is not allowed"
  | No_address -> "dns resolution returned no addresses"
  | Resolver_failed detail -> "dns failure: " ^ detail
  | Refused_address refusal ->
      "resolved address is not allowed: " ^ Public_address.refusal_to_string refusal
  | Non_ip_address -> "resolved address is not an IP address"

(* Admission of outbound destinations named by web
   content, a request or a model. *)
let resolve_allowed_host ~net (uri : Uri.t) =
  try
    match Uri.host uri with
    | None -> Error Missing_host
    | Some host when is_loopback_or_unspecified_host host ->
        Error Local_host_name
    | Some host -> (
        let service = Int.to_string (port_of_uri uri) in
        match Eio.Net.getaddrinfo_stream ~service net host with
        | [] -> Error No_address
        | items ->
            let rec admit accumulated = function
              | [] -> Ok (List.rev accumulated)
              | `Unix _ :: _ -> Error Non_ip_address
              | `Tcp (ip, _) :: rest -> (
                  match Public_address.(ip_refusal (of_eio ip)) with
                  | Some refusal -> Error (Refused_address refusal)
                  | None -> admit (ip :: accumulated) rest)
            in
            admit [] items)
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn -> Error (Resolver_failed (Printexc.to_string exn))
