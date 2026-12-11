type target = Post of Board_types.Post_id.t | Comment of Board_types.Comment_id.t
type t = { target : target; producer : string; turn : Ids.Turn_ref.t; revision : string }

let event_id t = match t.target with
  | Post id -> Board_types.Post_id.to_string id
  | Comment id -> Board_types.Comment_id.to_string id

let to_yojson t =
  let kind = match t.target with Post _ -> "post" | Comment _ -> "comment" in
  `Assoc ["kind", `String kind; "id", `String (event_id t); "producer", `String t.producer;
          "turn", Ids.Turn_ref.to_yojson t.turn; "revision", `String t.revision]

let of_yojson = function
  | `Assoc raw ->
    let open Result.Syntax in
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) raw with
     | [ "id", `String id; "kind", `String kind; "producer", `String producer;
         "revision", `String revision; "turn", json ] when String.trim revision <> "" ->
        let* target = match kind with
          | "post" -> Board_types.Post_id.of_string id |> Result.map (fun id -> Post id)
                |> Result.map_error Board_types.show_board_error
          | "comment" -> Board_types.Comment_id.of_string id |> Result.map (fun id -> Comment id)
                |> Result.map_error Board_types.show_board_error
          | _ -> Error "Unknown Board work target" in
        let* actor = Board_types.Agent_id.parse producer |> Result.map_error Board_types.show_board_error in
        let* turn = Ids.Turn_ref.of_yojson json in
        if String.equal producer (Board_types.Agent_id.to_string actor)
        then Ok {target; producer; turn; revision} else Error "Invalid Board producer"
     | _ -> Error "Malformed Board work reference")
  | _ -> Error "Expected a Board work reference object"
