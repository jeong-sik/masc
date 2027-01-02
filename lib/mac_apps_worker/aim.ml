open Mac_apps.Mac_port
open Result.Syntax

type landing = { window : int; at : point; on : Tree.told option }
type outcome = Landed of landing | Goes_on_in of window | Part_opened | Rests_after of float
type done_ = { said : string; doubt : Doubt.t option; outcome : outcome option }

let moment = 0.03

(* macOS lets it go by while a window comes out of the Dock, so an app that is not in front by then is asked for again. *)
let longest_way_to_the_front = 1.
let most_requests = 3

let longest_slide = 2.

let longest_to_hear = 0.5
let longest_to_come_on = 1.
let longest_scrolling = 1.

(* An app that has just come to the front lies behind the others for a moment more, and a notice goes away. *)
let longest_uncovering = 1.

(* Chromium says what is at a place by what it knew, and finds out for the next time that it is asked. Now and then a
   page that shows takes twice as long for that. *)
let to_find_out = 0.1
let longest_to_find_out = 0.5

let not_told number =
  Printf.sprintf "no list has given you an element %d of this app: look at the window first" number

module Make (Mac : S) = struct
  module Tree_of = Tree.Make (Mac)
  module Desk_of = Desk.Make (Mac)
  module Windows_of = Windows.Make (Mac)
  module Active_of = Active.Make (Mac)
  module Pages_of = Pages.Make (Mac)

  type goal = In_field of Mac.element | At_place of point
  type caret = { goal : goal; before : Mac.element option }

  type t = {
    desk : Desk_of.t;
    limits : View.limits;
    clock : Clock.t;
    ending : Ending.t;
    active : Active.t;
    pages : Pages.t;
    front : bool;
    unchanged : int list;
    pid : int;
    window : int;
    touched : (int, unit) Hashtbl.t;
    missing : caret option ref;
    pressed : Mac.element option ref;
    in_time : unit -> (unit, string) result;
  }

  let app run = Mac.app run.pid
  let current run =
    match Windows_of.find run.window with
    | Some window when window.pid = run.pid -> Ok window
    | None | Some _ -> Error (Windows.closed run.window)
  let until run ~most holds = Clock.until run.clock ~every:moment ~most holds
  let try_to_write element name value = ignore (Mac.write element name value : (unit, trouble) result)
  let try_to element action = ignore (Mac.perform element action : (unit, trouble) result)

  (* -- Pages. -- *)

  let shows_there run place_in ~most holds =
    let wake = lazy (match current run with
        | Ok window when Pages_of.has_some run.pages run.pid ->
          let wake = Pages_of.wake window and at = place_in window in
          fun () -> wake at
        | Ok _ | Error _ -> ignore) in
    until run ~most (fun () -> holds () || (Lazy.force wake (); false))

  let shows run element = shows_there run (fun window -> Pages_of.place_of window element)

  let shows_caret run { goal; before = _ } = match goal with
    | In_field field -> shows run field
    | At_place at -> shows_there run (Fun.const at)

  (* -- The front. -- *)

  let is_in_front run () = Mac.app_in_front () = Some run.pid

  (* An app that is told so while it is in front holds that place for the next one that opens. *)
  let call_to_the_front pid =
    if Mac.app_in_front () = Some pid then Ok () else Mac.write (Mac.app pid) "AXFrontmost" (Flag true)

  let bring_to_front ?itself run =
    (* The worker waits for no app when it ends. *)
    let until run ~most holds = until run ~most (fun () -> holds () || Ending.is_over run.ending) in
    let listed () = List.assoc_opt run.window (Result.value (Windows_of.elements ~pid:run.pid) ~default:[]) in
    let window = if Option.is_some itself then itself else listed () in
    let in_the_dock = Option.bind window (fun window ->
        match Value.only Value.flag (Mac.read window [ "AXMinimized" ]) with
        | Some true -> Some window
        | Some false | None -> None) in
    (* One that takes itself for the app in front has no reason to go there. *)
    let hears () = not (Active_of.says_so run.pid) in
    let (_ : bool) = Active_of.leave run.active run.pid && until run ~most:longest_to_hear hears in
    Option.iter (fun window -> try_to_write window "AXMinimized" (Flag false)) in_the_dock;
    let rec comes left =
      ignore (call_to_the_front run.pid : (unit, trouble) result);
      Option.iter (fun window -> try_to window "AXRaise"; try_to_write window "AXMain" (Flag true)) window;
      until run ~most:longest_way_to_the_front (is_in_front run) || (left > 1 && comes (left - 1)) in
    (* Both Spaces can have on-screen windows during a transition. Completion
       requires the intended window in the visible Space, even at the deadline. *)
    let arrived () =
      if not (is_in_front run ()) then Some (Error "the app is no longer in front")
      else
        match current run with
        | Error why -> Some (Error why)
        | Ok window when Windows_of.has_arrived window -> Some (Ok ())
        | Ok _ when Ending.is_over run.ending -> Some (Error "the worker has ended")
        | Ok _ -> None in
    let is_there =
      if not (comes most_requests) then
        Error ("macOS did not bring the app to the front"
               ^ if Mac.hides_what_is_typed () then
                 ". It brings none there while the one in front waits for a password, or is a terminal with Secure \
                  Keyboard Entry on"
               else "")
      else
        match Clock.find run.clock ~every:moment ~most:longest_slide arrived with
        | Some result -> result
        | None -> Error "macOS brought the app to the front, and not this window: it stays in another space" in
    if Result.is_error is_there then
      Option.iter (fun window -> try_to_write window "AXMinimized" (Flag true)) in_the_dock;
    is_there

  let still_in_front run =
    if not run.front || is_in_front run () then Ok ()
    else Error "the app is no longer in front: another one has come up"

  (* -- The keyboard. -- *)

  let attend run window =
    let whole = Option.value (Windows_of.find run.window) ~default:window in
    if Active_of.go_to run.active run.clock run.ending ~part_of:whole window || run.front then None
    else Some Doubt.Unheard_in_the_back

  let says_that_it_has_it element = Value.only Value.flag (Mac.read element [ "AXFocused" ]) = Some true

  (* Safari names nothing while its window is in another space, and its field says it all the same. *)
  let focused run = match Tree_of.focused run.pid, !(run.pressed) with
    | (Some _ as now), _ -> now
    | None, Some field when Tree_of.belongs field ~window:run.window && says_that_it_has_it field -> Some field
    | None, (Some _ | None) -> None

  (* In the back Safari says what has it a moment after the field does, and while a list has one of its items marked, it
     names that one. The field says all the time that it has it, and its page only as long as keys go there. *)
  let has_the_keyboard run element = match focused run with
    | Some now ->
      Tree_of.is_in now element
      || (says_that_it_has_it element
          && Option.fold (Tree_of.page_around element) ~none:false ~some:says_that_it_has_it)
    | None -> says_that_it_has_it element

  let is_in_the_text_with_the_keyboard run element =
    Option.fold (focused run) ~none:false ~some:(Tree_of.is_a_part_of element)

  (* WebKit has the app come to the front when AXFocused goes to something in a page that is without the keyboard, or in
     a frame of it that is:
     https://github.com/WebKit/WebKit/blob/safari-7626-branch/Source/WebCore/accessibility/AccessibilityObject.cpp
     The view around the page is the app's own, and takes the keyboard where the app is. In there it goes to a field
     with what the field has selected:
     https://github.com/WebKit/WebKit/blob/safari-7626-branch/Source/WebCore/accessibility/AccessibilityRenderObject.cpp
     A rich text in another frame gets it only from a press. Only a field tells of what is selected, and nothing else
     there gets a text. Below a sheet no page gets the keyboard, nor a press. A field that has the caret says so all the
     same, and takes a value. *)
  let give_the_keyboard ?(press = Fun.const false) run element =
    let take_it () = try_to_write element "AXFocused" (Flag true) in
    let in_its_page view page =
      let page_has_it () = says_that_it_has_it page in
      let comes () = until run ~most:longest_to_hear page_has_it in
      let with_what_is_selected (from, length) =
        try_to_write view "AXFocused" (Flag true);
        try_to_write element "AXSelectedTextRange" (Span (from, length));
        if not (Tree_of.is_below_a_sheet ~pid:run.pid element) then begin
          if not (comes ()) && press () then ignore (comes () : bool);
          if not (page_has_it () && says_that_it_has_it element) then take_it ()
        end in
      if page_has_it () then take_it ()
      else match Mac.read element [ "AXSelectedTextRange" ] with
        | Ok _ as told ->
          (* The cell of a table in a text says how far away the caret is when that is somewhere else in there. *)
          let to_select range = if Pages_of.is_in_a_text_of_webkit element then 0, 0 else range in
          Option.iter (fun range -> with_what_is_selected (to_select range)) (Value.only Value.span told)
        | Error _ -> take_it () in
    match if run.front then None else Pages_of.view_around element with
    | Some view -> Option.iter (in_its_page view) (Tree_of.page_around element)
    | None -> take_it ()

  let has_moved run { goal = _; before } = match before, focused run with
    | _, None -> false
    | None, Some _ -> true
    | Some before, Some now -> not (Mac.same before now)

  let is_missing run ({ goal; before = _ } as caret) =
    let is_there () = match goal with
      | In_field field -> has_the_keyboard run field || Result.is_error (Mac.read field [ "AXRole" ])
      | At_place at -> Option.fold (focused run) ~none:false ~some:(fun now -> Tree_of.is_at now at) in
    not (has_moved run caret || is_there ())

  let own_window element ~otherwise =
    Option.value (Option.bind (Mac.window_of element) Windows_of.find) ~default:otherwise

  let takes_keys run window = match focused run with
    | Some element when Tree_of.belongs element ~window:run.window -> own_window element ~otherwise:window
    | Some _ | None -> window

  (* -- Elements. -- *)

  let is_unchanged desk number =
    Option.fold (Desk_of.told desk number) ~none:false ~some:(fun (element, told) ->
        Result.fold (Tree_of.alone element) ~error:(Fun.const false) ~ok:(Tree.holds_the_same told))

  let item run number =
    match Desk_of.find run.desk ~pid:run.pid number with
    | None -> Error (not_told number)
    | Some (element, told) ->
      let* item =
        Result.map_error (fun why -> Printf.sprintf "%s: %s" (Words.called ~number told) why) (Tree_of.alone element) in
      let row = if told.row = "" then "" else Tree_of.row_of element in
      let item = { item with told = { item.told with row } } in
      let is_it =
        Tree.is_the_same told item && (Tree.holds_the_same told item || List.mem number run.unchanged) in
      if not (is_it || Hashtbl.mem run.touched number) then
        Error (Printf.sprintf "%s is %s by now: look at the window again" (Words.known ~number told)
                 (Words.known item.told))
      else begin
        Hashtbl.replace run.touched number ();
        Ok item
      end

  (* In front a window shows, unless the screen itself does not. macOS can take it for hidden there all the same. *)
  let until_it_shows run why =
    match Windows_of.state_of_the_screen () with
    | Some state -> why ^ ": " ^ state
    | None -> if run.front then why else why ^ ": set front to true"

  (* Single-attribute reads can succeed where a bulk read omitted the value.
     Only the target of an action needs the second call. A missing answer
     also cannot end a wait for a disabled button as if it had come on. *)
  let check_enabled ?number ?(waiting = false) (item : Mac.element Tree.item) =
    if not (List.mem Tree.Enablement_unknown item.told.marks) then Ok item
    else
      let refused why = Error (Words.called ?number item.told ^ ": " ^ why) in
      match Mac.read item.element [ "AXEnabled" ] with
      | Ok [ value ] ->
          (match value with
           | Flag enabled ->
               let marks = List.filter (fun mark -> mark <> Tree.Enablement_unknown) item.told.marks in
               let marks = if enabled then marks else Tree.Disabled :: marks in
               Ok { item with told = { item.told with marks } }
           | Nothing when waiting ->
               refused "the disabled control stopped reporting its state. Look again before retrying"
           | Nothing ->
               (* AXEnabled is absent on some views. They can still take
                  a click or show a menu, even if they take no text.
                  Leave the mark unknown. Writing has its own checks. *)
               Ok item
           | Text _ | Number _ | Unread | Element _ | Many _ | Place _ | Extent _ | Span _ ->
               refused "the app gave no Boolean for AXEnabled. Look at the window again")
      | Ok _ -> refused "the app gave an incomplete answer. Look again"
      | Error No_answer -> refused "the app did not answer. Wait for it and try again"
      | Error Gone -> refused "the control is gone. Look at the window again"
      | Error (Not_offered | Code _) -> refused "the state could not be read. Look at the window again"

  let control ~waiting run number =
    let* current = item run number in
    check_enabled ~number ~waiting current

  let is_off = function
    | Ok (item : Mac.element Tree.item) -> List.mem Tree.Disabled item.told.marks
    | Error _ -> false

  (* A button can come on with what the step before has done, and its app says so a moment later. In another space some
     are off until the app takes itself for the one in front, as in the tool bar of Safari, and some as long as their
     window does not show, as in a panel for saving. *)
  let usable run number =
    let was_disabled =
      Option.fold (Desk_of.told run.desk number) ~none:false
        ~some:(fun (_, (told : Tree.told)) -> List.mem Tree.Disabled told.marks) in
    let last = ref (control ~waiting:was_disabled run number) in
    let comes_on () = last := control ~waiting:true run number; not (is_off !last) in
    let* first = !last in
    if not (is_off !last) then !last
    else
      let* window = current run in
      let window = own_window first.element ~otherwise:window in
      if not run.front then ignore (attend run window : Doubt.t option);
      if shows run first.element ~most:longest_to_come_on comes_on then !last
      else
        let is_off = Words.called ~number first.told ^ " is disabled" in
        Error (if run.front || window.on_screen then is_off
               else until_it_shows run (is_off ^ ", and can be so only while its window does not show"))

  (* A sheet is in the picture of its window. A palette has a picture of its own. *)
  let shown_in run element =
    if Tree_of.belongs element ~window:run.window then run.window
    else Option.value (Mac.window_of element) ~default:run.window

  (* -- Places. -- *)

  type unread = { why : string; takes_it : bool }

  type spot = {
    window : window;
    shown_in : int;
    on_screen : point;
    there : Mac.element option;
    under : Mac.element Tree.item option;
    unread : unread option;
    may_be_a_field : bool;
  }

  let is_in_another (window : window) element =
    Option.fold (Mac.window_of element) ~none:false ~some:(fun it -> it <> window.number)

  let what_is_there run ~window on_screen =
    let ask () = Mac.under (app run) on_screen in
    if Pages_of.has_some run.pages run.pid then begin
      let (_ : (Mac.element, trouble) result) = ask () in
      run.clock.sleep to_find_out
    end;
    match ask () with
    | Ok element when Tree_of.belongs element ~window -> Some element
    | Ok _ | Error _ -> None

  (* macOS asks an app only about its windows that show. In another one the elements say where they are, here from the
     back to the front, and of two in one place nobody says which lies over the other. With them goes why there can be
     more. *)
  let all_that_is_there run ~every ~shown_in on_screen =
    let read =
      let* window = Option.to_result (Windows_of.find shown_in) ~none:(Windows.has_closed shown_in) in
      let* listed = Result.map_error (Fun.const Tree.no_answer) (Windows_of.elements ~pid:run.pid) in
      let* element =
        Option.to_result (List.assoc_opt shown_in listed) ~none:"macOS does not tell what is in its window there" in
      Tree_of.in_window ~every window element in
    let is_there (item : Mac.element Tree.item) =
      Option.fold item.place ~none:false ~some:(fun place -> Tree.holds place on_screen) in
    match read with
    | Error why -> [], Some why
    | Ok (seen : Mac.element Tree.seen) ->
      List.filter is_there (Tree.from_the_back seen.items), Option.map Tree.why_cut_short seen.cut

  (* What hangs on a window is one of its own, and macOS says where that is, whatever the app says. *)
  let something_hangs_there (run : t) ~besides:(window : window) on_screen =
    List.exists (fun (part : window) ->
        not (part.on_screen || part.number = run.window || part.number = window.number)
        && Tree.holds part.frame on_screen) (Windows_of.of_app run.pid).parts

  (* What can get a press in this window that is meant for the element. *)
  let beside window all element =
    List.find_map (fun (other : Mac.element Tree.item) ->
        if is_in_another window other.element then None else Tree_of.in_the_way_of element other.element) all

  let at_coordinates run at =
    let* (window : window) = current run in
    let view = View.of_window run.limits window.frame in
    let wide, high = View.size view in
    let* () = match Desk_of.size run.desk ~window:run.window with
      | Some (was_wide, was_high) when was_wide <> wide || was_high <> high ->
        Error (Printf.sprintf
                 "the window was %dx%d when you last saw all of it and is %dx%d now, so %s is another place: look at it \
                  again" was_wide was_high wide high (Words.at at))
      | Some _ | None -> Ok () in
    if not (View.holds view at) then
      Error (Printf.sprintf "%s is not in the window, which is %dx%d" (Words.at at) wide high)
    else
      let on_screen = View.on_screen view (View.in_window view at) in
      let window, there, unread, may_be_a_field =
        if window.on_screen then
          let there = what_is_there run ~window:run.window on_screen in
          Option.fold there ~none:window ~some:(own_window ~otherwise:window), there, None, false
        else
          let all, unread = all_that_is_there run ~every:false ~shown_in:run.window on_screen in
          let window, there = match List.rev all with
            | [] -> window, None
            | last :: _ ->
              let window = own_window last.element ~otherwise:window in
              window, if Option.is_none (beside window all last.element) then Some last.element else None in
          (* Whatever is at this place in that window is meant. *)
          let what_else why = { why; takes_it = something_hangs_there run ~besides:window on_screen } in
          let is_a_field (item : Mac.element Tree.item) = Option.is_some (Tree_of.field_at item.element) in
          let may_be_a_field = Option.is_some unread || (Option.is_none there && List.exists is_a_field all) in
          window, there, Option.map what_else unread, may_be_a_field in
      Ok { window; shown_in = run.window; on_screen; there; under = Option.bind there Tree_of.named; unread;
           may_be_a_field }

  let out_of_view (item : Mac.element Tree.item) =
    Words.called item.told ^ " is scrolled out of view: scroll until it shows"

  (* A page slides there, so it has come to rest when it is twice in the same place. *)
  let scroll_into_view run (item : Mac.element Tree.item) =
    try_to item.element "AXScrollToVisible";
    let was = ref None and found = ref (Error (out_of_view item)) in
    let has_come_to_rest () = match Tree_of.alone item.element with
      | Error _ as gone -> found := gone; true
      | Ok now when Option.is_some now.place && now.place = !was -> found := Ok now; true
      | Ok now -> was := now.place; false in
    let (_ : bool) = shows run item.element ~most:longest_scrolling has_come_to_rest in
    !found

  let into_view run (item : Mac.element Tree.item) =
    let* moved = scroll_into_view run item in
    let row = if item.told.row = "" then "" else Tree_of.row_of moved.element in
    let* now = check_enabled { moved with told = { moved.told with row } } in
    if not (Tree.is_the_same item.told now && Tree.holds_the_same item.told now) then
      Error (Words.known item.told ^ " changed while scrolling: look at the window again")
    else if List.mem Tree.Disabled now.told.marks then
      Error (Words.called now.told ^ " is disabled")
    else Ok now

  let out_of_reach (item : Mac.element Tree.item) (over : Mac.element Tree.item) =
    Printf.sprintf "%s lies over the middle of %s: move it away, or give x and y of a part that shows"
      (Words.called over.told) (Words.called item.told)

  let at_one_place run (item : Mac.element Tree.item) (other : Mac.element Tree.item) =
    until_it_shows run
      (Printf.sprintf "%s and %s are at the same place, and nothing says which of them is on top while their window \
                       does not show" (Words.called item.told) (Words.called other.told))

  (* The Keeper knows of something in this window that is there, too. *)
  let has_company run ~window element on_screen =
    List.exists (fun number -> match Desk_of.told run.desk number with
        | Some (other, _) -> Tree_of.is_at other on_screen && Option.is_some (Tree_of.in_the_way_of element other)
        | None -> false) (Desk_of.list run.desk ~window)

  (* What lies over an element would get the press that is meant for it. A page can still be on its way when it has
     scrolled, and its app says a moment later where things are. *)
  let where_it_is run ~is_pressed (item : Mac.element Tree.item) =
    let* window = current run in
    let window = own_window item.element ~otherwise:window and shown_in = shown_in run item.element in
    let why = ref (fun () -> out_of_view item) in
    let look () = match Tree_of.alone item.element with
      | Error gone -> why := (fun () -> Printf.sprintf "%s: %s" (Words.called item.told) gone); None
      | Ok { place = None; _ } -> why := (fun () -> out_of_view item); None
      | Ok { place = Some place; _ } ->
        let on_screen = Tree.middle place in
        let by_the_app () =
          let ask () =
            let there = match what_is_there run ~window:shown_in on_screen with
              (* In the back a press goes to this window, whatever other one lies over it. *)
              | Some element when not run.front && is_in_another window element -> None
              | there -> there in
            there, Option.bind there (Tree_of.in_the_way_of item.element) in
          let ask_again () = match ask () with _, None -> None | covered -> Some covered in
          let may_change () =
            Pages_of.has_some run.pages run.pid && has_company run ~window:shown_in item.element on_screen in
          let there, over = match ask () with
            | _, None as answer when may_change () ->
              Option.value ~default:answer (Clock.find run.clock ~every:moment ~most:longest_to_find_out ask_again)
            | answer -> answer in
          there, None, Option.map (fun over () -> out_of_reach item over) over in
        let by_all_that_is_there () =
          let all, unread = all_that_is_there run ~every:true ~shown_in on_screen in
          Some item.element, Option.map (fun why -> { why; takes_it = true }) unread,
          Option.map (fun other () -> at_one_place run item other) (beside window all item.element) in
        let there, unread, in_the_way =
          (* A page at rest goes on saying what it knew, on a busy Mac for more than half a minute. *)
          if window.on_screen && not (is_pressed && Pages_of.may_rest run.pages window) then by_the_app ()
          else match by_all_that_is_there () with
            (* Nothing that was read is in the way, and of the rest only the app can know. It tells of the uppermost
               window that it has there, and that can be another one. *)
            | (_, Some _, None) as not_all when window.on_screen ->
              (match by_the_app () with
               | None, _, _ -> not_all
               | (Some _, _, _) as all -> all)
            | known -> known in
        match in_the_way with
        | Some it ->
          why := it;
          (* It can have gone by now, and a page at rest says so when it is asked. *)
          Option.iter (fun shown -> Pages_of.catch_up run.pages run.clock shown []) (Windows_of.find shown_in);
          None
        | None ->
          Some { window; shown_in; on_screen; there; under = Option.bind there Tree_of.named; unread;
                 may_be_a_field = false } in
    match Clock.find run.clock ~every:moment ~most:longest_uncovering look with
    | Some spot -> Ok spot
    | None -> Error (!why ())

  let in_view scroll run (item : Mac.element Tree.item) =
    if Option.is_some item.place then Ok item else scroll run item

  let at_item run item = Result.bind (in_view into_view run item) (where_it_is run ~is_pressed:true)

  let spot run = function
    | Steps.Element number ->
      let* item = Result.bind (item run number) (in_view scroll_into_view run) in
      where_it_is run item ~is_pressed:false
    | At at -> at_coordinates run at

  let both run from to_ =
    let comes_into_view = function
      | Steps.Element number -> Result.map ignore (Result.bind (item run number) (in_view scroll_into_view run))
      | At _ -> Ok () in
    let as_it_is = function
      | Steps.Element number -> Result.bind (item run number) (where_it_is run ~is_pressed:true)
      | At at -> at_coordinates run at in
    (* To bring one of them into view can move the other. *)
    let* () = comes_into_view from in
    let* () = comes_into_view to_ in
    let* start = as_it_is from in
    let+ finish = as_it_is to_ in
    start, finish

  let covered run { shown_in; on_screen; _ } =
    let windows = Mac.windows ~on_screen_only:true in
    let taker = match Mac.taker on_screen with
      | Some _ as pid -> pid
      (* The app that covers the place may not answer. *)
      | None ->
        Option.map (fun (window : window) -> window.pid)
          (List.find_opt (fun (window : window) -> Tree.holds window.frame on_screen) windows) in
    match taker with
    | Some pid when pid <> run.pid ->
      let owner = List.find_opt (fun (window : window) -> window.pid = pid) windows in
      Some (Option.fold owner ~none:"another app" ~some:(fun (window : window) -> Words.name window.app)
            ^ " covers this place")
    | Some _ | None ->
      match Mac.under (app run) on_screen with
      | Ok element when not (Tree_of.belongs element ~window:shown_in) ->
        Some "another window of this app covers this place"
      (* Not every app says what it has at a place. *)
      | Ok _ | Error _ -> None

  let reachable run spot =
    if not run.front then Ok ()
    else
      let* () = still_in_front run in
      let why = ref None in
      let is_clear () = why := covered run spot; Option.is_none !why in
      let (_ : bool) = until run ~most:longest_uncovering is_clear in
      Option.fold !why ~none:(Ok ()) ~some:Result.error

  let known run { unread; _ } = match unread with
    | Some { why; takes_it = true } ->
      Error (until_it_shows run
               (Printf.sprintf "nothing says what else is at this place while its window does not show (%s)" why))
    | Some { why = _; takes_it = false } | None -> Ok ()

  let towards run (window : window) =
    if run.front then In_front else In_the_back { pid = run.pid; window = window.number }

  (* -- What became of it. -- *)

  let landing_in run number on_screen on =
    Option.map (fun (window : window) ->
        let { View.scale; frame } = View.of_window run.limits window.frame in
        Landed { window = number; on;
                 at = { x = (on_screen.x -. frame.left) *. scale; y = (on_screen.y -. frame.top) *. scale } })
      (Windows_of.find number)

  let landing run (item : Mac.element Tree.item) =
    Option.bind item.place (fun place ->
        landing_in run (shown_in run item.element) (Tree.middle place) (Some item.told))

  let done_at run { shown_in; on_screen; under; _ } said =
    { said; doubt = None;
      outcome = landing_in run shown_in on_screen (Option.map (fun (item : Mac.element Tree.item) -> item.told) under) }
end
