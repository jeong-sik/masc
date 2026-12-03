type cursor =
  { created_at : float
  ; operation_id : Keeper_operation_id.t
  }

let compare_operation_id left right =
  String.compare (Keeper_operation_id.to_string left) (Keeper_operation_id.to_string right)
;;

let compare_cursor a b =
  let order = Float.compare a.created_at b.created_at in
  if order <> 0 then order else compare_operation_id a.operation_id b.operation_id
;;

module Cursors = Set.Make (struct
    type t = cursor
    let compare = compare_cursor
  end)

module Sender_map = Map.Make (String)

type candidate = { sender : string; cursor : cursor }

module Operations = Set.Make (struct
    type t = candidate
    let compare a b = compare_operation_id a.cursor.operation_id b.cursor.operation_id
  end)

type t =
  { by_sender : Cursors.t Sender_map.t
  ; by_operation : Operations.t
  }

let empty = { by_sender = Sender_map.empty; by_operation = Operations.empty }

let add index ~sender cursor =
  let canonical_sender, cursors =
    (* The stored key is the canonical representative for this value. Reuse
       it without retaining a separate bucket for each distinct sender. *)
    match Sender_map.find_first_opt
            (fun key -> String.compare key sender >= 0) index.by_sender with
    | Some (key, cursors) when String.equal key sender -> key, cursors
    | Some _ | None -> sender, Cursors.empty
  in
  let candidate = { sender = canonical_sender; cursor } in
  match Operations.find_opt candidate index.by_operation with
  | Some previous
    when String.equal previous.sender canonical_sender && compare_cursor previous.cursor cursor = 0 ->
    Ok index
  | Some _ -> Error cursor.operation_id
  | None ->
    Ok
      { by_sender = Sender_map.add canonical_sender (Cursors.add cursor cursors) index.by_sender
      ; by_operation = Operations.add candidate index.by_operation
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
