type t = string

let of_string text =
  match Url_text.read_as_written text with
  | None -> None
  | Some uri ->
    (match Uri.scheme uri, Uri.userinfo uri with
     | Some ("http" | "https"), None -> Some text
     | (Some _ | None), (Some _ | None) -> None)
;;

let elevenlabs = "https://api.elevenlabs.io/v1"

(* [of_string] has read this text once, so the reading does not fail. *)
let uri = Uri.of_string

let expected =
  "an http:// or https:// address with a host and no user name; a host name cannot start \
   with an IPv4 address, and a port is from 1 to 65535"
;;
