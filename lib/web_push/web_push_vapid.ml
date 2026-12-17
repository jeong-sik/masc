(* See the interface. *)

module Dsa = Mirage_crypto_ec.P256.Dsa

type key =
  { private_key : Dsa.priv
  ; public : string
  }

let of_private_key private_key =
  { private_key; public = Dsa.pub_to_octets (Dsa.pub_of_priv private_key) }
;;

let generate () =
  Crypto_rng.ensure_default ();
  let private_key, (_ : Dsa.pub) = Dsa.generate () in
  of_private_key private_key
;;

let of_private_octets octets = Result.map of_private_key (Dsa.priv_of_octets octets)
let private_octets key = Dsa.priv_to_octets key.private_key
let public_octets key = key.public
let application_server_key key = Web_push_base64url.encode key.public
let sha256 text = Digestif.SHA256.(to_raw_string (digest_string text))
let key_id key = Web_push_base64url.encode (sha256 key.public)

type audience = Audience of string

type audience_error =
  | Not_https of string option
  | Missing_host
  | Port_out_of_range of int

let https_scheme = "https"
let https_default_port = 443
let max_port = 65535

(* Uri gives an IPv6 literal without the brackets the origin needs. *)
let origin_host host =
  let host = String.lowercase_ascii host in
  if String.contains host ':' then "[" ^ host ^ "]" else host
;;

let audience_of_endpoint uri =
  match Uri.scheme uri, Uri.host uri with
  | Some scheme, host when String.equal (String.lowercase_ascii scheme) https_scheme -> (
    match host with
    | None | Some "" -> Error Missing_host
    | Some host -> (
      let origin port = Ok (Audience (https_scheme ^ "://" ^ origin_host host ^ port)) in
      match Uri.port uri with
      | None -> origin ""
      | Some port when port = https_default_port -> origin ""
      | Some port when port < 1 || port > max_port -> Error (Port_out_of_range port)
      | Some port -> origin (":" ^ string_of_int port)))
  | scheme, (_ : string option) -> Error (Not_https scheme)
;;

let audience_to_string (Audience origin) = origin

let audience_error_to_string = function
  | Not_https None -> "push endpoint has no scheme"
  | Not_https (Some scheme) -> "push endpoint scheme is " ^ scheme ^ ", not https"
  | Missing_host -> "push endpoint has no host"
  | Port_out_of_range port -> Printf.sprintf "push endpoint port %d is not 1 to %d" port max_port
;;

let subject = "https://github.com/jeong-sik/masc"
let token_lifetime_seconds = 12 * 60 * 60

(* RFC 7515 section 4.1 header of a JWT signed with ECDSA P-256 SHA-256. *)
let token_header = Web_push_base64url.encode {|{"typ":"JWT","alg":"ES256"}|}

type authorization =
  { header : string
  ; expires_at : int
  }

let authorization key ~audience:(Audience origin) ~now =
  (* Dsa.sign blinds the scalar with bytes from the default generator. *)
  Crypto_rng.ensure_default ();
  let expires_at = int_of_float (Float.floor now) + token_lifetime_seconds in
  let claims =
    Yojson.Safe.to_string
      (`Assoc [ "aud", `String origin; "exp", `Int expires_at; "sub", `String subject ])
  in
  let signing_input = token_header ^ "." ^ Web_push_base64url.encode claims in
  (* RFC 7518 section 3.4: the signature is R then S, each 32 octets. *)
  let r, s = Dsa.sign ~key:key.private_key (sha256 signing_input) in
  let token = signing_input ^ "." ^ Web_push_base64url.encode (r ^ s) in
  { header = "vapid t=" ^ token ^ ", k=" ^ application_server_key key; expires_at }
;;
