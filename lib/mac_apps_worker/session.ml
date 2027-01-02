open Mac_apps.Mac_port
open Result.Syntax

let numbers = List.map (fun (window : window) -> window.number)

(* For macOS to put a window over the others, or an app in front. *)
let longest_to_come_up = 0.2

(* From what somebody or a run has done until the app is in front, on a busy Mac. *)
let longest_way_to_an_app = 3.

(* And until another window of the same app is up. *)
let longest_way_to_a_window = 0.5

let longest_to_be_listed = 1.

(* At a window that is to have the keyboard. *)
let most_looks = 10

(* For a field for a password to let the keyboard go when a run is over. *)
let longest_at_a_password = 7.

(* The window of an app that somebody sees over the others, and the keyboard. *)
type top = Has_it | Lacks_it of window | Unknown

(* Who has used something while a field for a password had the keyboard in the app in front. *)
type at_a_password = Somebody | Nobody | Nobody_so_far

module Make (Mac : S) = struct
  module Windows_of = Windows.Make (Mac)
  module Tree_of = Tree.Make (Mac)
  module Aim_of = Aim.Make (Mac)
  module Desk_of = Desk.Make (Mac)
  module Pages_of = Pages.Make (Mac)
  module Active_of = Active.Make (Mac)
  module Hands_of = Hands.Make (Mac)
  module Typing_of = Typing.Make (Mac)

  (* How somebody at the Mac has the screen: the app that they are in, and what they have over it themselves. *)
  type before = {
    in_front : int option;
    over_it : int list;
    windows : window list;  (* all that there were when the step began *)
    are_writing : bool;
    since : float;
  }

  type turn = {
    pid : int;  (* of the app that is the run's own for now *)
    lock : Mutex.t;
    theirs : (int * Mac.element) list;  (* when somebody at the Mac is in it, too: their windows, the last one first *)
    under : int list;  (* what they have over that one themselves *)
  }

  (* How a window has come over the one that somebody is in. *)
  type come = {
    seen : float;  (* when it was there the first time *)
    by_hand_since : float;  (* a press or a shortcut before that cannot have brought it up *)
    last_shortcut : float;  (* nor can one after this, which is the last one until it was there *)
    of_a_step : bool;  (* or of what the run had asked for shortly before *)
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
    mutable been_in : window list;  (* the one that it is in comes first *)
    mutable there : int list;  (* what its app has in the same space *)
    mutable changed : float;  (* when it has opened or closed something there, the last time *)
    mutable turn : turn option;
    mutable waited : float;
    mutable brought : (int * float) list;  (* the apps that it has brought to the front, and when, the last one first *)
    mutable started : (int * float) list;  (* and those that it has had macOS start or open *)
    mutable running : int list;  (* the apps that had a window when it began, and what other runs have started since *)
    mutable before : before;
    mutable tops : (window * Mac.element) list;  (* what somebody has on top of each display, for a run in front *)
    mutable opened : (int * float) list;  (* the windows that have opened lately, and when that was seen *)
    mutable did : float * float;  (* from when until when it has done something in an app, the last time *)
    mutable step_began : float;
    mutable came : (int * come) list;
        (* what lay over the window that somebody is in at the last look, and that one itself if it has come so *)
    mutable hid_before : bool;  (* macOS has hidden what is typed since before the run, for an app in the back *)
    mutable was_at_a_password : bool;  (* somebody could have been typing one there when the run looked last *)
    longest : float;
    began : float;
  }

  and turns = {
    apps : (int, Mutex.t) Hashtbl.t;
    screen : Mutex.t;
    lock : Mutex.t;
    one_more : Condition.t;
    hands : Hands.t;
    mutable runs : t list;  (* all that go on *)
    mutable lent : int option;  (* the app that a run has in front for a while *)
  }

  let turns () =
    { apps = Hashtbl.create 8; screen = Mutex.create (); lock = Mutex.create (); one_more = Condition.create ();
      hands = Hands.create (); runs = []; lent = None }

  let until_a_run turns =
    Mutex.protect turns.lock (fun () ->
        while List.is_empty turns.runs do Condition.wait turns.one_more turns.lock done)

  let look_at_their_hands (shared : Looks.shared) turns = Hands_of.look turns.hands shared.clock

  let turn_of turns pid =
    Mutex.protect turns.lock (fun () -> match Hashtbl.find_opt turns.apps pid with
        | Some turn -> turn
        | None ->
          let turn = Mutex.create () in
          Hashtbl.replace turns.apps pid turn;
          turn)

  let others run = List.filter (fun other -> other != run) run.turns.runs
  let place run = List.nth_opt run.been_in 0

  (* The time that it waits for its turns is not its own. *)
  let in_time run =
    if run.shared.clock.now () -. run.began -. run.waited <= run.longest then Ok ()
    else Error (Printf.sprintf "the run has taken %s, and nothing begins after that" (Words.seconds run.longest))

  (* So no other run takes it for one that somebody at the Mac has started. *)
  let has_started run pid =
    let now = run.shared.clock.now () in
    run.did <- now, now;
    run.started <- (pid, now) :: run.started;
    Mutex.protect run.turns.lock (fun () ->
        List.iter (fun other -> other.running <- pid :: other.running) (others run))

  (* -- Which windows are new. -- *)

  let note run =
    if Option.is_none run.known then run.known <- Some (numbers (Windows_of.in_every_space ()))

  let known run = Option.value run.known ~default:[]
  let is_new run (window : window) = not (List.mem window.number (known run))

  (* -- What somebody sees. -- *)

  let documents () = List.filter (fun (window : window) -> window.layer = 0) (Mac.windows ~on_screen_only:true)

  let over_window number =
    let is_it (window : window) = window.number = number in
    let documents = documents () in
    if List.exists is_it documents then List.take_while (Fun.negate is_it) documents else []

  (* What lies over all the windows of this app, if it has one. *)
  let over pid =
    let rec above over = function
      | (window : window) :: _ when window.pid = pid -> over
      | window :: more -> above (window :: over) more
      | [] -> [] in
    above [] (documents ())

  (* The one of its windows that somebody sees over the others. *)
  let on_top_of pid =
    let listed = Result.value (Windows_of.elements ~pid) ~default:[] in
    let is_it (window : window) =
      if window.pid = pid then Option.map (fun itself -> window, itself) (List.assoc_opt window.number listed)
      else None in
    List.find_map is_it (documents ())

  let lift pid = Option.iter (fun (_, itself) -> Aim_of.try_to itself "AXRaise") (on_top_of pid)

  (* A panel, as for saving, can lie over all of them, and keeps the keyboard. *)
  let floats number =
    let is_over (window : window) = window.on_screen && window.layer > 0 in
    Option.fold (Mac.numbered number) ~none:false ~some:is_over

  (* An app that takes itself for the one in front leaves its windows under those of other apps when somebody opens it.
     They are to stay there for whoever has gone to such a panel, or to the desktop. That is Finder's, and none of its
     windows has the keyboard as soon as the press has come to it. The one that they were in comes up, when that is
     known. *)
  let bring_one_up ?theirs (clock : Clock.t) pid =
    let is_in_one_below () =
      Option.fold (Active_of.window_in_use pid) ~none:false ~some:(fun (number, _) -> not (floats number)) in
    let is_under () = Mac.app_in_front () = Some pid && not (List.is_empty (over pid)) && is_in_one_below () in
    if not (Clock.until clock ~every:Aim.moment ~most:Aim.moment (Fun.negate is_under)) then
      match theirs with
      | Some itself -> Aim_of.try_to itself "AXRaise"
      | None -> lift pid

  (* The window that somebody sees over the others gets the keyboard, which a run has left in its own one. The app does
     that only when it hears that it is in front, and it takes itself for that already. False as long as that cannot be
     told: the app is busy, macOS is on its way to the space of its windows, or somebody is at the desktop. *)
  let settle (shared : Looks.shared) ~give pid =
    let the_top_one () =
      let around (_, itself) = Tree_of.window_around itself in
      match Option.bind (Active_of.window_in_use pid) around with
      | None -> Unknown
      | Some has_it ->
        (match on_top_of pid with
         | None -> Unknown
         | Some (top, _) -> if has_it = top.number || floats has_it then Has_it else Lacks_it top) in
    (* What is seen once can be about to change: a press by which they have come is on its way to the app. *)
    let rec look left before = match the_top_one () with
      | Unknown -> false
      | Has_it -> true
      | Lacks_it _ when left = 0 -> true
      | Lacks_it _ when Active_of.shows_a_menu pid -> false
      | Lacks_it top ->
        let is_sure = before = Some top.number in
        if is_sure then give top;
        shared.clock.sleep Aim.moment;
        look (left - 1) (if is_sure then None else Some top.number) in
    bring_one_up shared.clock pid;
    try look most_looks None with Ending.Over -> true

  let look_after (shared : Looks.shared) turns =
    let look pid =
      let has_come = Mac.app_in_front () = Some pid and is_unused = Active.is_unused shared.active shared.clock pid in
      (* On macOS 26 the window that gets it can come up over the app that they are in. *)
      let may_settle = has_come || (is_unused && not (Mac.brings_up_what_is_pressed ())) in
      let is_settled = may_settle && settle shared ~give:(Active_of.give_keyboard shared.ending) pid in
      if is_settled || is_unused then ignore (Active_of.leave shared.active pid : bool) in
    List.iter (fun pid ->
        let lock = turn_of turns pid in
        (* A run that goes on uses it now. *)
        if Mutex.try_lock lock then
          Fun.protect ~finally:(fun () -> Mutex.unlock lock) (fun () -> look pid)) (Active.told shared.active)

  (* -- The app. -- *)

  let is_in_view number = Option.fold (Windows_of.find number) ~none:false ~some:Windows_of.has_arrived

  (* What has the keyboard can be a sheet in one of them, too. *)
  let is_of_its_windows run itself =
    List.exists (fun ({ number; _ } : window) -> Tree_of.belongs itself ~window:number) run.been_in

  (* The app has it in a window of the run, and not in this one. *)
  let has_its_keyboard run pid ~but_for:number =
    let is_the_runs (now, itself) =
      now <> number && is_of_its_windows run itself && not (Tree_of.belongs itself ~window:number) in
    Option.fold (Active_of.window_in_use pid) ~none:false ~some:is_the_runs

  (* Whoever has gone on to another window in the meantime keeps it there, and so does whoever has gone to that of the
     run in another space. *)
  let give_keyboard_back run ~pid ~give (number, _) =
    if has_its_keyboard run pid ~but_for:number then
      try Option.iter give (Windows_of.find number) with Ending.Over -> ()

  (* At the desktop, which is Finder's, they are in an app and in none of its windows. None comes up there. *)
  let are_at_the_desktop run pid = run.before.in_front = Some pid && not (List.is_empty (over pid))

  (* Whoever is in the app of the run has the keyboard again in the window that they see. *)
  let hand_back run ~give ({ pid; theirs; lock = _; under = _ } : turn) =
    if Mac.app_in_front () = Some pid then
      match List.find_opt (fun (number, _) -> is_in_view number) theirs with
      | Some theirs -> give_keyboard_back run ~pid ~give theirs
      (* They have closed theirs or put it into the Dock, or have come just now, and see another one. *)
      | None -> if not (are_at_the_desktop run pid) then ignore (settle run.shared ~give pid : bool)

  (* They can be in a sheet, and that comes up with the window that it hangs from. *)
  let are_in (number, itself) (turn : turn) =
    let itself = Option.value (Tree_of.window_itself itself) ~default:itself in
    let theirs = (number, itself) :: List.remove_assoc number turn.theirs in
    { turn with theirs; under = numbers (over_window number) }

  let last_of_theirs (turn : turn) =
    List.find_opt (fun (number, _) -> Option.is_some (Windows_of.find number)) turn.theirs

  let has_turn run pid = Option.fold run.turn ~none:false ~some:(fun (turn : turn) -> turn.pid = pid)

  (* -- A window. -- *)

  let aim_at run ~unchanged ({ pid; number; _ } : window) =
    let { Looks.limits; clock; ending; active; pages } = run.shared in
    { Aim_of.desk = run.desk; limits; clock; ending; active; pages; front = run.front; unchanged; pid;
      window = number; touched = run.touched; missing = run.missing; pressed = run.pressed;
      in_time = (fun () -> in_time run) }

  let aim run ~unchanged = match place run with
    | None -> Error "there is no window to do it in: open an app first"
    | Some window -> Ok (aim_at run ~unchanged window)

  let window run = match place run with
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

  let as_it_is (clock : Clock.t) in_front =
    { in_front; over_it = Option.fold in_front ~none:[] ~some:(fun pid -> numbers (over pid));
      windows = Mac.windows ~on_screen_only:false; are_writing = Hands_of.are_writing (); since = clock.now () }

  (* Only a run in front takes it, and nobody has gone on since. *)
  let has_the_screen run = run.front && Option.is_some run.turns.lent

  (* From then on it is like a run in the back. *)
  let has_lost_the_screen run = run.brought <> [] && not (has_the_screen run)

  let is_of_the_run run pid =
    List.mem_assoc pid run.started || List.mem_assoc pid run.brought
    || Option.fold (place run) ~none:false ~some:(fun (place : window) -> place.pid = pid)

  (* That run knows what its app has opened, and puts it back. *)
  let other_with run pid =
    if is_of_the_run run pid then None else List.find_opt (fun other -> is_of_the_run other pid) (others run)

  (* What they did in their own app before a run took the screen does not bring them back there. *)
  let lately run pid =
    let since = run.before.since -. longest_way_to_an_app in
    match run.brought with
    | (_, taken) :: _ when has_the_screen run && run.before.in_front = Some pid -> Float.max since taken
    | _ :: _ | [] -> since

  (* When they write, what they have pressed before that has done its work. *)
  let what_they_did ?(sure = true) ?last_shortcut run ~since =
    let pressed_since =
      if run.before.are_writing then Float.max since (run.before.since -. Hands.half_second) else since in
    Hands_of.what_they_did run.turns.hands run.shared.clock ~sure ~since ~pressed_since ~last_shortcut

  let is_by_hand run ~since = match what_they_did run ~since with
    | Went_somewhere | Wrote -> true
    | Nothing -> false

  (* What comes up now can have come of what it has done. *)
  let has_just_done_something run = run.shared.clock.now () -. snd run.did <= longest_way_to_an_app

  let took_the_screen_at run = List.fold_left (fun _ (_, at) -> at) run.began run.brought

  (* One that was not there when the run began. It comes up when it is ready, long after somebody has started it. While a
     run has the screen, a step of that one can have done so, too. *)
  let is_started_by_hand run = match List.find_opt has_the_screen run.turns.runs with
    | None -> true
    | Some in_front -> is_by_hand run ~since:(took_the_screen_at in_front)

  let was_just_asked run pid =
    Option.fold (List.assoc_opt pid run.started) ~none:false ~some:(fun since ->
        run.shared.clock.now () -. since <= longest_way_to_an_app)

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
    (* Somebody can be writing all the while. Return can open it, too. *)
    let have_gone_there () = match what_they_did run ~since:(lately run pid) with
      | Went_somewhere -> true
      | Wrote -> not (has_just_done_something run)
      | Nothing -> false in
    if is_of_the_run run pid then
      not (has_the_screen run || was_just_asked run pid || has_opened_one ()) && have_gone_there ()
    else if List.mem pid run.running then is_by_hand run ~since:(lately run pid)
    else is_started_by_hand run

  (* When they are in the app of the run. In its own windows the run has the keyboard for itself. *)
  let note_their_window run ~can_be =
    let note (turn : turn) =
      if run.front || run.before.in_front <> Some turn.pid then turn
      else match Active_of.window_in_use turn.pid with
        | Some ((number, itself) as now) when can_be number && not (is_of_its_windows run itself) ->
          are_in now turn
        | Some _ | None -> turn in
    run.turn <- Option.map note run.turn

  (* They have come to the app of the run, which takes itself for the one in front already. *)
  let bring_up_what_they_see run =
    let bring_up (turn : turn) =
      if not run.front && run.before.in_front = Some turn.pid then begin
        let theirs = List.find_opt (fun (number, _) -> is_in_view number) turn.theirs in
        bring_one_up ?theirs:(Option.map snd theirs) run.shared.clock turn.pid
      end in
    Option.iter bring_up run.turn

  (* The keyboard is in the window of the run, and they see the one on top: they have just come, or theirs is closed or
     in the Dock. At the desktop they see what lies over all of them. *)
  let note_what_they_see run ~can_be =
    let shows_no_more (number, _) = match Windows_of.find number with
      | Some window -> not (window.on_screen || Active_of.shows_in_another_space window)
      | None -> true in
    let note (turn : turn) =
      if run.front || run.before.in_front <> Some turn.pid || not (List.for_all shows_no_more turn.theirs) then turn
      else match on_top_of turn.pid with
        | Some (top, itself)
          when can_be top.number && List.is_empty (over turn.pid) && not (is_of_its_windows run itself) ->
          are_in (top.number, itself) turn
        | Some _ | None -> turn in
    run.turn <- Option.map note run.turn

  (* One that the run has put into the Dock stays there, and so do those of an app that it has hidden. *)
  let come_back run (number, itself) = match Windows_of.find number with
    | Some window when window.on_screen || Active_of.shows_in_another_space window ->
      ignore (Aim_of.bring_to_front ~itself (aim_at run ~unchanged:[] window) : (unit, string) result)
    | Some _ | None -> ()

  let is_the_runs run (window : window) = List.mem window.number (numbers run.been_in)

  (* A window comes up together with the sheet that opens in it. *)
  let is_covered run number =
    let under = Option.fold run.turn ~none:[] ~some:(fun (turn : turn) -> turn.under) in
    let covers (theirs : window) (window : window) =
      is_the_runs run window && not (List.mem window.number under)
      && Option.is_some (Tree.cut window.frame theirs.frame) in
    let is_under_one theirs = List.exists (covers theirs) (over_window number) in
    Option.fold (Windows_of.find number) ~none:false ~some:is_under_one

  (* Those of this app that have come over theirs since they went there, the one on top first. *)
  let what_has_come_over ({ pid; under; theirs = _; lock = _ } : turn) number =
    let is_new (window : window) = window.pid = pid && not (List.mem window.number under) in
    List.filter is_new (over_window number)

  (* While theirs has the keyboard, what lies over it belongs to it, as the words that an editor offers, and no app
     lists its sheets. None while the app is too busy to say so. *)
  let those_in_their_way run pid number = function
    | [] -> Some []
    | _ :: _ as over ->
      let of_them (listed, in_use) =
        let is_one (window : window) = in_use <> Some number && List.mem window.number listed in
        List.filter (fun window -> is_the_runs run window || is_one window) over in
      Option.map of_them (Result.to_option (Windows_of.listed_and_in_use ~pid))

  (* An app goes by a press before it goes by the next step of the run. What is over theirs now was not there at the
     last look, and that can be a while ago: an app that is busy keeps the run waiting for what it asks. *)
  let how_it_came run pid (window : window) = match List.assoc_opt window.number run.came with
    | Some come -> come
    | None ->
      { seen = run.shared.clock.now ();
        by_hand_since = Float.max (lately run pid) (fst run.did -. longest_way_to_a_window -. Hands.half_second);
        last_shortcut = Hands_of.last_shortcut run.turns.hands run.shared.clock;
        of_a_step = is_the_runs run window || run.before.since -. snd run.did <= longest_way_to_an_app }

  (* The window of the run comes up with what opens or closes there, too, and where a press brings it up, with each of
     the run. What they have pressed before that was for something else. *)
  let has_brought_it_up_at run =
    if Mac.brings_up_what_is_pressed () then Float.max run.changed (snd run.did) else run.changed

  let note_how_they_came run pid number over =
    let theirs = List.filter (fun (came, _) -> came = number) run.came in
    run.came <- theirs @ List.map (fun (window : window) -> window.number, how_it_came run pid window) over

  (* An app can open a window in one step and come up in the next one. What lies over theirs now is noted before this
     look takes the place of the last one: their app can have been busy in between. With whoever comes to it all of its
     windows come up. *)
  let see run =
    let in_front = Mac.app_in_front () in
    let note (turn : turn) =
      if run.before.in_front = Some turn.pid || in_front <> Some turn.pid then
        Option.iter (fun (number, _) -> note_how_they_came run turn.pid number (what_has_come_over turn number))
          (last_of_theirs turn) in
    Option.iter note run.turn;
    let now = as_it_is run.shared.clock in_front in
    let were = numbers run.before.windows in
    let new_ = List.filter (fun number -> not (List.mem number were)) (numbers now.windows) in
    let is_recent (_, seen) = now.since -. seen <= longest_way_to_an_app in
    run.opened <- List.map (fun number -> number, now.since) new_ @ List.filter is_recent run.opened;
    now

  let has_come_of_a_step run pid = function
    | [] -> false
    | top :: _ -> (how_it_came run pid top).of_a_step

  (* A step can have brought up the window that the run goes on in just as they pressed something in theirs. Whoever has
     pressed something since is there themselves. An app can also take longer than [longest_way_to_an_app] to open what
     the run waits for. That has come up since this step began or shortly before, and it is theirs if they have opened
     it. *)
  let take_from_theirs run (window : window) =
    let leave_out (turn : turn) = match List.remove_assoc window.number turn.theirs with
      | [] -> turn
      | _ :: _ as others -> { turn with theirs = others } in
    let take come ~since ~are_there =
      run.came <- (window.number, { come with by_hand_since = since; of_a_step = true })
                  :: List.remove_assoc window.number run.came;
      if not (are_there || Hands_of.have_pressed_since run.shared.clock since) then
        run.turn <- Option.map leave_out run.turn in
    match List.assoc_opt window.number run.came with
    | Some come when come.of_a_step -> take come ~since:come.seen ~are_there:false
    | Some come when come.seen >= run.step_began -. longest_way_to_an_app ->
      let since = come.seen -. longest_way_to_a_window -. Hands.half_second in
      let deed = what_they_did run ~sure:false ~last_shortcut:come.last_shortcut ~since in
      take come ~since ~are_there:(deed = Hands.Went_somewhere)
    | Some _ | None -> ()

  (* No app comes to the front by this, so it can be done as they leave theirs, and after that. Theirs has the keyboard
     then, or as soon as they are back. *)
  let lift_theirs run (number, itself) =
    let over = over_window number in
    Aim_of.try_to itself "AXRaise";
    let is_up () = List.length (over_window number) < List.length over in
    ignore (Clock.until run.shared.clock ~every:Aim.moment ~most:longest_to_come_up is_up : bool)

  (* What the run opens from there stays for the next one. *)
  let are_both_in run number =
    Option.fold (place run) ~none:false ~some:(fun (place : window) -> place.number = number)

  (* Over what has come of a step. The app is not asked what that is: it can be busy, and what hangs on their window
     comes up with it. When they are away, the app can have the keyboard in the window of the run with theirs on top,
     and would come back so. *)
  let lift_theirs_again run ({ pid; _ } as turn : turn) = match last_of_theirs turn with
    | Some ((number, itself) as theirs) when not (are_both_in run number) ->
      (match what_has_come_over turn number with
       | [] when Mac.app_in_front () <> Some pid && is_in_view number && has_its_keyboard run pid ~but_for:number ->
         Aim_of.try_to itself "AXRaise";
         true
       | _ :: _ as over when has_come_of_a_step run pid over -> lift_theirs run theirs; true
       | [] | _ :: _ -> false)
    | Some _ | None -> false

  (* An app goes on in the window that it was in last. For whoever comes back to it later that is the one on top, and
     not that of a run, as [look_after] would have seen to. *)
  let keyboards_to_give_back (shared : Looks.shared) turns =
    let of_run run =
      let give_back turn () =
        if not (lift_theirs_again run turn) then hand_back run ~give:Active_of.press_nowhere turn in
      Option.map give_back run.turn in
    let each = List.filter_map of_run (Mutex.protect turns.lock (fun () -> turns.runs)) in
    let told = Active.told shared.active in
    fun () ->
      List.iter (fun give_back -> give_back ()) each;
      List.iter (fun pid -> if Mac.app_in_front () <> Some pid then lift pid) told

  (* They have come back to the app of the run by the switcher or the Dock. All of its windows come up, and on top of
     them the one with the keyboard: that of the run, or what has come over theirs meanwhile. Any other one they have
     pressed. An app that takes itself for the one in front leaves them in their order, and the keyboard where the run
     has it. *)
  let put_theirs_on_top run ~was =
    let has_been_pressed (top : window) =
      let was_over_it = List.mem_assoc top.number run.came and is_new = List.mem_assoc top.number run.opened in
      not (is_the_runs run top || was_over_it || is_new) in
    let is_under ({ pid; _ } as turn : turn) number () =
      let over = what_has_come_over turn number in
      has_come_of_a_step run pid over && not (List.exists has_been_pressed (List.take 1 over))
      && List.for_all (fun (window : window) -> window.pid = pid) (over_window number) in
    let see_to ({ pid; _ } as turn : turn) = match last_of_theirs turn with
      | Some ((number, _) as theirs) when not run.front && run.before.in_front = Some pid && was <> Some pid ->
        let has_to_come_up =
          Clock.until run.shared.clock ~every:Aim.moment ~most:longest_to_come_up (is_under turn number) in
        if has_to_come_up then lift_theirs run theirs
        else if is_in_view number && List.is_empty (what_has_come_over turn number) then
          give_keyboard_back run ~pid ~give:(Active_of.give_keyboard run.shared.ending) theirs;
        has_to_come_up
      | Some _ | None -> false in
    Option.fold run.turn ~none:false ~some:see_to

  (* They have left the app of the run with the keyboard in its window. An app that hears of that comes back later with
     this window on top of theirs. Where a press brings it up, it would lie over the app that they have gone to. *)
  let keep_it_in_front run ~was =
    let has_it (_, itself) = is_of_its_windows run itself in
    match Option.bind (place run) (fun ({ number; _ } : window) -> Windows_of.find number) with
    | Some window when not (run.front || Mac.brings_up_what_is_pressed ()) && has_turn run window.pid
                    && was = Some window.pid && run.before.in_front <> was
                    && Option.fold (Active_of.window_in_use window.pid) ~none:false ~some:has_it ->
      let { Looks.clock; ending; active; limits = _; pages = _ } = run.shared in
      ignore (Active_of.go_to active clock ending ~part_of:window window : bool)
    | Some _ | None -> ()

  (* Somebody at the Mac is in the app that is in front now, so no run has one there any more. *)
  let follow run now =
    let was = run.before.in_front in
    run.turns.lent <- None;
    run.before <- now;
    if run.front then run.tops <- on_top ();
    bring_up_what_they_see run;
    if not (put_theirs_on_top run ~was) then begin
      note_their_window run ~can_be:(Fun.const true);
      note_what_they_see run ~can_be:(Fun.const true)
    end;
    keep_it_in_front run ~was

  let what_is_there run =
    List.sort Int.compare (numbers (Option.fold (place run) ~none:[] ~some:Windows_of.in_the_space_of))

  let look_there run =
    let now = what_is_there run in
    if not (List.equal Int.equal now run.there) then begin
      run.there <- now;
      run.changed <- run.shared.clock.now ()
    end

  let look_around run =
    look_there run;
    (* While a run has the screen, to be back in their own app is to go on, too. *)
    let were_there pid = run.before.in_front = Some pid && not (has_the_screen run) in
    let has_gone_on = Option.fold (Mac.app_in_front ()) ~none:false ~some:(fun pid ->
        not (were_there pid) && is_theirs run pid) in
    let now = see run in
    if has_gone_on then follow run now
    else begin
      run.before <- { run.before with windows = now.windows; are_writing = now.are_writing; since = now.since };
      let over = Option.fold run.turn ~none:[] ~some:(fun (turn : turn) ->
          Option.fold (last_of_theirs turn) ~none:[] ~some:(fun (number, _) ->
              numbers (what_has_come_over turn number))) in
      (* A new one can have come of a step, and so can one that lies over theirs now. *)
      let can_be number = List.mem number (known run) && not (List.mem number over) in
      note_their_window run ~can_be;
      note_what_they_see run ~can_be
    end

  (* The app that they are in as a run begins. Another run can have one in front that they have not gone to. *)
  let they_are_in run =
    let now = Mac.app_in_front () in
    Option.bind now (fun pid -> match other_with run pid with
        | Some other when other.before.in_front <> now && not (is_theirs run pid) -> other.before.in_front
        | Some _ | None -> now)

  (* The window that they are in, if it showed when the step began or has opened since. Finder is in front of the bare
     desktop with all of its windows in other spaces. In the app of a run, or of another one, the keyboard is where that
     run has it. *)
  let their_window run pid =
    let showed (number, _) =
      let was = List.find_opt (fun (window : window) -> window.number = number) run.before.windows in
      Option.fold was ~none:true ~some:(fun (window : window) -> window.on_screen) in
    let noted other = match other.turn with
      | Some turn when turn.pid = pid -> last_of_theirs turn
      | Some _ | None -> None in
    let in_use = match List.find_map noted run.turns.runs with
      | Some _ as theirs -> theirs
      | None -> Active_of.window_in_use pid in
    match in_use with
    | Some theirs when showed theirs -> Some theirs
    | Some _ | None -> None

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

  (* This app works in their window when that had to come back. The run can be on its way to it from another one. *)
  let go_on_in_its_window run pid =
    let go_on (window : window) = if window.pid = pid then ignore (keep_it_listed run window : bool) in
    Result.iter go_on (window run)

  (* They have gone to another one themselves, as to that of the run, and it is on top of the others now. Where they
     have been before, they are not by chance. *)
  let go_along run pid =
    let go ((window : window), itself) =
      let were_there (turn : turn) = List.mem_assoc window.number turn.theirs in
      if Option.fold run.turn ~none:false ~some:were_there then run.came <- List.remove_assoc window.number run.came;
      run.turn <- Option.map (are_in (window.number, itself)) run.turn in
    Option.iter go (on_top_of pid)

  (* They have pressed something in it just before the run brought its own one up over it. *)
  let have_gone_to run pid (window : window) =
    let { by_hand_since; last_shortcut; of_a_step; seen = _ } = how_it_came run pid window in
    (not of_a_step || what_they_did run ~last_shortcut ~since:by_hand_since = Hands.Went_somewhere)
    && Mac.app_in_front () = Some pid

  (* What the run has brought up over that one is not theirs. *)
  let move_to run (turn : turn) ((number, _) as theirs) =
    let now = are_in theirs turn in
    run.came <- List.remove_assoc number run.came;
    let is_the_runs over = List.mem over (numbers run.been_in) in
    run.turn <- Some { now with under = List.filter (Fun.negate is_the_runs) now.under }

  (* They have gone to what has come over their window, or it has come of what the run has done and goes back. The one
     that the run is in does so at once when it covers theirs, and any other one as soon as they write. While they only
     look on, that can wait until the turn ends: some close when they lose the keyboard, and the run can go on there. A
     shortcut that they use when it is there already is not for it: they save theirs, or go to another app. *)
  let see_to_what_has_come_over run ({ pid; _ } as turn : turn) ((number, _) as theirs) ~can_wait ~by_a_press =
    let there = what_has_come_over turn number in
    (* The next line asks the app, which can take seconds to answer. *)
    note_how_they_came run pid number there;
    match those_in_their_way run pid number there with
    | Some [] -> false
    | None -> not can_wait && lift_theirs_again run turn
    | Some (top :: below) ->
      let { by_hand_since; last_shortcut; of_a_step; seen = _ } = how_it_came run pid top in
      let is_its_own = is_the_runs run top in
      let is_brought_up_by_the_run = is_its_own && (by_a_press || run.changed >= run.before.since) in
      let has_to_go_back = not can_wait || is_covered run number in
      (* Under the one of the run there can be another one that they have just gone to. *)
      let went_to = lazy (
        let is_next (window : window) = not (is_the_runs run window) in
        match if is_its_own then List.find_opt is_next below else None with
        | Some next when (has_to_go_back || is_covered run next.number) && have_gone_to run pid next ->
          Option.map (fun itself -> next.number, itself) (listed next)
        | Some _ | None -> None) in
      let lay_over_it = numbers (over_window top.number) in
      let since = if is_its_own then Float.max by_hand_since (has_brought_it_up_at run) else by_hand_since in
      let they_did ~sure = what_they_did run ~sure ~last_shortcut ~since in
      let deed = lazy (
        let so_far = they_did ~sure:false in
        if has_to_go_back || (so_far <> Hands.Nothing && not is_its_own) then they_did ~sure:true else so_far) in
      (* To be sure takes a moment. Whoever has left by then has pressed something for that, and whoever has gone on to
         another window stays there. *)
      let have_gone_there () = Lazy.force deed = Hands.Went_somewhere && Mac.app_in_front () = Some pid in
      let have_gone_on () = List.exists (fun (window : window) ->
          window.pid = pid && not (List.mem window.number lay_over_it)) (over_window top.number) in
      (* When the run had done nothing for seconds before, it is theirs, or has come by itself. *)
      if not of_a_step || (not is_brought_up_by_the_run && have_gone_there ()) then begin
        go_along run pid;
        false
      end
      (* What takes a moment comes before the look at where they are now. *)
      else if (Option.is_some (Lazy.force went_to) || has_to_go_back
               || (not is_its_own && Lazy.force deed = Hands.Wrote))
           && not (have_gone_on ()) then begin
        Option.iter (move_to run turn) (Lazy.force went_to);
        lift_theirs run (Option.value (Lazy.force went_to) ~default:theirs);
        true
      end
      else false

  (* They are in another window of that app. What it opens takes the screen to its space, or lies over theirs in the
     same one, and so does the window that gets the keyboard when something closes or, on macOS 26, when the run takes
     it. *)
  let stay_in_their_window run ({ pid; _ } as turn : turn) ~has_taken_it =
    (* Without a colour it is on the screen for macOS, and for nobody else. *)
    let is_on_its_way (window : window) =
      window.pid = pid && window.on_screen && not (Windows_of.has_arrived window) in
    let has_slid () = not (List.exists is_on_its_way (Mac.windows ~on_screen_only:true)) in
    let has_taken_them_away () =
      run.shared.clock.now () -. run.changed <= longest_way_to_an_app
      && Result.fold (window run) ~ok:Windows_of.has_arrived ~error:(Fun.const true) in
    let wait_until holds ~most = ignore (Clock.until run.shared.clock ~every:Aim.moment ~most holds : bool) in
    let see_to ((number, _) as theirs) =
      wait_until has_slid ~most:Aim.longest_slide;
      look_there run;
      let is_put_back =
        (* They can have gone to another app in the meantime. *)
        if Mac.app_in_front () <> Some pid then false
        else if is_in_view number then
          see_to_what_has_come_over run turn theirs ~can_wait:true
            ~by_a_press:(has_taken_it && Mac.brings_up_what_is_pressed ())
        else if has_taken_them_away () || not (is_theirs run pid) then begin
          come_back run theirs;
          wait_until (fun () -> is_in_view number && List.is_empty (what_has_come_over turn number))
            ~most:longest_to_come_up;
          true
        end
        else begin
          go_along run pid;
          false
        end in
      if is_put_back then go_on_in_its_window run pid in
    Option.iter see_to (their_window run pid)

  let give_way run =
    let { in_front; over_it; windows = _; are_writing = _; since = _ } = run.before in
    let has_taken_it =
      Option.fold run.turn ~none:false ~some:(fun (turn : turn) -> Active.has_taken run.shared.active turn.pid) in
    match in_front, Mac.app_in_front () with
    | Some _, _ when run.front && not (has_lost_the_screen run) -> ()
    | Some was, Some now when was <> now ->
      if is_theirs run now then follow run (see run)
      else if Option.is_none (other_with run now) then
        (match run.turns.lent with
         | Some lent -> bring_back run lent ~window:(Active_of.window_in_use lent)
         | None ->
           bring_back run was ~window:(their_window run was);
           if has_turn run was then go_on_in_its_window run was)
    | Some was, (Some _ | None) ->
      Option.iter (fun (turn : turn) ->
          if turn.pid = was then stay_in_their_window run turn ~has_taken_it) run.turn;
      let has_come (window : window) = is_of_the_run run window.pid && not (List.mem window.number over_it) in
      let is_under () = not (List.exists has_come (over was)) in
      if not (is_under ()) then begin
        (* An app comes back with all its windows. This brings up only the one on top, in which somebody works. *)
        lift was;
        (* All windows of an app come up when it is told to come to the front, also when it is there. *)
        if not (Clock.until run.shared.clock ~every:Aim.moment ~most:longest_to_come_up is_under) then
          Aim_of.try_to_write (Mac.app was) "AXFrontmost" (Flag true)
      end
    | None, (Some _ | None) -> ()

  let asks_for_a_password pid = Option.fold (Tree_of.focused pid) ~none:false ~some:Tree_of.hides

  (* A terminal hides what is typed without such a field. So can any app in the back, which keeps nothing there: one that
     takes itself for the one in front, or one that has done so since before the run. macOS does not say whose it is. *)
  let waits_for_a_password run pid =
    let hides = Mac.hides_what_is_typed () in
    if not hides then run.hid_before <- false;
    let is_of_one_in_the_back () =
      run.hid_before || List.exists asks_for_a_password (Active.told run.shared.active) in
    hides && (asks_for_a_password pid || not (is_of_one_in_the_back ()))

  (* What comes of it can be there at once. Whoever goes on typing a password there can have left the field before the run
     looks again. *)
  let does run what =
    let from = run.shared.clock.now () in
    run.did <- from, from;
    let done_ = what () in
    run.did <- from, run.shared.clock.now ();
    if has_the_screen run then
      run.was_at_a_password <- Option.fold (Mac.app_in_front ()) ~none:false ~some:(waits_for_a_password run);
    give_way run;
    done_

  let behind_others run what =
    look_around run;
    run.step_began <- run.shared.clock.now ();
    let done_ = what () in
    give_way run;
    done_

  (* What the first part has done is put back before the rest begins with what is there. *)
  let look_again run =
    give_way run;
    look_around run

  (* -- From one app to the next. -- *)

  (* When they have gone on to another app, they find it so as they come back. *)
  let put_theirs_on_top_again run (turn : turn) =
    if Mac.app_in_front () <> Some turn.pid then ignore (lift_theirs_again run turn : bool)
    else match last_of_theirs turn with
      | Some ((number, _) as theirs) when is_in_view number && not (are_both_in run number) ->
        ignore (see_to_what_has_come_over run turn theirs ~can_wait:false ~by_a_press:false : bool)
      | Some _ | None -> ()

  let end_turn run =
    Option.iter (fun ({ pid; lock; theirs = _; under = _ } as turn : turn) ->
        (* When the worker ends before that, it is for the end of it to hand back. *)
        Fun.protect ~finally:(fun () -> run.turn <- None; Mutex.unlock lock) (fun () ->
            let { Looks.active; clock; ending; limits = _; pages = _ } = run.shared in
            if are_at_the_desktop run pid then ignore (Active_of.leave active pid : bool)
            else begin
              if not (run.front || Ending.is_over ending) then put_theirs_on_top_again run turn;
              Active_of.rest active clock pid
            end;
            Option.iter (hand_back run ~give:(Active_of.give_keyboard ending)) run.turn)) run.turn

  let take_turn run pid =
    if not (has_turn run pid) then begin
      (* It never waits for one app while it holds another. *)
      end_turn run;
      run.came <- [];
      let lock = turn_of run.turns pid and began = run.shared.clock.now () in
      let has_to_wait = not (Mutex.try_lock lock) in
      if has_to_wait then Mutex.lock lock;
      run.waited <- run.waited +. (run.shared.clock.now () -. began);
      (* Somebody can have come to the app by now, and the windows that the other run has opened in it are not new. *)
      if has_to_wait then look_around run;
      let somebody_is_there = not run.front && Mac.app_in_front () = Some pid in
      let turn = { pid; lock; theirs = []; under = [] } in
      run.turn <- Some (match if somebody_is_there then Active_of.window_in_use pid else None with
          | Some theirs -> are_in theirs turn
          | None -> turn);
      (* What another run has opened in the meantime is not new to this one, nor is what comes out of the Dock. *)
      note run;
      let away = List.filter (fun (window : window) -> not window.on_screen) (Windows_of.of_app pid).own in
      run.known <- Some (numbers away @ known run)
    end

  (* -- The screen, for a run that has it. -- *)

  (* Not in the space that shows, or under what the run has brought up. *)
  let is_out_of_sight run (top : window) =
    let is_over (window : window) = is_of_the_run run window.pid && Option.is_some (Tree.cut window.frame top.frame) in
    let rec look = function
      | (window : window) :: more -> window.number <> top.number && (is_over window || look more)
      | [] -> true in
    look (documents ())

  (* As macOS itself does over all windows, when it needs an administrator. That window does not get the keyboard while
     the app in front has it in such a field. So whoever answers without a click first writes into the app in front. *)
  let another_asks_for_a_password ~in_front =
    let over_it (window : window) =
      if window.on_screen && window.layer > 0 && window.pid <> in_front && Windows.is_big_enough window
      then Some window.pid else None in
    let over_all = List.filter_map over_it (Mac.windows ~on_screen_only:true) in
    List.exists asks_for_a_password (List.sort_uniq Int.compare over_all)

  (* While a field for a password has the keyboard in the app in front, macOS lets no other app come there that asks for
     it itself: the rest of what somebody types would go to that one. This is in an app that the run has brought up, and
     [None] when somebody is to type a password. *)
  let password_in_front run = match Mac.app_in_front () with
    | Some now when Mac.hides_what_is_typed () && List.mem_assoc now run.brought
                    (* There is no time to ask an app any more. *)
                    && not (Ending.is_over run.shared.ending)
                    && not (another_asks_for_a_password ~in_front:now) ->
      (* This comes last, because somebody can begin to type there while the others answer. *)
      Option.map (fun held -> now, held) (Option.bind (Tree_of.focused now) Typing_of.password)
    | Some _ | None -> None

  (* Since they could see what the run has brought up. *)
  let have_used_something run ~sure =
    let since = took_the_screen_at run +. Hands.half_second in
    what_they_did run ~sure ~since <> Hands.Nothing
    || Hands_of.are_far_away run.turns.hands run.shared.clock ~since

  (* When they have used nothing either, nobody types there, and they are to have their own app again. *)
  let way_past_a_password run ~theirs =
    let password = if has_the_screen run && Mac.app_in_front () <> theirs then password_in_front run else None in
    let somebody_types = Option.is_some password && have_used_something run ~sure:true in
    if somebody_types then run.was_at_a_password <- true;
    if Option.is_some password && not somebody_types then Option.map (fun theirs -> theirs, password) theirs else None

  (* As if they had gone back to it themselves. From there every other app comes up when it asks. It has taken half a
     second to be sure that they have used nothing. What they have done meanwhile macOS can tell later still, but it
     shows in the field, and another one can have the keyboard by now. *)
  let go_past_it run (theirs, password) =
    let is_there () = Mac.app_in_front () = Some theirs || Ending.is_over run.shared.ending in
    if password_in_front run = password then
      Result.iter (fun () ->
          ignore (Clock.until run.shared.clock ~every:Aim.moment ~most:longest_way_to_an_app is_there : bool))
        (Mac.go_to_app theirs)
    else run.was_at_a_password <- true

  (* There macOS lets every other app go by that asks to come to the front. It lets the next one through as soon as
     somebody has left the field, and what they type then would go to that one. So none asks until the field is gone and
     nobody has used anything. They can have left it since the last look, too. *)
  let wait_at_a_password run ~theirs ~most =
    let { Looks.clock; ending; _ } = run.shared in
    let is_there () = match Mac.app_in_front () with
      | Some now -> theirs <> Some now && not (Ending.is_over ending) && waits_for_a_password run now
      | None -> false in
    let was_there = run.was_at_a_password && Mac.app_in_front () <> theirs in
    let look () =
      if have_used_something run ~sure:false then Some Somebody
      (* To be sure takes too long then. *)
      else if Ending.is_over ending then Some Nobody
      else if is_there () then None
      else Some (if have_used_something run ~sure:true then Somebody else Nobody) in
    let who =
      if was_there || is_there () then
        Option.value (Clock.find clock ~every:Aim.moment ~most look) ~default:Nobody_so_far
      else Nobody in
    run.was_at_a_password <- who = Nobody_so_far;
    who

  (* Whoever has taken it in the meantime keeps it, also when that was some steps ago. The cursor goes first, because
     the app that was in front can take its time. The window that they were in comes last, to be the one with the
     keyboard. The next run waits for its app, or it would take this one for theirs. *)
  let give_back run ~before ~window ~cursor () =
    (* They can go on to another app while it waits to be sure. *)
    let past_a_password = way_past_a_password run ~theirs:before in
    let wait () =
      let who = wait_at_a_password run ~theirs:before ~most:longest_at_a_password in
      (* They are in that app now. A run that is stopped can look once more before it ends. *)
      if who = Somebody then run.before <- { run.before with in_front = Mac.app_in_front () };
      who in
    let at_a_password = if has_the_screen run && Option.is_none past_a_password then wait () else Nobody in
    let now = Mac.app_in_front () in
    let stays =
      has_lost_the_screen run || at_a_password = Somebody || Option.fold now ~none:false ~some:(is_theirs run) in
    (* A step of this run has brought it up, and the other runs see it for as long as the way back takes. *)
    if not stays then Option.iter (has_started run) now;
    run.turns.lent <- None;
    if not stays then begin
      Mac.place_cursor cursor;
      Option.iter (go_past_it run) past_a_password;
      (* It does not go when somebody has begun to type meanwhile. *)
      let at_a_password = if Option.is_some past_a_password then wait () else at_a_password in
      if at_a_password = Nobody then begin
        List.iter (fun ((top : window), itself) ->
            if Some top.number <> Option.map fst window && is_out_of_sight run top then
              come_back run (top.number, itself)) run.tops;
        Option.iter (bring_back ~most:longest_way_to_an_app ~window run) before
      end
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
      (* It can be for a field that they are in themselves. They can leave that one before the run comes to the front, and
         what macOS hides from then on is for the app of the run. *)
      let hides_for_one_in_the_back () =
        front && Mac.hides_what_is_typed ()
        && not (Option.fold before.in_front ~none:false ~some:asks_for_a_password) in
      let run =
        { shared; desk; turns; front; touched = Hashtbl.create 8; missing = ref None; pressed = ref None;
          known = None; been_in = []; there = []; changed = neg_infinity; turn = None; waited = 0.; brought = [];
          started = [];
          running = List.map (fun (window : window) -> window.pid) before.windows; before;
          tops = (if front then on_top () else []); opened = [];
          did = (neg_infinity, neg_infinity); step_began = shared.clock.now (); came = [];
          hid_before = hides_for_one_in_the_back (); was_at_a_password = false; longest;
          began = shared.clock.now () } in
      let they = they_are_in run in
      if they <> before.in_front then run.before <- as_it_is shared.clock they;
      Mutex.protect turns.lock (fun () ->
          (* What another run has started can have no window yet. *)
          run.running <- List.concat_map (fun other -> List.map fst other.started) turns.runs @ run.running;
          turns.runs <- run :: turns.runs;
          Condition.signal turns.one_more);
      let leave () = Mutex.protect turns.lock (fun () -> turns.runs <- others run) in
      Fun.protect ~finally:leave (fun () ->
          Fun.protect ~finally:(fun () -> end_turn run) (fun () ->
              Fun.protect ~finally:(fun () -> if front then Ending.give_back shared.ending) (fun () -> work run))) in
    if front then Mutex.protect turns.screen all else all ()

  let work_in run (window : window) =
    take_turn run window.pid;
    Pages_of.ask run.shared.pages run.shared.clock window;
    run.been_in <- window :: run.been_in;
    take_from_theirs run window;
    run.there <- what_is_there run;
    let aim = aim_at run ~unchanged:[] window in
    if has_the_screen run then look_around run;
    let* () = if has_lost_the_screen run then Aim_of.still_in_front aim else Ok () in
    if run.front then borrow_the_screen run window.pid;
    let (_ : bool) = get_it_listed run window in
    if not run.front then Ok ()
    else begin
      let at_a_password =
        if Mac.app_in_front () = Some window.pid then Nobody
        else begin
          let theirs = run.before.in_front in
          Option.iter (go_past_it run) (way_past_a_password run ~theirs);
          wait_at_a_password run ~theirs ~most:longest_way_to_an_app
        end in
      (* They are in that app now, also when they have left the field. *)
      if at_a_password = Somebody then follow run (see run);
      match at_a_password with
      | Nobody -> Aim_of.bring_to_front aim
      | Somebody | Nobody_so_far ->
        Error "the app in front waits for a password, and somebody at the Mac can be typing it: no other one comes up"
    end
end
