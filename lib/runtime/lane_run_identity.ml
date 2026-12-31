type t =
  | Librarian
  | Hitl_auto_judge
  | Board_attention
  | Verifier
  | Candle_appraiser
  | Librarian_memory
  | Workspace_memory_curator
  | Workspace_memory_reader
[@@deriving enumerate]

let to_id = function
  | Librarian -> "librarian_exact"
  | Hitl_auto_judge -> "hitl_auto_judge"
  | Board_attention -> "board_attention_exact"
  | Verifier -> "verifier_exact"
  | Candle_appraiser -> "candle_appraiser"
  | Librarian_memory -> "librarian_memory"
  | Workspace_memory_curator -> "workspace_memory_curator"
  | Workspace_memory_reader -> "workspace_memory_reader"
;;

let of_id id = List.find_opt (fun lane -> String.equal (to_id lane) id) all
let equal (left : t) (right : t) = left = right

let keeps_run_records = function
  | Librarian
  | Hitl_auto_judge
  | Board_attention
  | Verifier
  | Candle_appraiser -> true
  | Librarian_memory | Workspace_memory_curator | Workspace_memory_reader -> false
;;
