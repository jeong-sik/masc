(* Each traversal owns its own Stop, including recursive calls from a
   converter. Keep List.map's constant-stack construction for the common
   case without maintaining an index or reversing a second list. *)
let[@inline always] collect (type error) fill =
  let exception Stop of error in
  let take (result : (_, error) result) =
    match result with
    | Ok value -> value
    | Error error -> raise_notrace (Stop error)
  in
  match fill take with
  | values -> Ok values
  | exception Stop error -> Error error

let map convert = function
  | [] -> Ok []
  | [item] -> Result.map (fun value -> [value]) (convert item)
  | items -> collect (fun take -> List.map (fun item -> take (convert item)) items)

let mapi convert = function
  | [] -> Ok []
  | [item] -> Result.map (fun value -> [value]) (convert 0 item)
  | items -> collect (fun take -> List.mapi (fun i item -> take (convert i item)) items)

let rec iter visit = function
  | [] -> Ok ()
  | item :: rest ->
    match visit item with
    | Ok _ -> iter visit rest
    | Error _ as error -> error
