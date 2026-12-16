type t = string

let byte_count = 16

(* A Stdlib mutex is enough: making the value yields to no other fiber. *)
let lock = Mutex.create ()
let made = ref None

let this_process () =
  Mutex.protect lock (fun () ->
      match !made with
      | Some incarnation -> incarnation
      | None ->
        let incarnation = Random_id.hex ~bytes:byte_count in
        made := Some incarnation;
        incarnation)

let is_lower_hex = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false

let of_string s =
  if String.length s = 2 * byte_count && String.for_all is_lower_hex s
  then Ok s
  else Error (Printf.sprintf "incarnation %S is not %d lowercase hex" s (2 * byte_count))

let to_string t = t
let equal = String.equal
