(* A patch and the label beside a tool result spell the same facts. *)
open Outside_text_laws

let standing = function
  | Linked_person -> "linked_person"
  | Guest -> "guest"
  | Stranger -> "stranger"
  | Bot -> "bot"
  | Web -> "web"
  | Addon_outside -> "addon_outside"
  | Workspace_file -> "workspace_file"
  | Unknown -> "unknown"

let effect_name = function
  | Within -> "within"
  | Answers_here -> "answers_here"
  | Posts_elsewhere -> "posts_elsewhere"
  | Hands_off -> "hands_off"
  | Persists -> "persists"
  | Writes_outside -> "writes_outside"
  | Sends_to_network -> "sends_to_network"
  | Runs_code -> "runs_code"

let standings =
  [ Linked_person; Guest; Stranger; Bot; Web; Addon_outside; Workspace_file; Unknown ]

let effects =
  [ Within; Answers_here; Posts_elsewhere; Hands_off; Persists; Writes_outside;
    Sends_to_network; Runs_code ]

let outward_effects = List.filter outward effects

let find label values name =
  List.find_opt (fun value -> String.equal (label value) name) values

let standing_named = find standing standings
let effect_named = find effect_name effects
