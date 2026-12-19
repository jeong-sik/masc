(* See the interface. *)

(* xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx, as crypto.randomUUID() and Uuidm
   print it. *)
let uuid_length = 36
let uuid_dash_positions = [ 8; 13; 18; 23 ]

let uuid_shaped text =
  let fits (index, character) =
    if List.mem index uuid_dash_positions
    then Char.equal character '-'
    else (
      match character with
      | '0' .. '9' | 'a' .. 'f' -> true
      | (_ : char) -> false)
  in
  String.length text = uuid_length && Seq.for_all fits (String.to_seqi text)
;;

module Uuid_text = struct
  type t = string

  let of_string text = if uuid_shaped text then Some text else None
  let to_string text = text
  let equal = String.equal
  let compare = String.compare

  module Map = Map.Make (String)
end

let uuid_rng = Domain.DLS.new_key Random.State.make_self_init

module Device_id = struct
  include Uuid_text

  let generate () = Uuidm.to_string (Uuidm.v4_gen (Domain.DLS.get uuid_rng) ())
end

module Tab_id = Uuid_text

module Stream_token = struct
  type t = int

  let next = Atomic.make 0
  let fresh () = Atomic.fetch_and_add next 1
  let equal = Int.equal
  let compare = Int.compare

  module Set = Set.Make (Int)
end

module Report_seq = struct
  type t = int

  let first = 1
  let of_int value = if value >= first then Some value else None
  let to_int value = value
  let compare = Int.compare
end
