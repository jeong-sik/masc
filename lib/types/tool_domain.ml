type t =
  | Work
  | Board
  | Knowledge
  | Memory
  | Files
  | Execution
  | Web
  | Messaging
  | Keepers
  | Lanes
  | Judgement
  | Candle
  | Media
  | Play
  | Operation
[@@deriving enumerate]

let to_wire = function
  | Work -> "work"
  | Board -> "board"
  | Knowledge -> "knowledge"
  | Memory -> "memory"
  | Files -> "files"
  | Execution -> "execution"
  | Web -> "web"
  | Messaging -> "messaging"
  | Keepers -> "keepers"
  | Lanes -> "lanes"
  | Judgement -> "judgement"
  | Candle -> "candle"
  | Media -> "media"
  | Play -> "play"
  | Operation -> "operation"
;;

let of_wire wire =
  List.find_opt (fun domain -> String.equal wire (to_wire domain)) all
;;
