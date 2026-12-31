open Mac_apps.Mac_port
open Result.Syntax

let numbers = List.map (fun (window : window) -> window.number)

(* For macOS to put a window over the others, or an app in front. *)
let longest_to_come_up = 0.2

(* macOS tells of a click, a key or a swipe at the end of the half second that it was in. *)
let longest_to_be_told = 0.6

(* From there until the app is in front, on a busy Mac. *)
let longest_way_to_an_app = 3.

let longest_to_be_listed = 1.

module Make (Mac : S) = struct
  module Windows_of = Windows.Make (Mac)
  module Tree_of = Tree.Make (Mac)
  module Aim_of = Aim.Make (Mac)
  module Desk_of = Desk.Make (Mac)
  module Pages_of = Pages.Make (Mac)
  module Active_of = Active.Make (Mac)

  (* How somebody at the Mac has the screen: the app that they are in, and what they have over it themselves. *)
  type before = {
    in_front : int option;
    over_it : int list;
    windows : window list;  (* all that there were when the step began *)
    since : float;
  }

  type turn = {
    pid : int;  (* of the app that is the run's own for now *)
    lock : Mutex.t;
    keyboard : int option;  (* the window that had it, if somebody at the Mac is in this app, too *)
  }

  type t = {
    shared : Looks.shared;
    desk : Desk_of.t;
    turns : turns;
    front : bool;
    touched : (int, unit) Hashtbl.t;
    missing : Aim_of.caret option ref;
    pressed : Mac.element option ref;
    mutable known : int list option;  (* the windows that were open before the run did anything *)
    mutable place : window option;
    mutable turn : turn option;
    mutable waited : float;
    mutable brought : (int * float) list;  (* the apps that it has brought to the front, and when, the last one first *)
    mutable started : (int * float) list;  (* and those that it has had macOS start or open *)
    mutable running : int list;  (* the apps that had a window when it began, and what other runs have started since *)
    mutable before : before;
    mutable tops : (window * Mac.element) list;  (* what somebody has on top of each display, for a run in front *)
    mutable opened : (int * float) list;  (* the windows that have opened lately, and when that was seen *)
    longest : float;
    began : float;
  }

  and turns = {
    apps : (int, Mutex.t) Hashtbl.t;
    screen : Mutex.t;
    lock : Mutex.t;
    mutable runs : t list;  (* all that go on *)
    mutable lent : int option;  (* the app that a run has in front for a while *)
  }

  let turns () =
    { apps = Hashtbl.create 8; screen = Mutex.create (); lock = Mutex.create (); runs = []; lent = None }

  let turn_of turns pid =
    Mutex.protect turns.lock (fun () -> match Hashtbl.find_opt turns.apps pid with
        | Some turn -> turn
        | None ->
          let turn = Mutex.create () in
          Hashtbl.replace turns.apps pid turn;
          turn)

  let others run = List.filter (fun other -> other != run) run.turns.runs
  let place run = run.place

  (* The time that it waits for its turns is not its own. *)
  let in_time run =
    if run.shared.clock.now () -. run.began -. run.waited <= run.longest then Ok ()
    else Error (Printf.sprintf "the run has taken %s, and nothing begins after that" (Words.seconds run.longest))

  (* So no other run takes it for one that somebody at the Mac has started. *)
  let has_started run pid =
    run.started <- (pid, run.shared.clock.now ()) :: run.started;
    Mutex.protect run.turns.lock (fun () ->
        List.iter (fun other -> other.running <- pid :: other.running) (others run))

  (* -- Which windows are new. -- *)

  let note run =
    if Option.is_none run.known then run.known <- Some (numbers (Windows_of.in_every_space ()))

  let known run = Option.value run.known ~default:[]
  let is_new run (window : window) = not (List.mem window.number (known run))

  (* -- The app. -- *)

  (* Whoever has gone on to another window in the meantime keeps it there. What has the keyboard can be a sheet, too, in
     the window of the run. *)
  let give_keyboard_back run ~pid number =
    let has_it (place : window) =
      let is_in_it (_, itself) = Tree_of.belongs itself ~window:place.number in
      place.number <> number && Option.fold (Active_of.window_in_use pid) ~none:false ~some:is_in_it in
    if Mac.app_in_front () = Some pid && Option.fold run.place ~none:false ~some:has_it then
      try Option.iter (Active_of.give_keyboard run.shared.ending) (Windows_of.find number) with Ending.Over -> ()

  let end_turn run =
    Option.iter (fun { pid; lock; keyboard } ->
        run.turn <- None;
        Fun.protect ~finally:(fun () -> Mutex.unlock lock) (fun () ->
            Active_of.rest run.shared.active run.shared.clock pid;
            Option.iter (give_keyboard_back run ~pid) keyboard)) run.turn

  let take_turn run pid =
    let has_it = Option.fold run.turn ~none:false ~some:(fun (turn : turn) -> turn.pid = pid) in
    if not has_it then begin
      (* It never waits for one app while it holds another. *)
      end_turn run;
      let lock = turn_of run.turns pid and began = run.shared.clock.now () in
      Mutex.lock lock;
      run.waited <- run.waited +. (run.shared.clock.now () -. began);
      let somebody_is_there = not run.front && Mac.app_in_front () = Some pid in
      run.turn <- Some { pid; lock; keyboard = if somebody_is_there then Active_of.focused_window pid else None };
      (* What another run has opened in the meantime is not new to this one, nor is what comes out of the Dock. *)
      note run;
      let away = List.filter (fun (window : window) -> not window.on_screen) (Windows_of.of_app pid).own in
      run.known <- Some (numbers away @ known run)
    end

  let let_go (shared : Looks.shared) turns =
    List.iter (fun pid ->
        let lock = turn_of turns pid in
        (* A run that goes on uses it now. *)
        if Mutex.try_lock lock then
          Fun.protect ~finally:(fun () -> Mutex.unlock lock) (fun () ->
              ignore (Active_of.leave shared.active pid : bool))) (Active.unused shared.active shared.clock)

  (* -- A window. -- *)

  let aim_at run ~unchanged ({ pid; number; _ } : window) =
    let { Looks.limits; clock; ending; active; pages } = run.shared in
    { Aim_of.desk = run.desk; limits; clock; ending; active; pages; front = run.front; unchanged; pid;
      window = number; touched = run.touched; missing = run.missing; pressed = run.pressed;
      in_time = (fun () -> in_time run) }

  let aim run ~unchanged = match run.place with
    | None -> Error "there is no window to do it in: open an app first"
    | Some window -> Ok (aim_at run ~unchanged window)

  let window run = match run.place with
    | None -> Error "there is no window to look at: open an app first"
    | Some { number; _ } -> Option.to_result (Windows_of.find number) ~none:(Windows.closed number)

  let listed ({ pid; number; _ } : window) =
    List.assoc_opt number (Result.value (Windows_of.elements ~pid) ~default:[])

  let is_listed window = Option.is_some (listed window)

  (* In another space macOS lists that window alone which its app works in. *)
  let get_it_listed run (window : window) =
    let { Looks.clock; ending; active; limits = _; pages = _ } = run.shared in
    window.on_screen || is_listed window
    || (Active_of.go_to active clock ending ~part_of:window window
        && Clock.until clock ~every:Aim.moment ~most:longest_to_be_listed (fun () -> is_listed window))

  (* A step can open another one there, and then its app works in that. *)
  let keep_it_listed run (window : window) =
    let is_another_one () = match Windows_of.elements ~pid:window.pid with
      | Ok (_ :: _ as listed) -> not (List.mem_assoc window.number listed)
      | Ok [] | Error _ -> false in
    window.on_screen || not (is_another_one ()) || get_it_listed run window

  (* -- The screen. -- *)

  let documents () = List.filter (fun (window : window) -> window.layer = 0) (Mac.windows ~on_screen_only:true)

  (* Of each display the window on top, of those that are in one space alone: that one shows again when the window does.
     The bar over a window that fills the screen is no window by itself. *)
  let on_top () =
    let documents = documents () in
    let is_in_one_space (window : window) = match Mac.spaces_of window.number with
      | Some [ _ ] -> true
      | Some _ | None -> false in
    let on display (window : window) =
      if Tree.holds display (Tree.middle window.frame) && is_in_one_space window
      then Option.map (fun itself -> window, itself) (listed window)
      else None in
    List.filter_map (fun display -> List.find_map (on display) documents) (Mac.displays ())

  (* What lies over all the windows of this app, if it has one. *)
  let over pid =
    let rec above over = function
      | (window : window) :: _ when window.pid = pid -> over
      | window :: more -> above (window :: over) more
      | [] -> [] in
    above [] (documents ())

  let as_it_is (clock : Clock.t) in_front =
    { in_front; over_it = Option.fold in_front ~none:[] ~some:(fun pid -> numbers (over pid));
      windows = Mac.windows ~on_screen_only:false; since = clock.now () }

  (* An app can open a window in one step and come up in the next one. *)
  let see run =
    let now = as_it_is run.shared.clock (Mac.app_in_front ()) in
    let were = numbers run.before.windows in
    let new_ = List.filter (fun number -> not (List.mem number were)) (numbers now.windows) in
    let is_recent (_, seen) = now.since -. seen <= longest_way_to_an_app in
    run.opened <- List.map (fun number -> number, now.since) new_ @ List.filter is_recent run.opened;
    now

  (* Only a run in front takes it, and nobody has gone on since. *)
  let has_the_screen run = run.front && Option.is_some run.turns.lent

  (* From then on it is like a run in the back. *)
  let has_lost_the_screen run = run.brought <> [] && not (has_the_screen run)

  let is_of_the_run run pid =
    List.mem_assoc pid run.started || List.mem_assoc pid run.brought
    || Option.fold run.place ~none:false ~some:(fun (place : window) -> place.pid = pid)

  (* That run knows what its app has opened, and puts it back. *)
  let other_with run pid =
    if is_of_the_run run pid then None else List.find_opt (fun other -> is_of_the_run other pid) (others run)

  let was_used (clock : Clock.t) ~since =
    Clock.until clock ~every:Aim.moment ~most:longest_to_be_told (fun () ->
        clock.now () -. Mac.untouched_for () >= since)

  (* What they did in their own app before a run took the screen does not bring them back there. *)
  let is_by_hand run pid =
    let since = run.before.since -. longest_way_to_an_app in
    was_used run.shared.clock ~since:(match run.brought with
        | (_, taken) :: _ when has_the_screen run && run.before.in_front = Some pid -> Float.max since taken
        | _ :: _ | [] -> since)

  (* One that was not there when the run began. It comes up when it is ready, long after somebody has started it. While a
     run has the screen, a step of that one can have done so, too. *)
  let is_started_by_hand run = match List.find_opt has_the_screen run.turns.runs with
    | None -> true
    | Some in_front ->
      let taken = List.fold_left (fun _ (_, at) -> at) in_front.began in_front.brought in
      was_used run.shared.clock ~since:taken

  (* Whether somebody at the Mac has gone to the app that is in front now. The app of the run comes up by itself when it
     has something to show, so then it has opened a window, in this step or shortly before it, or is about to do so
     because the run has asked for that. *)
  let is_theirs run pid =
    let run = Option.value (other_with run pid) ~default:run in
    let of_it windows = numbers (List.filter (fun (window : window) -> window.pid = pid) windows) in
    let were = of_it run.before.windows in
    let has_opened_one () =
      List.is_empty were
      || List.exists (fun number -> not (List.mem number were) || List.mem_assoc number run.opened)
        (of_it (Windows_of.on_the_screen ())) in
    let was_just_asked =
      Option.fold (List.assoc_opt pid run.started) ~none:false ~some:(fun since ->
          run.shared.clock.now () -. since <= longest_way_to_an_app) in
    if is_of_the_run run pid then
      not (has_the_screen run || was_just_asked || has_opened_one ()) && is_by_hand run pid
    else if List.mem pid run.running then is_by_hand run pid
    else is_started_by_hand run

  (* Somebody at the Mac is in the app that is in front now, so no run has one there any more. *)
  let follow run now =
    run.turns.lent <- None;
    run.before <- now;
    if run.front then run.tops <- on_top ()

  let look_around run =
    (* While a run has the screen, to be back in their own app is to go on, too. *)
    let were_there pid = run.before.in_front = Some pid && not (has_the_screen run) in
    let has_gone_on = Option.fold (Mac.app_in_front ()) ~none:false ~some:(fun pid ->
        not (were_there pid) && is_theirs run pid) in
    let now = see run in
    if has_gone_on then follow run now else run.before <- { run.before with windows = now.windows; since = now.since }

  (* The app that they are in as a run begins. Another run can have one in front that they have not gone to. *)
  let they_are_in run =
    let now = Mac.app_in_front () in
    Option.bind now (fun pid -> match other_with run pid with
        | Some other when other.before.in_front <> now && not (is_theirs run pid) -> other.before.in_front
        | Some _ | None -> now)

  (* The window that they are in, if it showed when the step began or has opened since. Finder is in front of the bare
     desktop with all of its windows in other spaces. *)
  let their_window run pid =
    let showed (number, _) =
      let was = List.find_opt (fun (window : window) -> window.number = number) run.before.windows in
      Option.fold was ~none:true ~some:(fun (window : window) -> window.on_screen) in
    match Active_of.window_in_use pid with
    | Some theirs when showed theirs -> Some theirs
    | Some _ | None -> None

  (* One that the run has put into the Dock stays there, and so do those of an app that it has hidden. *)
  let come_back run (number, itself) = match Windows_of.find number with
    | Some window when window.on_screen || Active_of.shows_in_another_space window ->
      ignore (Aim_of.bring_to_front ~itself (aim_at run ~unchanged:[] window) : (unit, string) result)
    | Some _ | None -> ()

  (* With this window: macOS stays in the space that it is in when the app has another one there. No longer than the
     worker is there, and not for an app that has ended. *)
  let bring_back ?(most = longest_to_come_up) ~window run pid =
    let is_in_front () = Mac.app_in_front () = Some pid in
    match Aim_of.call_to_the_front pid with
    | Ok () | Error No_answer ->
      let (_ : bool) = Clock.until run.shared.clock ~every:Aim.moment ~most (fun () ->
          is_in_front () || Ending.is_over run.shared.ending) in
      let is_there number = Option.fold (Windows_of.find number) ~none:true ~some:Windows_of.has_arrived in
      let has_it (number, _) = is_in_front () && Active_of.focused_window pid = Some number && is_there number in
      Option.iter (fun theirs -> if not (has_it theirs) then come_back run theirs) window
    | Error (Gone | Not_offered | Code _) -> ()

  (* An app comes back with all its windows. This brings up only the one on top, in which somebody works. *)
  let lift pid =
    let top = List.find_opt (fun (window : window) -> window.pid = pid) (documents ()) in
    let listed = Result.value (Windows_of.elements ~pid) ~default:[] in
    Option.iter (fun window -> Aim_of.try_to window "AXRaise")
      (Option.bind top (fun (window : window) -> List.assoc_opt window.number listed))

  let give_way run =
    let { in_front; over_it; windows = _; since = _ } = run.before in
    match in_front, Mac.app_in_front () with
    | Some _, _ when run.front && not (has_lost_the_screen run) -> ()
    | Some was, Some now when was <> now ->
      if is_theirs run now then follow run (see run)
      else if Option.is_none (other_with run now) then
        (match run.turns.lent with
         | Some lent -> bring_back run lent ~window:(Active_of.window_in_use lent)
         | None -> bring_back run was ~window:(their_window run was))
    | Some was, (Some _ | None) ->
      let has_come (window : window) = is_of_the_run run window.pid && not (List.mem window.number over_it) in
      let is_under () = not (List.exists has_come (over was)) in
      if not (is_under ()) then begin
        lift was;
        (* All windows of an app come up when it is told to come to the front, also when it is there. *)
        if not (Clock.until run.shared.clock ~every:Aim.moment ~most:longest_to_come_up is_under) then
          Aim_of.try_to_write (Mac.app was) "AXFrontmost" (Flag true)
      end
    | None, (Some _ | None) -> ()

  let behind_others run what =
    look_around run;
    let done_ = what () in
    give_way run;
    done_

  (* Not in the space that shows, or under what the run has brought up. *)
  let is_out_of_sight run (top : window) =
    let is_over (window : window) = is_of_the_run run window.pid && Option.is_some (Tree.cut window.frame top.frame) in
    let rec look = function
      | (window : window) :: more -> window.number <> top.number && (is_over window || look more)
      | [] -> true in
    look (documents ())

  (* Whoever has taken it in the meantime keeps it, also when that was some steps ago. The cursor goes first, because
     the app that was in front can take its time. The window that they were in comes last, to be the one with the
     keyboard. The next run waits for its app, or it would take this one for theirs. *)
  let give_back run ~before ~window ~cursor () =
    let now = Mac.app_in_front () in
    let stays = has_lost_the_screen run || Option.fold now ~none:false ~some:(is_theirs run) in
    (* A step of this run has brought it up, and the other runs see it for as long as the way back takes. *)
    if not stays then Option.iter (has_started run) now;
    run.turns.lent <- None;
    if not stays then begin
      Mac.place_cursor cursor;
      List.iter (fun ((top : window), itself) ->
          if Some top.number <> Option.map fst window && is_out_of_sight run top then
            come_back run (top.number, itself)) run.tops;
      Option.iter (bring_back ~most:longest_way_to_an_app ~window run) before
    end

  (* Until then they go on, while the run waits for its turn or for an app to open. *)
  let borrow_the_screen run pid =
    if not (has_the_screen run) then begin
      let before = match they_are_in run with
        (* It has come up by itself as it opened. *)
        | Some now when now = pid && List.mem_assoc pid run.started -> run.before.in_front
        | now -> now in
      if Mac.app_in_front () = before then follow run (see run);
      let window = Option.bind before (their_window run) in
      Ending.borrow run.shared.ending (give_back run ~before ~window ~cursor:(Mac.cursor ()))
    end;
    run.brought <- (pid, run.shared.clock.now ()) :: run.brought;
    run.turns.lent <- Some pid

  let during (shared : Looks.shared) desk turns ~front ~longest work =
    let all () =
      let before = as_it_is shared.clock (Mac.app_in_front ()) in
      let run =
        { shared; desk; turns; front; touched = Hashtbl.create 8; missing = ref None; pressed = ref None;
          known = None; place = None; turn = None; waited = 0.; brought = []; started = [];
          running = List.map (fun (window : window) -> window.pid) before.windows; before;
          tops = (if front then on_top () else []); opened = []; longest; began = shared.clock.now () } in
      let they = they_are_in run in
      if they <> before.in_front then run.before <- as_it_is shared.clock they;
      Mutex.protect turns.lock (fun () ->
          (* What another run has started can have no window yet. *)
          run.running <- List.concat_map (fun other -> List.map fst other.started) turns.runs @ run.running;
          turns.runs <- run :: turns.runs);
      let leave () = Mutex.protect turns.lock (fun () -> turns.runs <- others run) in
      Fun.protect ~finally:leave (fun () ->
          Fun.protect ~finally:(fun () -> end_turn run) (fun () ->
              Fun.protect ~finally:(fun () -> if front then Ending.give_back shared.ending) (fun () -> work run))) in
    if front then Mutex.protect turns.screen all else all ()

  let work_in run (window : window) =
    take_turn run window.pid;
    Pages_of.ask run.shared.pages run.shared.clock window;
    run.place <- Some window;
    let aim = aim_at run ~unchanged:[] window in
    if has_the_screen run then look_around run;
    let* () = if has_lost_the_screen run then Aim_of.still_in_front aim else Ok () in
    if run.front then borrow_the_screen run window.pid;
    let (_ : bool) = get_it_listed run window in
    if run.front then Aim_of.bring_to_front aim else Ok ()
end
