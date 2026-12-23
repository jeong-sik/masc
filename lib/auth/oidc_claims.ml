(* See the interface. *)

open Result.Syntax

type error =
  | Issuer_differs
  | Audience_is_a_list
  | Audience_not_this_client
  | Nonce_differs

let error_to_string ~provider ~flow = function
  | Issuer_differs -> "the ID token was not issued by " ^ provider
  | Audience_is_a_list -> "the ID token names several audiences"
  | Audience_not_this_client -> "the ID token was issued for another client"
  | Nonce_differs -> "the ID token nonce is not the nonce of this " ^ flow
;;

let check condition error = if condition then Ok () else Error error

let issuer ~is_issuer payload =
  check (Option.fold ~none:false ~some:is_issuer (Json_util.get_string payload "iss")) Issuer_differs
;;

let audience ~client_id payload =
  match Json_util.assoc_member_opt "aud" payload with
  | Some (`String aud) -> check (String.equal aud client_id) Audience_not_this_client
  | Some (`List _) -> Error Audience_is_a_list
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _) | None ->
    Error Audience_not_this_client
;;

let same_nonce ~nonce payload =
  check
    (match Json_util.get_string payload "nonce" with
     | Some claimed -> Eqaf.equal claimed nonce
     | None -> false)
    Nonce_differs
;;

let verify ~is_issuer ~client_id ~nonce payload =
  let* () = issuer ~is_issuer payload in
  let* () = audience ~client_id payload in
  same_nonce ~nonce payload
;;
