open Mac_apps.Mac_port

(* The Dock is at 20 and the menu bar at 24. Panels of an app are below. *)
let highest_layer = 19

(* An app keeps windows that nobody can see, some of one point. *)
let smallest = 40.
let is_big_enough (window : window) = window.frame.wide >= smallest && window.frame.high >= smallest

let is_for_somebody (window : window) =
  window.layer >= 0 && window.layer <= highest_layer && is_big_enough window

let worth_naming window = is_for_somebody window && (window.on_screen || window.title <> "")

let has_closed number = Printf.sprintf "window %d has closed, or another tab has come before it" number
let closed number = has_closed number ^ ": a waitForWindow step with a title goes on in another one"

(* In points, on a display that has two of them for each. *)
let a_pixel = 0.5

(* What of a frame does not lie under another one: above it, below it, and on both sides. *)
let beside (over : frame) (it : frame) = match Tree.cut over it with
  | None -> [ it ]
  | Some under ->
    let right = under.left +. under.wide and bottom = under.top +. under.high in
    List.filter (fun { wide; high; left = _; top = _ } -> wide >= a_pixel && high >= a_pixel)
      [ { it with high = under.top -. it.top }; { it with top = bottom; high = it.top +. it.high -. bottom };
        { under with left = it.left; wide = under.left -. it.left };
        { under with left = right; wide = it.left +. it.wide -. right } ]

type mine = { own : window list; parts : window list }

module Make (Mac : S) = struct
  module Tree_of = Tree.Make (Mac)

  (* Where an app does not tell of a window of its own, macOS lists what is in it, as with the offers that Safari has
     below its address. For the app that lies in another window. So does a sheet, and the app names it in place of its
     window while the sheet has the keyboard. *)
  let numbered elements =
    let is_a_window element = Option.fold (Tree_of.window_itself element) ~none:true ~some:(Mac.same element) in
    let with_number element = Option.map (fun number -> number, element) (Mac.window_of element) in
    List.filter_map with_number (List.filter is_a_window elements)

  (* macOS lists those of the space that shows, and names the ones in use wherever they are. An app that fills the screen
     has a space of its own. *)
  let elements ~pid = match Mac.read (Mac.app pid) [ "AXWindows"; "AXMainWindow"; "AXFocusedWindow" ] with
    | Ok [ windows; main; focused ] ->
      let listed = numbered (Value.elements windows) in
      (* What shows and is not listed is a part of another window. *)
      let is_elsewhere (number, _) =
        Option.fold (Mac.numbered number) ~none:false ~some:(fun (window : window) -> not window.on_screen) in
      Ok (listed @ List.filter is_elsewhere (numbered (List.filter_map Value.element [ main; focused ])))
    | Ok _ -> Ok []
    | Error trouble -> Error trouble

  (* The numbers of those that the app lists, and of the one with the keyboard. *)
  let listed_and_in_use ~pid = match Mac.read (Mac.app pid) [ "AXWindows"; "AXFocusedWindow" ] with
    | Ok [ windows; focused ] ->
      Ok (List.map fst (numbered (Value.elements windows)), Option.bind (Value.element focused) Mac.window_of)
    | Ok _ -> Ok ([], None)
    | Error trouble -> Error trouble

  let is_among listed (window : window) = match listed with
    | Ok listed -> List.mem_assoc window.number listed
    | Error _ -> false

  (* Where macOS does not say, all of them count as open. *)
  let is_in_a_space (window : window) = Mac.spaces_of window.number <> Some []

  let is_open ~listed (window : window) =
    window.on_screen || is_in_a_space window || is_among (Lazy.force listed) window

  let find number = match Mac.numbered number with
    | Some window when is_open ~listed:(lazy (elements ~pid:window.pid)) window -> Some window
    | Some _ | None -> None

  let on_the_screen () =
    List.filter (fun (window : window) -> window.on_screen && worth_naming window) (Mac.windows ~on_screen_only:true)

  (* Those of another space come on the screen as soon as somebody goes there. *)
  let in_every_space () =
    let is_there (window : window) = window.on_screen || (worth_naming window && is_in_a_space window) in
    List.filter is_there (Mac.windows ~on_screen_only:false)

  let all_of pid =
    let is_there (window : window) =
      window.pid = pid && (window.on_screen || (is_for_somebody window && is_in_a_space window)) in
    List.filter is_there (Mac.windows ~on_screen_only:false)

  (* Not what comes and goes with the space, such as the bar over a window that fills the screen. *)
  let in_the_space_of (window : window) =
    let space = Mac.spaces_of window.number in
    let is_there (other : window) = is_for_somebody other && Mac.spaces_of other.number = space in
    List.filter is_there (all_of window.pid)

  (* On the way from one space to another the windows of both are on the screen. *)
  let has_arrived (window : window) =
    let is_shown = match Mac.spaces_of window.number, Mac.spaces_shown () with
      | Some (_ :: _ as its), (_ :: _ as shown) -> List.exists (fun space -> List.mem space shown) its
      | (Some _ | None), _ -> true in
    window.on_screen && is_shown

  let state_of_the_screen () = match Mac.screen () with
    | Locked -> Some "the screen is locked"
    | Asleep -> Some "the screen is asleep"
    | Awake -> None

  (* What an app has above the windows of documents is small, or lets see through it, as the Dock does. *)
  let is_out_of_sight (window : window) =
    let rec over = function
      | (other : window) :: more when other.number <> window.number ->
        if other.layer = 0 then other.frame :: over more else over more
      | _ :: _ | [] -> [] in
    let is_covered () =
      let on_the_displays = List.filter_map (fun display -> Tree.cut display window.frame) (Mac.displays ()) in
      let uncovered parts frame = List.concat_map (beside frame) parts in
      List.is_empty (List.fold_left uncovered on_the_displays (over (Mac.windows ~on_screen_only:true))) in
    Option.is_some (state_of_the_screen ()) || not window.on_screen || is_covered ()

  type all = { shown : window list; hidden : window list }

  let read () =
    let is_hidden (window : window) = not window.on_screen && is_for_somebody window in
    { shown = on_the_screen (); hidden = List.filter is_hidden (Mac.windows ~on_screen_only:false) }

  let apps { shown; hidden } =
    let first_of_its_app firsts (window : window) =
      if List.exists (fun (first : window) -> first.pid = window.pid) firsts then firsts else window :: firsts in
    List.rev (List.fold_left first_of_its_app [] (shown @ List.filter worth_naming hidden))

  (* macOS has a window for each of them, and the app has it in this one. *)
  let sheets_of (number, window) = match Mac.read window [ "AXChildren" ] with
    | Ok [ inside ] ->
      List.filter (fun other -> other <> number) (List.filter_map Mac.window_of (Value.elements inside))
    | Ok _ | Error _ -> []

  let of_app ?all pid =
    let { shown; hidden } = match all with Some all -> all | None -> read () in
    let mine = List.filter (fun (window : window) -> window.pid = pid) in
    let listed = lazy (elements ~pid) in
    (* A document comes before the panels around it. *)
    let documents, panels = List.partition (fun (window : window) -> window.layer = 0) (mine shown) in
    let shown = documents @ panels in
    let is_a_part window = match Lazy.force listed with
      | Ok _ as listed -> not (is_among listed window)
      | Error _ -> false in
    let parts, own = match shown with
      | [] | [ _ ] -> [], shown
      | _ :: _ :: _ -> List.partition is_a_part shown in
    (* An app that lists none of its windows has them all the same. *)
    let parts, own = if own = [] then [], parts else parts, own in
    (* Of another space it lists one alone. What has no name there is a popover, a sheet or the like, and a sheet can
       have one. *)
    let is_elsewhere (number, _) = not (List.exists (fun (window : window) -> window.number = number) shown) in
    let sheets = lazy (match Lazy.force listed with
        | Ok listed -> List.concat_map sheets_of (List.filter is_elsewhere listed)
        | Error _ -> []) in
    let is_a_part_there (window : window) =
      not (is_among (Lazy.force listed) window)
      && (window.title = "" || List.mem window.number (Lazy.force sheets)) in
    let parts_there, own_there = List.partition is_a_part_there (List.filter (is_open ~listed) (mine hidden)) in
    { own = own @ own_there; parts = parts @ parts_there }
end
