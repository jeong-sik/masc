type 'a occurrence = Missing | One of 'a | Duplicate

let observe previous value = match previous with
  | Missing -> One value
  | One _ | Duplicate -> Duplicate

let find key fields =
  let rec search found = function
    | [] -> found
    | (name, value) :: rest ->
        if not (String.equal name key) then search found rest
        else match found with
          | Missing -> search (observe found value) rest
          | One _ | Duplicate -> Duplicate
  in
  search Missing fields

let unique key fields =
  match find key fields with
  | One value -> Some value
  | Missing | Duplicate -> None

let keys_are expected fields =
  List.equal String.equal
    (List.sort String.compare (List.map fst fields))
    (List.sort String.compare expected)
