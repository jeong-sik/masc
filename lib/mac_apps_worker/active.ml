open Mac_apps.Mac_port

type told = { window : int; used : float }  (* the window that the app was told of, and when it was used last *)

type t = {
  told : (int, told) Hashtbl.t;
  taken : (int, unit) Hashtbl.t;  (* the apps in which a run has taken the keyboard, until somebody asks *)
  lock : Mutex.t;
  one_more : Condition.t;
}

let create () =
  { told = Hashtbl.create 8; taken = Hashtbl.create 8; lock = Mutex.create (); one_more = Condition.create () }

(* Most Keepers go on much sooner. *)
let while_ = 60.

(* Nobody types as soon as that after they have come to an app. *)
let glance = 0.05

let longest_to_notice = 0.5
let moment = 0.03

let told active = Mutex.protect active.lock (fun () -> List.of_seq (Hashtbl.to_seq_keys active.told))

let until_told active =
  Mutex.protect active.lock (fun () ->
      while Hashtbl.length active.told = 0 do Condition.wait active.one_more active.lock done)

let is_unused active (clock : Clock.t) pid =
  let is_old { used; window = _ } = used +. while_ <= clock.now () in
  Option.fold (Mutex.protect active.lock (fun () -> Hashtbl.find_opt active.told pid)) ~none:false ~some:is_old

let has_taken active pid =
  Mutex.protect active.lock (fun () ->
      let has = Hashtbl.mem active.taken pid in
      Hashtbl.remove active.taken pid;
      has)

(* In no window and on no screen. *)
let nowhere = { x = -10_000.; y = -10_000. }

(* CGWindowLevel.h: kCGPopUpMenuWindowLevel. *)
let level_of_menus = 101

module Make (Mac : S) = struct
  module Windows_of = Windows.Make (Mac)

  let ask pid name kind = Value.only kind (Mac.read (Mac.app pid) [ name ])

  let says_so pid = ask pid "AXFrontmost" Value.flag = Some true

  let window_in_use pid =
    Option.bind (ask pid "AXFocusedWindow" Value.element) (fun itself ->
        Option.map (fun number -> number, itself) (Mac.window_of itself))

  let focused_window pid = Option.map fst (window_in_use pid)

  (* When a popover has the keyboard, the app names the window below it, and only what is in the popover tells that. *)
  let has_the_keyboard ({ pid; number; _ } : window) =
    focused_window pid = Some number
    || Option.bind (ask pid "AXFocusedUIElement" Value.element) Mac.window_of = Some number

  (* A window in the Dock cannot have the keyboard, nor can any of a hidden app. *)
  let shows_in_another_space ({ pid; number; _ } as window : window) =
    let is_in_the_dock window = Value.only Value.flag (Mac.read window [ "AXMinimized" ]) = Some true in
    let itself () = List.assoc_opt number (Result.value (Windows_of.elements ~pid) ~default:[]) in
    Windows_of.is_in_a_space window && ask pid "AXHidden" Value.flag <> Some true
    && not (Option.fold (itself ()) ~none:false ~some:is_in_the_dock)

  let shows_a_menu pid =
    List.exists (fun (window : window) -> window.pid = pid && window.layer = level_of_menus)
      (Mac.windows ~on_screen_only:true)

  (* The first press in a window without the keyboard does nothing but take it there. This one is on nothing, so that
     the next one is not the first. *)
  let press_nowhere ({ pid; number; _ } : window) =
    let press motion =
      Mac.mouse (In_the_back { pid; window = number }) motion ~on_screen:nowhere ~in_window:nowhere ~clicks:1 [] in
    let (_ : bool) = press (Down Left) && press (Up Left) in
    ()

  let give_keyboard ending window = Ending.movement ending (fun () -> press_nowhere window)

  let go_to active (clock : Clock.t) ending ~part_of ({ pid; number; on_screen; _ } as window : window) =
    (* An open menu has the keyboard, and any press beside it would close it. *)
    let has_it knows = shows_a_menu pid || (knows && has_the_keyboard window) in
    let take_it knows =
      Mutex.protect active.lock (fun () ->
          Hashtbl.replace active.taken pid ();
          if not knows then begin
            Hashtbl.replace active.told pid { window = number; used = clock.now () };
            Condition.signal active.one_more
          end);
      Ending.movement ending (fun () ->
          if not knows then Mac.tell_active ~pid ~window:number true;
          press_nowhere window);
      let hears = Clock.until clock ~every:moment ~most:longest_to_notice (fun () -> says_so pid) in
      (* The app takes the press after the news. *)
      clock.sleep moment;
      hears in
    (on_screen || shows_in_another_space part_of) && (let knows = says_so pid in has_it knows || take_it knows)

  let rest active (clock : Clock.t) pid =
    let now = clock.now () in
    Mutex.protect active.lock (fun () ->
        Option.iter (fun told -> Hashtbl.replace active.told pid { told with used = now })
          (Hashtbl.find_opt active.told pid))

  let leave active pid =
    let told = Mutex.protect active.lock (fun () ->
        let told = Hashtbl.find_opt active.told pid in
        Hashtbl.remove active.told pid;
        told) in
    match told with
    | Some { window; used = _ } when Mac.app_in_front () <> Some pid -> Mac.tell_active ~pid ~window false; true
    | Some _ | None -> false

  let leave_all active = List.iter (fun pid -> ignore (leave active pid : bool)) (told active)
end
