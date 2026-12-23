module State = Trpg_state

let text value : Yojson.Safe.t = `String value

let words = [
  "width", string_of_int Trpg_picture.grid_width; "height", string_of_int Trpg_picture.grid_height;
  "shapes", string_of_int Trpg_picture.most_shapes; "points", string_of_int Trpg_picture.most_points;
]

let tokens = List.map fst words
let filled prompt = Trpg_prompt.fill prompt (fun token -> Option.value (List.assoc_opt token words) ~default:"")

let told_in (table : State.t) round =
  match table.told with
  | Some told when Int.equal told.of_round round ->
    Some [ "narration", text told.narration; "epilogue", text told.epilogue ]
  | Some _ | None ->
    Option.map (fun (scene : Trpg_event.scene) ->
        [ "narration", text scene.narration; "situation", text scene.situation ]) (State.scene_of table round)

let request system (table : State.t) (asked : State.drawing Trpg_scene_laws.asked) =
  Option.map (fun told : Yojson.Safe.t ->
      let scene : Yojson.Safe.t = `Assoc [
          "premise", text table.opened.premise; "theme", text table.opened.theme;
          "scene", `Assoc (("round", `Int asked.of_round) :: told) ] in
      `Assoc [ "kind", text "exact_output"; "request_id", text asked.by_name.request_id; "output", text "draw";
               "system", text system;
               "messages", `List [ `Assoc [ "role", text "user";
                                            "text", text (Yojson.Safe.to_string (Yojson.Safe.sort scene)) ] ];
               "unconfigured", text "refuse" ]) (told_in table asked.of_round)
