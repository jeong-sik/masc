let map (type error) (convert : _ -> (_, error) result) = function
  | [] -> Ok []
  | [item] -> Result.map (fun value -> [value]) (convert item)
  | items ->
    (* List.map builds the final list in constant stack space. Only this
       call can raise Stop, including when convert calls map recursively.
       No second list is needed to reverse the results. *)
    let exception Stop of error in
    let read item =
      match convert item with
      | Ok value -> value
      | Error error -> raise_notrace (Stop error)
    in
    match List.map read items with
    | values -> Ok values
    | exception Stop error -> Error error

let rec iter visit = function
  | [] -> Ok ()
  | item :: rest ->
    match visit item with
    | Ok _ -> iter visit rest
    | Error _ as error -> error
