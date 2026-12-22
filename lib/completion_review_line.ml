module Key = struct
  type t =
    { task_id : string
    ; verification_id : string
    }

  let compare left right =
    match String.compare left.task_id right.task_id with
    | 0 -> String.compare left.verification_id right.verification_id
    | order -> order
  ;;
end

module Keys = Map.Make (Key)

type state =
  | In_line
  | Running of { woken : bool }

type t = state Keys.t Atomic.t

let create () = Atomic.make Keys.empty

let rec step line key transition =
  let current = Atomic.get line in
  let state, answer = transition (Keys.find_opt key current) in
  let next = Keys.update key (fun _ -> state) current in
  if Atomic.compare_and_set line current next then answer else step line key transition
;;

let enter line key =
  step line key (function
    | None -> Some In_line, true
    | Some In_line -> Some In_line, false
    | Some (Running _) -> Some (Running { woken = true }), false)
;;

let begin_turn line key =
  step line key (function
    | Some In_line -> Some (Running { woken = false }), true
    | (None | Some (Running _)) as state -> state, false)
;;

let claim line key =
  step line key (function
    | None -> Some (Running { woken = false }), true
    | Some In_line -> Some (Running { woken = true }), true
    | Some (Running _) as state -> state, false)
;;

let finish line key =
  step line key (function
    | Some (Running { woken }) -> None, woken
    | (None | Some In_line) as state -> state, false)
;;
