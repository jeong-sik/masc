type t = Human_operator | System_llm_agent [@@deriving enumerate]

let to_string = function
  | Human_operator -> "human_operator"
  | System_llm_agent -> "system_llm_agent"

let of_string value =
  List.find_opt (fun kind -> String.equal (to_string kind) value) all
