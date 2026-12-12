type t =
  | Shared
  | Keeper_app of { keeper_name : string }

let compare a b =
  match a, b with
  | Shared, Shared -> 0
  | Shared, Keeper_app _ -> -1
  | Keeper_app _, Shared -> 1
  | Keeper_app { keeper_name = a }, Keeper_app { keeper_name = b } -> String.compare a b
