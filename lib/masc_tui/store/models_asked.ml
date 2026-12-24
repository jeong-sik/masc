type origin = { chosen_in : Models_panel.t option; follows : bool }
type t = (Models_save.action * origin) list

let add chosen_in action t =
  (Models_save.afresh action, { chosen_in; follows = true }) :: t

let origin_of action t = List.assoc_opt (Models_save.afresh action) t

let follows action t =
  match origin_of action t with Some { follows; _ } -> follows | None -> false

let on_origins change = List.map (fun (action, origin) -> (action, change origin))
let left_behind = on_origins (fun origin -> { origin with follows = false })

let follow ~before ~after =
  on_origins (fun origin ->
      let chosen_in = Option.map (Models_panel.follow ~before ~after) origin.chosen_in in
      { origin with chosen_in })

(* What was chosen is not needed any more once it is saved, and the window it was
   chosen in can hold a key. *)
let still_asked (save : Models_save.t) t =
  let unsaved = List.map Models_save.afresh (Models_save.unsaved save) in
  let kept (action, origin) =
    if List.mem action unsaved then Some (action, origin)
    else
      match save.progress with
      | Settling { action = saved; _ } when Models_save.afresh saved = action ->
          Some (action, { origin with chosen_in = None })
      | Quiet | Sending _ | Rereading _ | Settling _ | Stopped _ | Unanswered _ -> None
  in
  List.filter_map kept t

let take_away at =
  let takes_it : Models_save.action -> bool = function
    | Change edit -> Models_edit.takes_away edit at
    | Take_back -> true
    | Connect _ | Read_file -> false
  in
  List.exists (fun (action, _) -> takes_it action)
