type t = string

let of_string text =
  match Url_text.read_as_written text with
  | Some uri
    when Option.equal String.equal (Uri.scheme uri) (Some "https")
         && Option.is_none (Uri.userinfo uri) -> Some text
  | Some _ | None -> None
;;

(* [of_string] has read this text once, so the reading does not fail. *)
let uri = Uri.of_string

let expected =
  "an https:// address with a host and no user name; a host name cannot start with an IPv4 \
   address, and a port is from 1 to 65535"
;;
