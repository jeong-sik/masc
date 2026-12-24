(* See the interface. *)

type t =
  | Json of Yojson.Safe.t
  | Malformed of string

let decode text =
  match Yojson.Safe.from_string text with
  | json -> Json json
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    (* Whatever the parser raises on text it cannot read makes the text
       malformed, a stack exhausted by its nesting included. *)
    Malformed (Printexc.to_string exn)
;;

let parse text =
  if String.length text < Safe_ops.json_parse_offload_min_bytes
  then decode text
  else Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () -> decode text)
;;

let json = function
  | Json json -> Some json
  | Malformed (_ : string) -> None
;;

let field key = function
  | Json (`Assoc fields) -> List.assoc_opt key fields
  | Json (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _)
  | Malformed (_ : string) -> None
;;
