open Mac_apps.Mac_port
open Result.Syntax

(* The way of a drag, in so many moves. *)
let moves = 12
let between_moves = 0.015

let longest_for_a_menu = 3.

(* An app looks into its menu bar in the time that a person needs to see it. *)
let longest_for_an_item = 0.5

(* The caret stands in a field a moment after the press. *)
let longest_for_the_caret = 0.5

(* The cursor is where it was sent a moment later, but for a fraction of a point. *)
let longest_for_the_cursor = 0.5
let near = 2.

(* These open their menu when they are pressed. Another element has one for a right click. *)
let pressed_for_a_menu = [ "AXPopUpButton"; "AXMenuButton" ]

let clicked { Steps.button; count; held = _ } =
  (match button with Left -> "clicked" | Right -> "right clicked" | Middle -> "clicked with the middle button")
  ^ if count = 1 then "" else Printf.sprintf " %d times" count

let place_said = function
  | Steps.Element number -> Printf.sprintf "[%d]" number
  | At at -> Words.at at

(* What an app does for a person with a screen reader. It goes by no place. *)
let is_for_the_app ~front = function
  | { Steps.button = Left; count = 1; held = [] } -> not front
  | { button = Left | Right | Middle; count = _; held = _ } -> false

let not_in_the_back = "this macOS takes no pointer for a window in the back: set front to true"
let no_rest_in_the_back = "an app minds a pointer that only rests on something when it is in front: set front to true"

(* A page that draws has gone on by a point long before. Chromium says where its texts are every half second at most. *)
let longest_for_a_point = 0.8

let one_point distance = if distance > 0 then 1 else if distance < 0 then -1 else 0

module Make (Mac : S) = struct
  module Aim_of = Aim.Make (Mac)
  module Tree_of = Tree.Make (Mac)
  module Menus_of = Menus.Make (Mac)
  module Pages_of = Pages.Make (Mac)
  module Eye_of = Eye.Make (Mac)
  module Windows_of = Windows.Make (Mac)

  let on_what { Aim_of.under; _ } =
    Option.fold under ~none:"" ~some:(fun (item : Mac.element Tree.item) -> ", on " ^ Words.called item.told)

  let nothing_scrolls (run : Aim_of.t) =
    let way = match Windows_of.state_of_the_screen () with
      | Some state -> ", and " ^ state ^ ": name"
      | None -> if run.front then ": name" else ": set front to true, or name" in
    Printf.sprintf "the wheel moves nothing there. %s%s an element, and the step that uses it brings it into view"
      (String.capitalize_ascii Pages.at_rest) way

  (* -- The mouse. -- *)

  let in_window { Aim_of.window; on_screen; _ } =
    { x = on_screen.x -. window.frame.left; y = on_screen.y -. window.frame.top }

  let taken it = if it then Ok () else Error not_in_the_back

  let mouse run (spot : Aim_of.spot) motion ~clicks held =
    taken (Mac.mouse (Aim_of.towards run spot.window) motion ~on_screen:spot.on_screen ~in_window:(in_window spot)
             ~clicks held)

  (* A hand is over a thing before it presses it, and takes its window to the keyboard as it does. *)
  let come_to (run : Aim_of.t) (spot : Aim_of.spot) held =
    let* () = Aim_of.reachable run spot in
    if not run.front then Ok ()
    else
      let* () = Ending.movement run.ending (fun () -> mouse run spot Move ~clicks:0 held) in
      run.clock.sleep Aim.moment;
      let is_there () =
        let { x; y } = Mac.cursor () in
        Float.abs (x -. spot.on_screen.x) <= near && Float.abs (y -. spot.on_screen.y) <= near in
      if Aim_of.until run ~most:longest_for_the_cursor is_there then Ok ()
      else Error "the pointer does not get there: the place is beyond the edge of the screen, or somebody moves the mouse"

  let attend (run : Aim_of.t) (spot : Aim_of.spot) = if run.front then None else Aim_of.attend run spot.window

  (* Says what is to doubt about it. *)
  let press (run : Aim_of.t) spot { Steps.button; count; held } =
    let* () = Aim_of.known run spot in
    let doubt = attend run spot in
    let* () = come_to run spot held in
    let rec from click =
      if click > count then Ok doubt
      else
        let* () = Ending.movement run.ending (fun () ->
            let* () = mouse run spot (Down button) ~clicks:click held in
            run.clock.sleep Aim.moment;
            mouse run spot (Up button) ~clicks:click held) in
        run.clock.sleep Aim.moment;
        from (click + 1) in
    from 1

  (* What is typed next goes to the caret, so a press on a field has to bring it there. *)
  let caret_for run { Steps.button; _ } goal = match button with
    | Left -> Option.map (fun goal -> { Aim_of.goal; before = Aim_of.focused run }) goal
    | Right | Middle -> None

  let in_field element = Option.map (fun field -> Aim_of.In_field field) (Tree_of.field_at element)

  (* The cell of a table in a text can be a field of its own, and the text has the keyboard for it. The mouse puts the
     caret where it presses. When the app does the press, the caret can stay in another cell. *)
  let with_the_caret (run : Aim_of.t) caret ~is_by_mouse (done_ : Aim.done_) =
    let is_there ({ Aim_of.goal; before = _ } as caret) =
      not (Aim_of.is_missing run caret)
      || match goal with
      | In_field field -> is_by_mouse && Aim_of.is_in_the_text_with_the_keyboard run field
      | At_place _ -> false in
    let comes caret = Aim_of.shows_caret run caret ~most:longest_for_the_caret (fun () -> is_there caret) in
    let is_only_chosen field = Option.fold ~none:false ~some:(fun before -> Tree_of.is_chosen_from before field) in
    let has_it ({ Aim_of.goal; before } as caret) =
      comes caret
      || match goal with
      | In_field field ->
        is_only_chosen field before || (Aim_of.give_the_keyboard run field; comes caret)
      | At_place _ -> false in
    run.missing := Option.bind caret (fun caret -> if has_it caret then None else Some caret);
    match caret, !(run.missing) with
    | Some { Aim_of.goal = In_field field; before = _ }, None -> run.pressed := Some field; done_
    | Some { goal = In_field _ | At_place _; before = _ }, Some _ when Option.is_some (Aim_of.focused run) ->
      { done_ with Aim.said = done_.said ^ ", and the caret is not there" }
    | Some { goal = In_field _ | At_place _; before = _ }, (Some _ | None) | None, (Some _ | None) -> done_

  let is_pressed_by_its_app ~front element press =
    is_for_the_app press ~front && Result.fold (Mac.actions element) ~ok:(List.mem "AXPress") ~error:(Fun.const false)

  (* The mouse does it where the app offers no such thing. *)
  let click_item (run : Aim_of.t) number how =
    let* item = Aim_of.usable run number in
    let called = Words.called ~number item.told in
    let caret = caret_for run how (in_field item.element) in
    let by_mouse () =
      let* spot = Aim_of.at_item run item in
      let+ doubt = press run spot how in
      (* Something in it can have taken the press, or what it is in where the app says no more than that. *)
      let took = match spot.under with
        | Some under when not (Mac.same under.element item.element || under.told = item.told) -> on_what spot
        | Some _ | None -> "" in
      let said = Printf.sprintf "%s %s%s" (clicked how) called took in
      with_the_caret run caret ~is_by_mouse:true { (Aim_of.done_at run spot said) with Aim.doubt } in
    let by_its_app () =
      let* window = Aim_of.current run in
      let doubt = Aim_of.attend run (Aim_of.own_window item.element ~otherwise:window) in
      let pressed doubt =
        let done_ = { Aim.said = "pressed " ^ called; doubt; outcome = Aim_of.landing run item } in
        Ok (with_the_caret run caret ~is_by_mouse:false done_) in
      match Mac.perform item.element "AXPress" with
      | Ok () -> pressed doubt
      | Error No_answer -> pressed (Some Doubt.Unanswered)
      | Error Gone -> Error (called ^ ": it is no longer there")
      | Error Not_offered -> by_mouse ()
      | Error (Code code) ->
        Error (Printf.sprintf "%s: the app answered with error %d, and may have done it all the same" called code) in
    if is_for_the_app how ~front:run.front then by_its_app () else by_mouse ()

  let click run on how = match on with
    | Steps.Element number -> click_item run number how
    | At at ->
      let* spot = Aim_of.at_coordinates run at in
      let goal = match Option.bind spot.there in_field with
        | None when spot.may_be_a_field -> Some (Aim_of.At_place spot.on_screen)
        | (Some _ | None) as goal -> goal in
      let caret = caret_for run how goal in
      let+ doubt = press run spot how in
      let said = Printf.sprintf "%s at %s%s" (clicked how) (Words.at at) (on_what spot) in
      with_the_caret run caret ~is_by_mouse:true { (Aim_of.done_at run spot said) with Aim.doubt }

  let drag (run : Aim_of.t) from to_ held =
    let* start, finish = Aim_of.both run from to_ in
    let* () = Aim_of.known run start in
    let* () = Aim_of.known run finish in
    let doubt = attend run start in
    let* () = Aim_of.reachable run finish in
    let* () = come_to run start held in
    let along share =
      let between from to_ = from +. (share *. (to_ -. from)) in
      { start with on_screen = { x = between start.on_screen.x finish.on_screen.x;
                                 y = between start.on_screen.y finish.on_screen.y } } in
    let rec go move =
      if move > moves then Ok ()
      else
        let* () = mouse run (along (Float.of_int move /. Float.of_int moves)) (Drag Left) ~clicks:1 held in
        run.clock.sleep between_moves;
        go (move + 1) in
    let+ () = Ending.movement run.ending (fun () ->
        let* () = mouse run start (Down Left) ~clicks:1 held in
        run.clock.sleep Aim.moment;
        let moved = go 1 in
        run.clock.sleep Aim.moment;
        (* The button comes up again, whatever became of the way. *)
        let* () = mouse run (along 1.) (Up Left) ~clicks:1 held in
        moved) in
    let said = Printf.sprintf "dragged from %s to %s" (place_said from) (place_said to_) in
    { (Aim_of.done_at run finish said) with Aim.doubt }

  let hover (run : Aim_of.t) over =
    if not run.front then Error no_rest_in_the_back
    else
      let* spot = Aim_of.spot run over in
      let+ () = come_to run spot [] in
      Aim_of.done_at run spot (Printf.sprintf "moved the pointer to %s%s" (place_said over) (on_what spot))

  (* A blank part of a page looks the same a point further on, and the texts around it are somewhere else. *)
  let is_seen_to_move (run : Aim_of.t) eye (window : window) text what =
    let signs = List.filter_map Fun.id [ Option.bind text Tree_of.goes_by_a_point; Eye_of.changes eye window ] in
    if List.is_empty signs then Ok false
    else
      let+ () = what () in
      Aim_of.until run ~most:longest_for_a_point (fun () -> List.exists (fun shows -> shows ()) signs)

  (* A page at rest keeps what a wheel does for when it shows again, and other steps have gone by what they saw by then.
     So a page that may be at rest gets one point first, and that point back when nothing comes of it. *)
  let scroll (run : Aim_of.t) eye over ~right ~down =
    if right = 0 && down = 0 then Error "it needs right or down"
    else
      let* window = Aim_of.current run in
      let* spot = Aim_of.spot run over in
      (* A wheel does no harm to what can lie over an element. *)
      let* () = match over with Steps.At _ -> Aim_of.known run spot | Element _ -> Ok () in
      let* () = come_to run spot [] in
      let { View.scale; frame = _ } = View.of_window run.limits window.frame in
      let points distance = Float.to_int (Float.round (Float.of_int distance /. scale)) in
      let turn ~right ~down () = Ending.movement run.ending (fun () ->
          taken (Mac.wheel (Aim_of.towards run spot.window) ~on_screen:spot.on_screen ~in_window:(in_window spot)
                   ~right ~down [])) in
      let right = points right and down = points down in
      let+ () =
        if not (Pages_of.may_rest run.pages spot.window) then turn ~right ~down ()
        else
          (* A sheet is in the picture of its window, and in another space macOS gives that one for the sheet itself. *)
          let shown = if spot.shown_in = run.window then window else spot.window in
          let moves = is_seen_to_move run eye shown (Option.bind spot.there Tree_of.text_near) in
          let first_right = one_point right and first_down = one_point down in
          let* goes_on = moves (turn ~right:first_right ~down:first_down) in
          if goes_on then turn ~right:(right - first_right) ~down:(down - first_down) ()
          else
            (* It can have been at its end, or its app was still telling where the last wheel had brought it. *)
            let* goes_back = moves (turn ~right:(-first_right) ~down:(-first_down)) in
            if goes_back then turn ~right ~down () else Error (nothing_scrolls run) in
      Aim_of.done_at run spot (Printf.sprintf "scrolled %s%s" (place_said over) (on_what spot))

  (* -- Menus. -- *)

  let choose (entry : Mac.element Menus.entry) path ~doubt =
    let chose doubt =
      Ok { Aim.said = "chose " ^ String.concat " > " (List.map Words.name path); doubt; outcome = None } in
    match Mac.perform entry.element "AXPress" with
    | Ok () -> chose doubt
    | Error No_answer -> chose (Some Doubt.Unanswered)
    | Error (Gone | Not_offered | Code _) -> Error (Words.name entry.title ^ ": the app did not take it")

  (* What an item can do depends on what has the keyboard and what is selected there. An app finds that out as a menu
     opens, or as Command goes down for a shortcut. *)
  let look_into_the_menu_bar (run : Aim_of.t) (window : window) =
    let command ~pressed held =
      Mac.key (In_the_back { pid = run.pid; window = window.number }) ~code:Keys.command ~text:"" ~pressed held in
    let sent = Ending.movement run.ending (fun () ->
        let down = command ~pressed:true [ Command ] in
        command ~pressed:false [] && down) in
    if not sent then Error "could not ask the app to refresh its menu"
    else (run.clock.sleep Aim.moment; Ok ())

  let prepare_menu_bar (run : Aim_of.t) =
    let* window = Aim_of.current run in
    let* bar = Menus_of.bar (Aim_of.app run) in
    let window = Aim_of.takes_keys run window in
    let doubt = Aim_of.attend run window in
    let* () = look_into_the_menu_bar run window in
    Ok (bar, doubt)

  (* The named item may become enabled a moment after Command goes down. *)
  let of_the_menu_bar run path =
    let* bar, doubt = prepare_menu_bar run in
    let find () = Menus_of.find bar ~above:"the menu bar" path in
    let look () = Result.to_option (find ()) in
    let* entry = match Clock.find run.clock ~every:Aim.moment ~most:longest_for_an_item look with
      | Some found -> Ok found
      | None -> find () in
    let* () = run.in_time () in
    choose entry path ~doubt

  (* A page at rest may ignore an injected shortcut. Only a complete
     reading with no matching item permits the unconfirmed key path. *)
  let by_shortcut run key =
    let resolve () =
      let* bar, doubt = prepare_menu_bar run in
      let wait_until = Aim_of.until run ~most:longest_for_an_item in
      let* item =
        Menus_of.with_shortcut ~wait_until bar key
        |> Result.map_error (fun why -> why ^ ": set front to true to send the key in the foreground") in
      let* () = run.in_time () in
      Ok (Option.map (fun (path, entry) -> choose entry path ~doubt) item) in
    match resolve () with Ok chosen -> chosen | Error why -> Some (Error why)

  let close menu = Aim_of.try_to menu "AXCancel"

  let open_menu run (item : Mac.element Tree.item) =
    let* attached = Menus_of.menu_of item.element in
    match attached with
    | Some menu -> Ok (menu, None)
    | None ->
      (* One that is open already belongs to something else, and would take the press. *)
      let* before = Menus_of.menu_of (Aim_of.app run) in
      Option.iter close before;
      let* window = Aim_of.current run in
      let doubt = Aim_of.attend run (Aim_of.own_window item.element ~otherwise:window) in
      let action = if List.mem item.role pressed_for_a_menu then "AXPress" else "AXShowMenu" in
      let* () = match Mac.perform item.element action with
        | Ok () | Error No_answer -> Ok ()
        | Error (Gone | Not_offered | Code _) ->
          let* spot = Aim_of.at_item run item in
          let+ (_ : Doubt.t option) = press run spot { button = Right; count = 1; held = [] } in
          () in
      let new_menu () =
        let+ from_app = Menus_of.menu_of (Aim_of.app run) in
        Option.bind from_app (fun menu ->
            if Option.fold before ~none:false ~some:(Mac.same menu) then None else Some menu) in
      let opened () =
        let* attached = Menus_of.menu_of item.element in
        match attached with Some _ -> Ok attached | None -> new_menu () in
      let seen = ref (Ok None) in
      let has_opened () =
        seen := opened ();
        match !seen with Ok (Some _) -> true | Ok None | Error _ -> false in
      let (_ : bool) = Aim_of.until run ~most:longest_for_a_menu has_opened in
      match !seen with
      | Ok (Some menu) -> Ok (menu, doubt)
      | Ok None -> Error "it was pressed for its menu, and none has opened"
      | Error why ->
          (* The control may now be unreadable even though the app
             reports the new menu. Never cancel a pre-existing menu. *)
          (match new_menu () with Ok (Some menu) -> close menu | Ok None | Error _ -> ());
          Error why

  let menu run path = function
    | None -> of_the_menu_bar run path
    | Some number ->
      let* item = Aim_of.usable run number in
      let* menu, doubt = open_menu run item in
      let chosen =
        let* entry = Menus_of.find menu ~above:("the menu of " ^ Words.called ~number item.told) path in
        choose entry path ~doubt in
      if Result.is_error chosen then close menu;
      chosen
end
