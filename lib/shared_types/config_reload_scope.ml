type t = Hot_reload | Next_turn | Restart_required

let to_string = function
  | Hot_reload -> "hot_reload"
  | Next_turn -> "next_turn"
  | Restart_required -> "restart_required"

let of_string = function
  | "hot_reload" -> Some Hot_reload
  | "next_turn" -> Some Next_turn
  | "restart_required" -> Some Restart_required
  | _ -> None

let combine a b =
  match a with
  | Hot_reload -> b
  | Restart_required -> Restart_required
  | Next_turn ->
      match b with
      | Hot_reload | Next_turn -> Next_turn
      | Restart_required -> Restart_required
