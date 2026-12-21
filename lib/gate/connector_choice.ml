type selection = { position : int; label : string }

let pick ~value ~label =
  match int_of_string_opt value with
  | Some position when position > 0 && String.equal (string_of_int position) value
                       && String.trim label <> "" -> Some { position; label }
  | Some _ | None -> None
;;

let unique compare xs = List.length (List.sort_uniq compare xs) = List.length xs
let distinct labels = unique String.compare labels

let matches ~multiple ~labels selected =
  (match selected with [] -> false | [ _ ] -> true | _ :: _ :: _ -> multiple)
  && unique Int.compare (List.map (fun s -> s.position) selected)
  && List.for_all
       (fun { position; label } ->
         Option.equal String.equal (List.nth_opt labels (position - 1)) (Some label))
       selected
;;

module Wire = struct
  let fields key = function
    | `Assoc fields -> List.filter_map (fun (k, v) -> if String.equal key k then Some v else None) fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> []
  ;;

  let field key json = match fields key json with [ v ] -> Some v | [] | _ :: _ :: _ -> None

  let optional key json =
    match fields key json with
    | [] | [ `Null ] -> Some None
    | [ `String s ] when String.trim s <> "" -> Some (Some s)
    | [ `String _ | `Assoc _ | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ ]
    | _ :: _ :: _ -> None
  ;;

  let string key json = Option.join (optional key json)

  let items key json =
    match field key json with
    | Some (`List items) -> Some items
    | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) | None -> None
  ;;

  let traverse f xs =
    let rec loop acc = function
      | [] -> Some (List.rev acc)
      | x :: rest ->
        (match f x with Some y -> loop (y :: acc) rest | None -> None)
    in
    loop [] xs
  ;;
end
