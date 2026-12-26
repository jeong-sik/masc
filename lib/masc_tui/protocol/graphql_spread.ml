let field = "..."

let normalize : Yojson.Safe.t -> Yojson.Safe.t = function
  | `Assoc fields as node -> `Assoc ((field, node) :: fields)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as
    other ->
      other

let restore : Yojson.Safe.t -> Yojson.Safe.t = function
  | `Assoc fields ->
      `Assoc
        (List.concat_map
           (function
             | name, `Assoc spread when String.equal name field -> spread
             | own -> [ own ])
           fields)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as
    other ->
      other
