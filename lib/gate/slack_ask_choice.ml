let max_choices = 25

let action_id position = Printf.sprintf "masc_ask_choice:%d" position

let position_of_action_id text =
  List.init max_choices succ
  |> List.find_opt (fun position -> String.equal text (action_id position))
;;

(* Slack nests interactive elements (a section's accessory, an actions block's
   elements), and a JSON object may repeat a key, so every member is read. *)
let rec first_action_id (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    List.find_map
      (fun (key, value) ->
         match key, value with
         | "action_id", `String text when Option.is_some (position_of_action_id text) ->
           Some text
         | _, value -> first_action_id value)
      fields
  | `List items -> List.find_map first_action_id items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> None
;;
