open Result.Syntax

type http_scheme =
  | Http
  | Https

type validated_uri =
  { uri : Uri.t
  ; url : string
  ; scheme : http_scheme
  ; host : string
  ; port : int
  }

let http_scheme_to_string = function
  | Http -> "http"
  | Https -> "https"
;;

let invalid_url url detail =
  Error
    (Http_error.NetworkError
       { message =
           Printf.sprintf
             "invalid URL %S: %s"
             (Api_common.sanitize_url_for_log url)
             detail
       ; kind = Http_error.Unknown
       })
;;

let parse_uri url =
  if String.exists (fun c -> c = '\n' || c = '\r') url
  then invalid_url url "contains line break"
  else
    match Url_text.read url with
    | None -> invalid_url url "unreadable host"
    | Some uri ->
      let* scheme =
        match Option.map String.lowercase_ascii (Uri.scheme uri) with
        | Some "http" -> Ok Http
        | Some "https" -> Ok Https
        | Some unsupported ->
          invalid_url url (Printf.sprintf "unsupported scheme %S" unsupported)
        | None -> invalid_url url "missing HTTP scheme"
      in
      let* host =
        match Uri.host uri with
        | Some host when String.trim host <> "" -> Ok host
        | Some _ | None -> invalid_url url "missing host"
      in
      let* port =
        match Uri.port uri with
        | Some port when port > 0 && port <= 65535 -> Ok port
        | Some port -> invalid_url url (Printf.sprintf "invalid port %d" port)
        | None ->
          Ok
            (match scheme with
             | Http -> 80
             | Https -> 443)
      in
      (* The connection is opened to the host and the port that were read, so
         they have to be the ones in the text. *)
      if Option.is_none (Url_text.read_as_written url)
      then invalid_url url Url_text.readable_server
      else Ok { uri; url; scheme; host; port }
;;
