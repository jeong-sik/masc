(* See the interface. *)

module Exact_output = Agent_core.Exact_output

type unread =
  | Key_file of Runtime_api_key_file.read_error
  | Home_config of string

type t =
  | Unread of unread
  | Address of Exact_output.resolver_endpoint_error

let unread_to_string = function
  | Key_file error -> Runtime_api_key_file.read_error_to_string error
  | Home_config detail -> detail
;;

let address_error_to_string = function
  | Exact_output.Malformed_base_url -> "malformed base URL"
  | Exact_output.Base_url_userinfo_not_allowed -> "base URL userinfo is not allowed"
  | Exact_output.Base_url_query_not_allowed -> "base URL query is not allowed"
  | Exact_output.Base_url_fragment_not_allowed -> "base URL fragment is not allowed"
  | Exact_output.Invalid_request_path -> "invalid request path"
  | Exact_output.Unsupported_gemini_request_path ->
    "Gemini exact targets require the generated endpoint surface"
  | Exact_output.Invalid_gemini_model_path -> "invalid Gemini model path"
;;

let to_string = function
  | Unread unread -> unread_to_string unread
  | Address error -> "MASC's own jobs cannot send to its address: " ^ address_error_to_string error
;;
