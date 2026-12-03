type cursor =
  { created_at : float
  ; operation_id : Keeper_operation_id.t
  }

let compare_cursor a b =
  let order = Float.compare a.created_at b.created_at in
  if order <> 0 then order
  else String.compare
    (Keeper_operation_id.to_string a.operation_id)
    (Keeper_operation_id.to_string b.operation_id)
;;

module Cursors = Set.Make (struct
    type t = cursor
    let compare = compare_cursor
  end)

module Sender_map = Map.Make (String)
module Operation_map = Map.Make (struct
    type t = Keeper_operation_id.t
    let compare a b =
      String.compare (Keeper_operation_id.to_string a) (Keeper_operation_id.to_string b)
  end)

type t =
  { by_sender : Cursors.t Sender_map.t
  ; by_operation : (string * cursor) Operation_map.t
  }

let empty = { by_sender = Sender_map.empty; by_operation = Operation_map.empty }

let add index ~sender cursor =
  match Operation_map.find_opt cursor.operation_id index.by_operation with
  | Some (previous_sender, previous)
    when String.equal previous_sender sender && compare_cursor previous cursor = 0 ->
    Ok index
  | Some _ -> Error cursor.operation_id
  | None ->
    let rows = Option.value (Sender_map.find_opt sender index.by_sender) ~default:Cursors.empty in
    Ok
      { by_sender = Sender_map.add sender (Cursors.add cursor rows) index.by_sender
      ; by_operation = Operation_map.add cursor.operation_id (sender, cursor) index.by_operation
      }
;;

let select index ~sender ~before ~count =
  match Sender_map.find_opt sender index.by_sender with
  | None -> []
  | Some rows ->
    let older = match before with
      | None -> rows
      | Some cursor -> let lower, _, _ = Cursors.split cursor rows in lower
    in
    Cursors.to_rev_seq older |> Seq.take count |> List.of_seq
;;
