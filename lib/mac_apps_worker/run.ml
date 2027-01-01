open Mac_apps.Mac_port
open Result.Syntax

type record = { index : int; kind : string; doubt : Doubt.t option; outcome : Aim.outcome option }
type stop = { at : int; kind : string; why : string }
type answer = { parts : Part.t list; completed : record list; stop : stop option }

(* -- How long, in seconds. What a window has to rest counts from the last thing that moved in it. -- *)

(* After a step, for the app to draw what came of it. *)
let still_between = 0.2
let longest_between = 1.5

(* An element says itself whether it can be used. *)
let still_before_an_element = 0.1

(* Before the last look. A sheet or a menu takes some tenths to slide in. *)
let still_at_the_end = 0.4
let longest_at_the_end = 3.

let still_when_asked = 0.5
let between_readings = 0.3

(* For a window that is just opening, before one that was there already is taken for it. *)
let patience = 2.

(* An app that does not answer is not asked for one element after the other. *)
let longest_comparison = 1.

module Make (Mac : S) = struct
  module Windows_of = Windows.Make (Mac)
  module Apps_of = Apps.Make (Mac)
  module Looks_of = Looks.Make (Mac)
  module Session_of = Session.Make (Mac)
  module Aim_of = Aim.Make (Mac)
  module Hand_of = Hand.Make (Mac)
  module Typing_of = Typing.Make (Mac)
  module Desk_of = Desk.Make (Mac)
  module Eye_of = Eye.Make (Mac)
  module Pages_of = Pages.Make (Mac)

  type run = {
    shared : Looks.shared;
    eye : Eye_of.t;
    desk : Desk_of.t;
    front : bool;
    session : Session_of.t;
    elements : int list;  (* that the steps use *)
    mutable unchanged : int list;  (* of those, the ones that were still the same before the run did anything *)
    mutable before_the_step : (int * string) list;
        (* the windows of its app before the last step that did something, and their titles *)
    mutable brought_up : int option;  (* the window of an open step, as long as nothing is done or waited for in it *)
    mutable first_seen : (int * Eye.glimpse) option;
    mutable last_seen : (int * Eye.glimpse) option;
    mutable rest : (int * Eye.rest) option;  (* for as long as the run only looks *)
    mutable restless : (window * Eye.Squares.t) option;  (* what has not rested since a step was waited for *)
    mutable last_picture : Part.picture option;
    mutable acted : bool;
  }

  let now run = run.shared.clock.now ()
  let sleep run = run.shared.clock.sleep

  (* A long wait is as many short ones. *)
  let sleep_and_look run seconds =
    sleep run seconds;
    Session_of.look_again run.session
  let clock_of run = { run.shared.clock with Clock.sleep = sleep_and_look run }
  let wait_for run ~most look = Clock.find (clock_of run) ~every:between_readings ~most look
  let wait run seconds =
    let until = now run +. seconds in
    let rec go_on left =
      if left > 0. then begin
        sleep_and_look run (Float.min left between_readings);
        go_on (until -. now run)
      end in
    go_on seconds
  let window run = Session_of.window run.session

  (* Nobody may have looked at its app before. *)
  let work_in run (window : window) =
    let+ () = Session_of.work_in run.session window in
    Pages_of.ask run.shared.pages run.shared.clock window
  let is_new run = Session_of.is_new run.session

  let note_what_is_open run pid =
    run.before_the_step <- List.map (fun (window : window) -> window.number, window.title) (Windows_of.all_of pid)

  let of_window (window : window) (number, it) = if number = window.number then Some it else None

  (* The same squares are other parts of a window that has another size. *)
  let of_its_size (window : window) ((of_ : window), squares) =
    let { wide; high; left = _; top = _ } = window.frame in
    if of_.number = window.number && of_.frame.wide = wide && of_.frame.high = high then Some squares else None

  (* [every]: so long between two looks at who has come or left. There are many glimpses in the usual time. *)
  let watch ?besides ?(every = between_readings) run ~still ~most = match window run with
    | Error why -> Eye.Unseen why
    | Ok window ->
      let looked = ref (now run) in
      let sleep_between_glimpses seconds =
        if now run -. !looked < every then sleep run seconds
        else begin
          sleep_and_look run seconds;
          looked := now run
        end in
      let clock = { run.shared.clock with Clock.sleep = sleep_between_glimpses } in
      let rest = Option.bind run.rest (of_window window) and besides = Option.bind besides (of_its_size window) in
      let quiet = Eye_of.watch run.eye clock ?rest ?besides window ~still ~most in
      run.rest <- None;
      (match quiet with
       | Quiet { rest; last } ->
         run.last_seen <- Some (window.number, last);
         run.rest <- Some (window.number, rest);
         run.restless <- None
       | Moving { last; where = _; restless } ->
         run.last_seen <- Some (window.number, last);
         run.restless <- if Eye.Squares.is_empty restless then None else Some (window, restless)
       | Unseen _ -> sleep run still);
      quiet

  (* How long the window rests before a step. An element says itself whether it can be used, and when its app presses it
     nobody has to know where it is. But an app waits for the end of a text before it goes by it, and can fill in
     another field then. *)
  let still_before run ~after (next : Steps.t option) =
    let has_written = match (after : Steps.t) with
      | Fill _ | Type _ | Press _ -> true
      | Open _ | Click _ | Drag _ | Hover _ | Scroll _ | Menu _ | Wait _ | Wait_for_quiet _ | Wait_for_text _
      | Wait_for_window _ | Picture _ -> false in
    let is_for_its_app number press =
      let element = Result.fold (window run) ~error:(Fun.const None) ~ok:(fun (window : window) ->
          Desk_of.find run.desk ~pid:window.pid number) in
      Option.fold element ~none:false ~some:(fun (element, _) ->
          Hand_of.is_pressed_by_its_app element press ~front:run.front) in
    let goes_by_no_place () = match next with
      | Some (Fill _) -> true
      | Some (Click { on = Element number; press }) -> is_for_its_app number press
      | None
      | Some (Open _ | Click { on = At _; press = _ } | Drag _ | Hover _ | Scroll _ | Type _ | Press _ | Menu _ | Wait _
             | Wait_for_quiet _ | Wait_for_text _ | Wait_for_window _ | Picture _) -> false in
    if has_written || not (goes_by_no_place ()) then still_between else still_before_an_element

  (* What never rests holds the run up once. *)
  let rest_before ?every run ~after next =
    let still = still_before run ~after next in
    ignore (watch ?besides:run.restless ?every run ~still ~most:longest_between : Eye.quiet)

  (* A thing that has come to rest meanwhile is waited for when the step moves it again. *)
  let see_what_rests run =
    let still_moving restless =
      let open Option.Syntax in
      let* window = Result.to_option (window run) in
      let* squares = of_its_size window restless in
      let moving = Eye_of.still_moving run.eye run.shared.clock window squares ~most:still_between in
      if Eye.Squares.is_empty moving then None else Some (window, moving) in
    run.restless <- Option.bind run.restless still_moving

  (* -- The steps. -- *)

  let only ?doubt ?outcome said = Ok { Aim.said; doubt; outcome }

  let open_app run ~step ~next ~app ~file =
    let* path = Apps_of.path_of app in
    let* file = match file with
      | None -> Ok None
      | Some file when Filename.is_relative file -> Error "file needs its whole path, from / on"
      | Some file ->
        Result.map Option.some
          (Option.to_result (Mac.real_path file) ~none:(Printf.sprintf "there is no file %s" (Words.name file))) in
    (* Another run can be at work in it, and what opens takes the keyboard of the app. *)
    let running = Apps_of.running path in
    Option.iter (Session_of.take_turn run.session) running;
    Session_of.note run.session;
    Option.iter (note_what_is_open run) running;
    let* window, doubt =
      Apps_of.opened run.shared.clock ~path ~called:app ~file ~started:(Session_of.has_started run.session)
        ~meanwhile:(fun () -> Session_of.give_way run.session) in
    let was_there = List.mem (window.number, window.title) run.before_the_step in
    let+ () = work_in run window in
    run.brought_up <- Some window.number;
    (* It can have its title before anything is in it, as the window of a folder. Its app can still come up. What never
       rested in this window is gone with what it has shown. *)
    if not was_there then begin
      run.restless <- None;
      rest_before run ~every:Apps.between_glances ~after:step next
    end;
    { Aim.said = Printf.sprintf "opened %s: %s" (Words.name app) (Words.titled window); doubt;
      outcome = Some (Aim.Goes_on_in window) }

  type opened = Another of window | A_part

  let wait_for_window run ~title ~most =
    let* here = Option.to_result (Session_of.place run.session) ~none:"there is no window to go on from: open an app first" in
    let began = now run in
    let has_it (window : window) = Option.fold title ~none:true ~some:(Words.contains window.title) in
    let look () =
      let { Windows.own; parts } = Windows_of.of_app here.pid in
      let is_here (window : window) = window.number = here.number in
      let has_opened window = is_new run window && not (is_here window) && has_it window in
      (* One that was there before the last step is not what came of it. *)
      let has_come (part : window) = has_it part && not (List.mem_assoc part.number run.before_the_step) in
      (* The run is there already: an open step has brought it up, or a step has given it another title, as a link or a
         file that is saved does. *)
      let has_become (window : window) =
        is_here window && has_it window
        && (run.brought_up = Some window.number
            || (Option.is_some title && not (List.mem (window.number, window.title) run.before_the_step))) in
      let is_late = now run -. began >= Float.min patience most in
      match List.find_opt has_opened own with
      | Some window -> Some (Another window)
      | None when List.exists has_come parts -> Some A_part
      | None ->
        let was_there window =
          is_late && Option.is_some title && has_it window && not (is_here window && has_it here) in
        Option.map (fun window -> Another window)
          (List.find_opt (fun window -> has_become window || was_there window) own) in
    let found = wait_for run ~most look in
    run.brought_up <- None;
    match found with
    | Some A_part ->
      only ~outcome:Aim.Part_opened
        (Printf.sprintf "a sheet or a popover has opened. It is a part of window %d, which shows it: goes on there"
           here.number)
    | Some (Another window) ->
      let* () = work_in run window in
      only ~outcome:(Aim.Goes_on_in window) ("goes on in " ^ Words.titled window)
    | None ->
      let has = match (Windows_of.of_app here.pid).own with
        | [] -> "The app has none"
        | own -> "The app has " ^ String.concat ", " (List.map Words.titled own) in
      Error (Printf.sprintf "no such window has opened in %s. %s" (Words.seconds most) has)

  let wait_for_text run ~text ~most =
    let holds (item : Mac.element Tree.item) = Words.(contains item.told.name text || contains item.told.value text) in
    let keep_it_listed = Session_of.keep_it_listed run.session in
    let goes_back = ref (Result.fold (window run) ~ok:keep_it_listed ~error:(Fun.const false)) in
    let unread = ref None in
    let look () = match window run with
      | Error why -> Some (Error why)
      | Ok window ->
        (* The app can open another one meanwhile. Somebody who goes to one of theirs keeps the keyboard there. *)
        if !goes_back && Mac.app_in_front () <> Some window.pid then goes_back := keep_it_listed window;
        match Looks_of.elements_of run.shared window with
        | Error why -> unread := Some why; None
        | Ok (seen : Mac.element Tree.seen) ->
          unread := Looks_of.page_to_come run.shared window seen;
          Option.map (fun item -> Ok (window, item)) (List.find_opt holds seen.items) in
    match wait_for run ~most look with
    | Some (Ok (window, item)) ->
      let number = Desk_of.number run.desk ~pid:window.pid item.element in
      Desk_of.tell run.desk number item.told;
      only (Printf.sprintf "found %s in %s" (Words.name text) (Words.called ~number item.told))
    | Some (Error why) -> Error why
    | None ->
      let why = Option.fold !unread ~none:"" ~some:(fun why -> ". " ^ String.capitalize_ascii why) in
      Error (Printf.sprintf "%s has not come up in %s%s" (Words.name text) (Words.seconds most) why)

  let wait_for_quiet run ~most =
    let began = now run in
    let quiet = watch run ~still:(Float.min still_when_asked most) ~most in
    let* window = window run in
    let after = now run -. began in
    match quiet with
    | Quiet _ ->
      let doubt = if Pages_of.may_rest run.shared.pages window then Some Doubt.At_rest else None in
      only ?doubt ~outcome:(Aim.Rests_after after) (Printf.sprintf "nothing moves after %s" (Words.seconds after))
    | Unseen why -> Error ("it cannot be seen whether the window moves: " ^ why)
    | Moving { where; last = _; restless = _ } ->
      let view = View.of_window run.shared.limits window.frame and where = Eye.in_points where in
      let on_screen = { where with left = where.left +. window.frame.left; top = where.top +. window.frame.top } in
      only ("waited " ^ Words.seconds after) ~doubt:(Doubt.Moves { after; where = View.area view on_screen })

  let same_picture run (picture : Part.picture) = match run.last_picture with
    | Some last ->
      last.window.number = picture.window.number && last.region = picture.region && String.equal last.png picture.png
    | None -> false

  let take_picture run ~step region =
    let* window = window run in
    let* picture = match region with
      | None -> Looks_of.whole_picture run.shared run.eye ~step window
      | Some region -> Looks_of.close_up run.shared run.eye ~step window region in
    let same = same_picture run picture in
    run.last_picture <- Some picture;
    let+ done_ =
      only ?doubt:(Looks_of.as_it_was run.shared window)
        (if same then "the picture is the same as the one before" else "picture: " ^ Part.caption picture) in
    done_, [ (if same then Part.Same picture else Picture picture) ]

  (* A step goes by what the app tells of these elements. *)
  let catch_up run elements =
    let tell (window : window) =
      let (_ : bool) = Session_of.keep_it_listed run.session window in
      let element number = Option.map fst (Desk_of.find run.desk ~pid:window.pid number) in
      Pages_of.catch_up run.shared.pages run.shared.clock window (List.filter_map element elements) in
    Result.iter tell (window run)

  let note_what_is_unchanged run =
    let until = now run +. longest_comparison in
    run.unchanged <- List.filter (fun number -> now run < until && Aim_of.is_unchanged run.desk number) run.elements

  let act run ~step ~next work =
    catch_up run (if run.acted then Steps.elements step else run.elements);
    if not run.acted then note_what_is_unchanged run;
    let* aim = Session_of.aim run.session ~unchanged:run.unchanged in
    note_what_is_open run aim.pid;
    see_what_rests run;
    let* done_ = work aim in
    Session_of.give_way run.session;
    run.acted <- true;
    run.brought_up <- None;
    rest_before run ~after:step next;
    Ok done_

  let alone = Result.map (fun done_ -> done_, [])

  (* What the run has seen of its window counts for as long as it does nothing else. *)
  let only_looks : Steps.t -> bool = function
    | Wait_for_quiet _ | Picture _ -> true
    | Open _ | Click _ | Drag _ | Hover _ | Scroll _ | Fill _ | Type _ | Press _ | Menu _ | Wait _ | Wait_for_text _
    | Wait_for_window _ -> false

  let perform run ~index ~next step =
    let act run = act run ~step ~next in
    if not (only_looks step) then run.rest <- None;
    match step with
    | Steps.Open { app; file } -> alone (open_app run ~step ~next ~app ~file)
    | Click { on; press } -> alone (act run (fun aim -> Hand_of.click aim on press))
    | Drag { from; to_; held } -> alone (act run (fun aim -> Hand_of.drag aim from to_ held))
    | Hover over -> alone (act run (fun aim -> Hand_of.hover aim over))
    | Scroll { over; right; down } -> alone (act run (fun aim -> Hand_of.scroll aim run.eye over ~right ~down))
    | Fill { element; text } -> alone (act run (fun aim -> Typing_of.fill aim element text))
    | Type text -> alone (act run (fun aim -> Typing_of.text aim text))
    | Press { key; called; times } -> alone (act run (fun aim -> Typing_of.key aim key ~called ~times))
    | Menu { path; of_ } -> alone (act run (fun aim -> Hand_of.menu aim path of_))
    | Wait time -> wait run time; alone (only ("waited " ^ Words.seconds time))
    | Wait_for_quiet { most } -> alone (wait_for_quiet run ~most)
    | Wait_for_text { text; most } -> alone (wait_for_text run ~text ~most)
    | Wait_for_window { title; most } -> alone (wait_for_window run ~title ~most)
    | Picture region -> take_picture run ~step:index region

  (* A write may have taken effect or a file may be in a different
     window. A wait or a picture alone cannot settle either question. *)
  type check = Input | File

  let review_after pending index (doubt : Doubt.t option) = match doubt with
    | Some (Doubt.Insertion_unsaid | Value_unsaid | Value_hidden | Hidden_empty | Holds _ | Unheard_by_its_page) ->
      Some (index, Input)
    | Some (Open_before | File_unsaid) -> Some (index, File)
    | Some (Unheard_in_the_back | Unanswered | Caret_unsaid | At_rest | Moves _ | Old_picture)
    | None -> pending

  let before_action pending (step : Steps.t) =
    match pending, step with
    | None, _
    | Some _, (Steps.Wait _ | Wait_for_quiet _ | Wait_for_text _ | Wait_for_window _ | Picture _) -> Ok ()
    | Some (at, what), (Open _ | Click _ | Drag _ | Hover _ | Scroll _ | Fill _ | Type _ | Press _ | Menu _) ->
      let step = at + 1 in
      let why = match what with
        | Input -> Printf.sprintf "Check the input from step %d before continuing in another run" step
        | File ->
          Printf.sprintf "Check the file in the window from step %d. Continue with its window number in mac_run without another open" step in
      Error ("not sent. " ^ why)

  let go run steps =
    let rec from index parts completed pending = function
      | [] -> parts, completed, None
      | step :: more ->
        let kind = Steps.kind step in
        let result =
          let* () = before_action pending step in
          let* () = Session_of.in_time run.session in
          Session_of.behind_others run.session (fun () -> perform run ~index ~next:(List.nth_opt more 0) step) in
        match result with
        | Error why -> parts, completed, Some { at = index; kind; why }
        | Ok ({ Aim.said; doubt; outcome }, shown) ->
          let doubted =
            Option.fold doubt ~none:"" ~some:(fun doubt -> " " ^ String.capitalize_ascii (Doubt.words doubt) ^ ".") in
          let line = Printf.sprintf "%d %s.%s" (index + 1) said doubted in
          let pending = review_after pending index doubt in
          from (index + 1) (List.rev_append shown (Part.Lines [ line ] :: parts))
            ({ index; kind; doubt; outcome } :: completed) pending more in
    let parts, completed, stop = from 0 [] [] None steps in
    { parts = List.rev parts; completed = List.rev completed; stop }

  (* -- How it ended. -- *)

  let stopped ~steps { at; kind; why } =
    let left = steps - at - 1 in
    Printf.sprintf "Stopped at step %d of %d, %s: %s.%s" (at + 1) steps kind why
      (if left = 0 then "" else if left = 1 then " The last step was not done."
       else Printf.sprintf " The last %d steps were not done." left)

  let what_changed run (window : window) =
    match Looks_of.read run.shared run.desk window with
    | Error why -> [ Printf.sprintf "No elements: %s." why ], true
    | Ok seen ->
      let view = View.of_window run.shared.limits window.frame in
      let items = Looks_of.numbered run.desk ~pid:window.pid seen.items in
      let is_here number = List.exists (fun { Looks_of.number = other; _ } -> other = number) items in
      let gone = List.filter (fun number -> not (is_here number)) (Desk_of.list run.desk ~window:window.number) in
      let news, known =
        List.partition (fun { Looks_of.number; item } -> Desk_of.is_news run.desk number item.told) items in
      let moved = List.filter (Looks_of.has_moved run.desk view) known in
      List.iter (fun { Looks_of.number; item = _ } -> Desk_of.tell_place run.desk number None) moved;
      let lines, untold = Looks_of.told run.desk view news in
      Looks_of.tell_list run.desk window items;
      let title = if known = [] then "Elements in view:" else "New or changed elements:" in
      let of_those_known them what =
        if them = [] then [] else [ Printf.sprintf "%d of those you knew are %s." (List.length them) what ] in
      (if news = [] then [] else title :: lines)
      @ of_those_known moved "at another place now: their numbers still name them"
      @ of_those_known gone "not in view any more"
      @ Looks_of.further run.shared window ~untold seen,
      news <> [] || moved <> [] || gone <> []

  let looks_the_same run (window : window) = match run.first_seen, run.last_seen with
    | Some (first, before), Some (last, after) ->
      first = window.number && last = window.number && not (Eye.differ before after)
    | (Some _ | None), _ -> false

  let nothing_changed run =
    "Nothing has changed in the window since the run began."
    ^ if run.front then "" else " Some apps take input only when they are in front: front does that."

  let titled title line = function [] -> [] | windows -> title :: List.map line windows

  (* The Keeper goes by what is there now. So all of the window is waited for: what moves in it can be how an app says
     that more is to come. It rests, too, while the app is busy with that. *)
  let come_to_rest run =
    let rest () = ignore (watch run ~still:still_at_the_end ~most:longest_at_the_end : Eye.quiet) in
    rest ();
    let was_busy = Looks_of.was_busy { run.shared with Looks.clock = clock_of run } in
    if Result.fold (window run) ~ok:was_busy ~error:(Fun.const false) then begin
      run.rest <- None;
      rest ()
    end

  let last_look run =
    come_to_rest run;
    match Session_of.place run.session with
    | None -> []
    | Some { pid; number; _ } ->
      let own = (Windows_of.of_app pid).own and here = Windows_of.find number in
      let gone = if Option.is_none here then [ String.capitalize_ascii (Windows.has_closed number) ^ "." ] else [] in
      let line = Looks_of.window_line run.shared.limits in
      let new_ones ~besides windows =
        List.filter (fun (other : window) -> is_new run other && other.number <> besides) windows in
      let in_other_apps =
        let is_there (other : window) = other.pid <> pid && other.layer = 0 in
        titled "Windows of other apps that have opened:" (fun (other : window) -> line other ^ " of " ^ other.app)
          (new_ones ~besides:number (List.filter is_there (Windows_of.on_the_screen ()))) in
      match (match here with Some _ -> here | None -> List.nth_opt own 0) with
      | None -> [ Part.Lines (gone @ [ "The app has no other window." ] @ in_other_apps) ]
      | Some window ->
        let picture = Looks_of.whole_picture run.shared run.eye window in
        let shown = match picture with
          | Ok picture when same_picture run picture ->
            [ Part.Lines [ "It looks as in the last picture." ]; Same picture ]
          | (Ok _ | Error _) as picture -> Looks_of.shown run.shared window picture in
        if Result.is_ok picture then Looks_of.tell_size run.shared run.desk window;
        let news, changed = what_changed run window in
        let opened = titled "Other windows that have opened:" line (new_ones ~besides:window.number own) @ in_other_apps in
        let same = run.acted && not changed && opened = [] && gone = [] && looks_the_same run window in
        (Part.Lines (gone @ [ "Now " ^ Words.titled window ^ ", " ^ Looks_of.size run.shared.limits window ^ "." ]) :: shown)
        @ [ Part.Lines (news @ opened @ if same then [ nothing_changed run ] else []) ]

  let start shared eye desk turns ~front ~longest (window : window option) steps =
    Session_of.during shared desk turns ~front ~longest (fun session ->
        let run =
          { shared; eye; desk; front; session; elements = List.concat_map Steps.elements steps; unchanged = [];
            before_the_step = []; brought_up = None; first_seen = None; last_seen = None; rest = None;
            restless = None; last_picture = None; acted = false } in
        let+ () = match window with
          | None -> Ok ()
          | Some window ->
            let+ () = work_in run window in
            note_what_is_open run window.pid;
            let glimpse = Result.to_option (Eye_of.glimpse eye window) in
            run.first_seen <- Option.map (fun glimpse -> window.number, glimpse) glimpse in
        let answer = go run steps in
        let how = Option.fold answer.stop ~none:[] ~some:(fun stop ->
            [ Part.Lines [ stopped ~steps:(List.length steps) stop ] ]) in
        { answer with parts = answer.parts @ how @ Session_of.behind_others session (fun () -> last_look run) })
end
