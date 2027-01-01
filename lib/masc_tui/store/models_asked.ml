type origin = { chosen_in : Models_panel.t option; follows : bool }
type t = (Models_save.action * origin) list

let add chosen_in action t =
  (Models_save.afresh action, { chosen_in; follows = true }) :: t

let origin_of action t = List.assoc_opt (Models_save.afresh action) t

let follows action t =
  match origin_of action t with Some { follows; _ } -> follows | None -> false

let on_origins change = List.map (fun (action, origin) -> (action, change origin))
let left_behind = on_origins (fun origin -> { origin with follows = false })

let update settings panel =
  List.map (fun (action, origin) ->
      let chosen_in = Option.map panel origin.chosen_in in
      (Models_save.follow_action settings action, { origin with chosen_in }))

let retire_listings = update None Models_panel.retire_listings

let follow ~before ~after = update (Some after) (Models_panel.follow ~before ~after)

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
    | Go _ -> true
    | Connect _ | Read_file -> false
  in
  List.exists (fun (action, _) -> takes_it action)
