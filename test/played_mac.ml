(* A Mac that the tests play: apps, their windows, the elements in them, and a record of the input that they get.
   Time passes only while somebody sleeps, and what is to happen later happens then. *)

open Mac_apps.Mac_port

type element = {
  id : int;
  window : int option;
  mutable has : (string * element value) list;
  mutable takes : string list;  (* attributes that can be written *)
  mutable keeps : (string -> element value -> unit) option;  (* does this with them, in place of having them at once *)
  mutable does : (string * (unit -> (unit, trouble) result)) list;
  mutable gone : bool;
}

type input =
  | Mouse of { towards : towards; motion : motion; on_screen : point; in_window : point; clicks : int; held : modifier list }
  | Wheel of { towards : towards; on_screen : point; right : int; down : int }
  | Key of { towards : towards; code : int; text : string; held : modifier list }  (* going down *)

type app = {
  pid : int;
  name : string;
  bundle : string;
  itself : element;
  mutable hears : bool;  (* it minds when it is told that it is in front *)
  mutable active : bool;  (* it takes itself for the app in front *)
  mutable main : int option;  (* the window that it says has the keyboard *)
  mutable key : bool;  (* and that has it indeed *)
  mutable carets : (int * element) list;  (* by the window that they are in *)
}

let ids = ref 0

let element ?window ?(takes = []) ?(does = []) role has =
  incr ids;
  { id = !ids; window; has = ("AXRole", Text role) :: has; takes; keeps = None; does; gone = false }

let get it name = Option.value (List.assoc_opt name it.has) ~default:Nothing
let set it name value = it.has <- (name, value) :: List.remove_assoc name it.has
let elements them = Many (Array.of_list (List.map (fun it -> Element it) them))
let inside it = match get it "AXChildren" with
  | Many them -> List.filter_map (function Element it -> Some it | _ -> None) (Array.to_list them)
  | _ -> []
let add parent child =
  set child "AXParent" (Element parent);
  set parent "AXChildren" (elements (inside parent @ [ child ]))

let at left top wide high = [ "AXPosition", Place { x = left; y = top }; "AXSize", Extent { width = wide; height = high } ]
let frame_of it = match get it "AXPosition", get it "AXSize" with
  | Place { x; y }, Extent { width; height } -> Some { left = x; top = y; wide = width; high = height }
  | _ -> None

let holds = Mac_apps_worker.Tree.holds

(* A letter for each key, from the one with the number 0 on, and a blank for one that writes nothing here. *)
let keys ?with_command alone =
  let written text =
    let rec from at =
      if at = String.length text then []
      else
        let length = Uchar.utf_decode_length (String.get_utf_8_uchar text at) in
        String.trim (String.sub text at length) :: from (at + length) in
    from 0 in
  List.map2 (fun alone with_command -> { alone; with_command }) (written alone)
    (written (Option.value with_command ~default:alone))

let american = keys "asdfhgzxcv bqweryt123465=97-80]ou[ip lj'k;\\,/nm.  `"

module Make () = struct
  type nonrec element = element
  type lens = int

  (* -- What there is. -- *)

  let time = ref 0.
  let later : (float * (unit -> unit)) list ref = ref []
  let apps : app list ref = ref []
  let shown : (window * element) list ref = ref []  (* from the front to the back *)
  let front = ref 0
  let pointer = ref { x = 5.; y = 5. }
  let sent : input list ref = ref []
  let is_a_mac = ref true and may_look = ref true and may_use = ref true
  let screen_is = ref Awake
  let no_picture : string option ref = ref None  (* why macOS takes none *)
  let on_disk : installed list ref = ref []
  let links : (string * string) list ref = ref []  (* paths, and where they lead *)
  let nothing_at : string list ref = ref []
  let put_away : int list ref = ref []  (* windows that are in no space *)
  let listed_too : element list ref = ref []  (* in place of a window that its app does not tell of *)
  let without_colour : int list ref = ref []  (* on the screen for macOS, and for nobody else *)
  let spaces = ref (1, 2)  (* the one that shows, or comes, and the other one *)
  let in_the_other_space : int list ref = ref []
  let second_display : frame option ref = ref None  (* beside the first one, with a space of its own *)
  let of_the_second_display = 3
  let follows_apps = ref true  (* to the space of the one that comes to the front: people can turn that off *)
  let sliding_takes = ref 0.  (* seconds, from one space to the other *)
  let slides_until = ref 0.
  let names_the_caret = ref true  (* Safari does not, while its window is in the other space *)
  let hangs : int list ref = ref []  (* apps that do not say what is where *)
  let edge = ref { x = infinity; y = infinity }  (* of the screen, and the cursor goes no further *)
  let takes_text_after = ref 0.  (* seconds *)
  let starts : (string -> string option -> int) ref = ref (fun _ _ -> 0)
  let on_press : (point -> unit) ref = ref ignore
  let on_front : (int -> unit) ref = ref ignore  (* another app comes to the front *)
  let on_news : (int -> unit) ref = ref ignore  (* this one is told that it is in front *)
  let on_write : (element -> string -> (unit, trouble) result) ref = ref (fun _ _ -> Ok ())
  let on_ask : (element -> unit) ref = ref ignore  (* an app is asked what is at a place, and this is *)
  let says_is_there : (point -> element option -> element option) ref = ref (fun _ there -> there)
  let omits_enabled_in_bulk = ref false
  let enabled_error : trouble option ref = ref None
  let reading_takes = ref 0.  (* seconds, for each element *)
  let busy : (int * float) option ref = ref None  (* this app answers nothing until then *)
  let answers_all_the_same : (element -> bool) ref = ref (Fun.const false)  (* as a page does, for its app *)
  let longest_answer = 2.
  let grey : (window -> int -> int -> char) ref = ref (fun _ _ _ -> 'g')
  let drawing = ref 0  (* another picture for another number *)
  let weight = ref 0  (* bytes that every picture has more *)
  let on_wheel : (right:int -> down:int -> unit) ref = ref (fun ~right:_ ~down:_ -> ())
  let text_is_at : (element -> frame option) ref = ref (Fun.const None)  (* what an app says of a text *)
  let on_sleep : (unit -> unit) ref = ref ignore
  let on_command : (unit -> unit) ref = ref ignore  (* the key goes down alone, and menus look at their items *)
  let on_key : (code:int -> text:string -> modifier list -> unit) ref = ref (fun ~code:_ ~text:_ _ -> ())
  let has_keys = ref american
  let presses : float list ref = ref []  (* when somebody at the Mac pressed something, the last time first *)
  let letters : float list ref = ref []  (* and when they wrote *)
  let from_afar : float list ref = ref []  (* and when somebody wrote on another computer that shows this one *)
  let last_key = ref neg_infinity  (* of the worker, which goes the same way *)
  let at_a_shortcut = ref false  (* they hold Command, Option or Control *)
  let is_macos_26 = ref false
  let unheard = ref 0  (* so many times that an app is to come to the front, macOS lets it go by *)
  let hides_all : int option ref = ref None  (* this app hides all that is typed in it, as a terminal can *)
  let holds_the_front = ref false  (* the app in front, for the next one that opens *)
  let arrives = ref false  (* the press that goes on *)
  let caret_stays = ref false  (* whatever is pressed *)

  let after seconds what = later := !later @ [ !time +. seconds, what ]
  let by_hand () = presses := !time :: !presses
  let writes () = letters := !time :: !letters

  (* As with Command and Tab. What it is for happens when the first one goes up. *)
  let by_a_shortcut what =
    at_a_shortcut := true;
    writes ();
    after 0.15 (fun () -> at_a_shortcut := false; what ())

  let pass seconds =
    let until = !time +. seconds in
    let rec go () =
      match List.stable_sort (fun (one, _) (other, _) -> Float.compare one other) !later with
      | (when_, what) :: more when when_ <= until -> later := more; time := Float.max !time when_; what (); go ()
      | _ -> time := Float.max !time until in
    go ()

  let sleep seconds = !on_sleep (); pass seconds

  let clock = { Mac_apps_worker.Clock.now = (fun () -> !time); sleep }

  let new_app ~pid ?(bundle = "") name =
    let is_first = !front = 0 in
    let app = { pid; name; bundle; itself = element "AXApplication" []; hears = true; active = is_first; main = None;
                key = is_first; carets = [] } in
    apps := !apps @ [ app ];
    if is_first then front := pid;
    app

  (* From the front to the back. What belongs to the desktop, as its picture does, lies under all windows. *)
  let put them =
    let is_of_the_desktop ((window : window), _) = window.layer < 0 in
    let below, windows = List.partition is_of_the_desktop them in
    shown := windows @ below

  (* Comes up before the others of its app, and before all of them when the app is in front. *)
  let window app ~number ?(title = "") ?(layer = 0) ?(on_screen = true) ?(role = "AXWindow") (frame : frame) children =
    let listed = role = "AXWindow" in
    let itself = element ~window:number role
        (("AXTitle", Text title) :: at frame.left frame.top frame.wide frame.high) in
    List.iter (add itself) children;
    if listed then add app.itself itself;
    let window = { number; pid = app.pid; layer; on_screen; app = app.name; title; frame } in
    let ours, theirs = List.partition (fun ((other : window), _) -> other.pid = app.pid) !shown in
    put (if !front = app.pid then (window, itself) :: ours @ theirs else theirs @ ((window, itself) :: ours));
    if app.active then begin
      app.main <- Some number;
      app.key <- true
    end;
    itself

  let change number change =
    shown := List.map (fun ((window : window), it) -> (if window.number = number then change window else window), it) !shown

  let app_of pid = List.find_opt (fun app -> app.pid = pid) !apps
  let itself pid = match app_of pid with Some app -> app.itself | None -> { (element "" []) with gone = true }
  let with_number number = List.find (fun ((window : window), _) -> window.number = number) !shown
  let is_shown number = List.exists (fun ((window : window), _) -> window.number = number) !shown

  (* One that it has closed is not it any more, also when it keeps that. *)
  let main_window app =
    let is_open ((window : window), _) = window.pid = app.pid && not (List.mem window.number !put_away) in
    let open_ = List.map (fun ((window : window), _) -> window.number) (List.filter is_open !shown) in
    match app.main with
    | Some number when List.mem number open_ -> Some number
    | Some _ | None -> List.nth_opt open_ 0

  let rec window_of it = match it.window, get it "AXParent" with
    | (Some _ as number), _ -> number
    | None, Element parent -> window_of parent
    | None, _ -> None

  (* A sheet comes up with the window that it hangs from, and has the keyboard as long as it is there. The one on top
     comes first, and can hang from another one. *)
  let with_its_sheets number =
    let rec hangs_from ((window : window), it) = match get it "AXRole", get it "AXParent" with
      | Text "AXSheet", Element parent ->
        Option.fold (window_of parent) ~none:window.number ~some:(fun under -> hangs_from (with_number under))
      | _, _ -> window.number in
    let from = hangs_from (with_number number) in
    List.partition (fun shown -> hangs_from shown = from) !shown

  let first_of them = (fst (List.hd them) : window).number

  (* What is typed in this window goes there. *)
  let put_caret it =
    let in_window number =
      let ({ pid; _ } : window), _ = with_number number in
      Option.iter (fun app ->
          app.carets <- (number, it) :: List.remove_assoc number app.carets;
          if not app.key then app.main <- Some number) (app_of pid) in
    if not !caret_stays then Option.iter in_window (window_of it)

  let no_longer_listed number =
    let ({ pid; _ } : window), it = with_number number in
    let app = itself pid in
    set app "AXChildren" (elements (List.filter (fun other -> other.id <> it.id) (inside app)))

  let close number =
    no_longer_listed number;
    in_the_other_space := List.filter (fun other -> other <> number) !in_the_other_space;
    (snd (with_number number)).gone <- true;
    shown := List.filter (fun ((window : window), _) -> window.number <> number) !shown

  (* An app can keep a window that it closes, and show the same one later. *)
  let close_and_keep number =
    no_longer_listed number;
    put_away := number :: !put_away;
    change number (fun window -> { window with on_screen = false })

  let show_again number =
    let ({ pid; _ } : window), it = with_number number in
    if get it "AXRole" = Text "AXWindow" then add (itself pid) it;
    put_away := List.filter (fun other -> other <> number) !put_away;
    change number (fun window -> { window with on_screen = true })

  (* As when it fills the screen and somebody goes on to another app. *)
  let goes_to_another_space number =
    no_longer_listed number;
    in_the_other_space := number :: !in_the_other_space;
    change number (fun window -> { window with on_screen = false })

  let is_on_the_second_display (window : window) =
    let is_on display = holds display (Mac_apps_worker.Tree.middle window.frame) in
    Option.fold !second_display ~none:false ~some:is_on

  (* It comes with its windows, and those of this one go with it. *)
  let turn_to_the_other_space () =
    let come = !in_the_other_space in
    let go = List.filter (fun ((window : window), _) -> window.on_screen && not (is_on_the_second_display window)) !shown in
    spaces := (snd !spaces, fst !spaces);
    in_the_other_space := [];
    List.iter (fun ((window : window), _) -> goes_to_another_space window.number) go;
    List.iter show_again come;
    slides_until := !time +. !sliding_takes

  let input () = List.rev !sent

  (* -- What macOS says and does. -- *)

  let same one other = one.id = other.id
  let hash it = it.id
  let start () = !is_a_mac
  let may_record () = !may_look
  let may_control () = !may_use
  let holder () = Some "Ghostty"
  let screen () = !screen_is
  let displays () = { left = 0.; top = 0.; wide = !edge.x; high = !edge.y } :: Option.to_list !second_display

  let windows ~on_screen_only =
    let is_told (window : window) =
      window.on_screen || not on_screen_only || List.mem window.number !without_colour in
    List.filter is_told (List.map fst !shown)

  let numbered number = List.find_opt (fun (window : window) -> window.number = number) (List.map fst !shown)
  let is_sliding () = !time < !slides_until
  let spaces_of number =
    if List.mem number !put_away then Some []
    else if Option.fold (numbered number) ~none:false ~some:is_on_the_second_display then Some [ of_the_second_display ]
    else Some [ (if List.mem number !in_the_other_space then snd else fst) !spaces ]
  let spaces_shown () =
    (if is_sliding () then snd else fst) !spaces
    :: (if Option.is_some !second_display then [ of_the_second_display ] else [])
  let app_in_front () = Some !front

  (* macOS counts them in half seconds. *)
  let last_used () =
    let began at = Float.of_int (Float.to_int (at *. 2.)) /. 2. in
    let is_told at = began at +. 0.5 <= !time in
    let ago them = Option.fold (List.find_opt is_told them) ~none:infinity ~some:(fun at -> !time -. began at) in
    let from_afar = ago !from_afar in
    { mouse = ago !presses; keys = ago !letters;
      from_afar = (if !time -. from_afar > !last_key then from_afar else infinity) }

  let holds_a_shortcut () = !at_a_shortcut

  let brings_up_what_is_pressed () = !is_macos_26

  let program pid = Option.map (fun app -> { bundle = app.bundle; path = "/Applications/" ^ app.name ^ ".app" }) (app_of pid)
  let real_path path =
    if List.mem path !nothing_at then None else Some (Option.value (List.assoc_opt path !links) ~default:path)
  let installed () = !on_disk
  let with_bundle bundle =
    Option.bind (List.find_opt (fun app -> app.bundle = bundle) !apps) (fun app ->
        Option.map (fun (program : program) -> program.path) (program app.pid))
  let launch ~app ~file = match !starts app file with 0 -> Error "no such app" | pid -> Ok pid

  let lens number =
    if List.exists (fun (window : window) -> window.number = number) (windows ~on_screen_only:false) then Ok number
    else Error "there is no such window"
  let sharpness _ = Ok 2.

  let of_number number = List.find (fun (window : window) -> window.number = number) (windows ~on_screen_only:false)

  let picture number ({ left; top; wide; high } : frame) ~width ~height =
    match !no_picture with
    | Some why -> Error why
    | None when not !may_look -> Error "not allowed"
    | None ->
      let (_ : window) = of_number number in
      Ok (Printf.sprintf "picture %d of window %d, %gx%g from %g,%g as %dx%d%s" !drawing number wide high left top width
            height (String.make !weight ' '))

  let glimpse number _ ~width ~height =
    if not !may_look then Error "not allowed"
    else
      let window = of_number number in
      Ok (String.init (width * height) (fun at -> !grey window (at mod width) (at / width)))

  let app_with it = List.find_opt (fun app -> app.itself.id = it.id) !apps
  let app = itself
  let is_a_window it = get it "AXRole" = Text "AXWindow"

  let rec listed_window it =
    if is_a_window it then Element it
    else match get it "AXParent" with Element parent -> listed_window parent | _ -> Nothing

  (* macOS tells a text with its letters whole, and of a password only how many it has. While there is none, Safari
     tells the hint. *)
  let masked_value text =
    let masked = Buffer.create (String.length text) in
    let rec next at =
      if at = String.length text then Buffer.contents masked
      else
        let decoded = String.get_utf_8_uchar text at in
        let width = Uchar.utf_16_byte_length (Uchar.utf_decode_uchar decoded) / 2 in
        for _ = 1 to width do Buffer.add_string masked "\u{F79A}" done;
        next (at + Uchar.utf_decode_length decoded)
    in
    next 0

  let told it name = match get it name with
    | Text text when name = "AXValue" && get it "AXSubrole" = Text "AXSecureTextField"
                     && get it "AXPlaceholderValue" <> Text text ->
      Text (masked_value text)
    | Text text -> Text (Uunf_string.normalize_utf_8 `NFC text)
    | value -> value

  let app_that_has it = match app_with it with
    | Some app -> Some app.pid
    | None -> Option.map (fun (window : window) -> window.pid) (Option.bind (window_of it) numbered)

  let is_busy_for it = match !busy with
    | Some (pid, until) when app_that_has it = Some pid && not (!answers_all_the_same it) ->
      Float.max 0. (until -. !time)
    | Some _ | None -> 0.

  let read it names =
    let silence = is_busy_for it in
    (* The others go on as long as this one says nothing. *)
    if silence > 0. then pass (Float.min silence longest_answer);
    time := !time +. !reading_takes;
    if it.gone then Error Gone
    else if silence > longest_answer then Error No_answer
    else match !enabled_error with
    | Some trouble when names = [ "AXEnabled" ] -> Error trouble
    | Some _ | None ->
      let one name = match app_with it, name with
        | _, "AXEnabled" when !omits_enabled_in_bulk && List.length names > 1 -> Nothing
        | Some _, "AXWindows" -> elements (!listed_too @ List.filter is_a_window (inside it))
        | Some app, "AXFrontmost" -> Flag app.active
        | Some app, "AXMainWindow" ->
          Option.fold (main_window app) ~none:Nothing ~some:(fun number -> listed_window (snd (with_number number)))
        (* A sheet is named itself when it has the keyboard, and of anything else the window that it hangs from. *)
        | Some app, "AXFocusedWindow" ->
          Option.fold (main_window app) ~none:Nothing ~some:(fun number ->
              let it = snd (with_number number) in
              if get it "AXRole" = Text "AXSheet" then Element it else listed_window it)
        (* As Safari has it. *)
        | Some _, "AXFocusedUIElement" when List.length names > 1 || not !names_the_caret -> Nothing
        | Some app, "AXFocusedUIElement" ->
          let caret = Option.bind (main_window app) (fun number -> List.assoc_opt number app.carets) in
          Option.fold caret ~none:Nothing ~some:(fun it -> Element it)
        | Some _, _ | None, _ -> told it name in
      Ok (List.map one names)

  let text_in _ ~from:_ ~length:_ = Error Not_offered
  let place_of_text it ~from:_ ~length:_ = Option.to_result (!text_is_at it) ~none:Not_offered
  let actions it = Ok (List.map fst it.does)

  (* Over the others of its app, and over all of them when the app is in front. That one also takes the keyboard there,
     and macOS goes to its space. *)
  let raise_window ?(over_all = false) number =
    let it, others = with_its_sheets number in
    let ({ pid; _ } : window), _ = List.hd it in
    let is_in_front = !front = pid in
    let rec put_in = function
      | ((other : window), _) :: _ as below
        when other.pid = pid || ((is_in_front || over_all) && other.layer = 0) -> it @ below
      | over :: below -> over :: put_in below
      | [] -> it in
    put (put_in others);
    if is_in_front then begin
      Option.iter (fun app -> app.main <- Some (first_of it); app.key <- true) (app_of pid);
      if !follows_apps && List.mem number !in_the_other_space then turn_to_the_other_space ()
    end

  let perform it action =
    if it.gone then Error Gone
    else match List.assoc_opt action it.does, it.window with
      | Some what, _ -> what ()
      | None, Some number when action = "AXRaise" && is_a_window it ->
        raise_window number;
        (* In the back, too, the app works in that one from then on. *)
        Option.iter (fun app -> app.main <- Some (first_of (fst (with_its_sheets number))))
          (app_of (fst (with_number number)).pid);
        Ok ()
      | None, (Some _ | None) -> Error Not_offered

  let may_write it name = List.mem name it.takes

  (* What is written over a selection takes its place, and the caret stands behind it. *)
  let write_over it text =
    match get it "AXValue", get it "AXSelectedTextRange" with
    | Text whole, Span (from, length) ->
      let from = min from (String.length whole) in
      let past = min (from + length) (String.length whole) in
      let now = String.sub whole 0 from ^ text ^ String.sub whole past (String.length whole - past) in
      set it "AXValue" (Text now);
      set it "AXNumberOfCharacters" (Number (Float.of_int (String.length now)));
      set it "AXSelectedTextRange" (Span (from + String.length text, 0))
    | _ -> ()

  (* An app that hears of it has the window that it works in on top, and only that one comes up when somebody opens it.
     One that takes itself for the app in front already leaves its windows in their order, and when somebody opens it,
     under those of other apps, too. *)
  let bring_up ?(its_windows_come = true) pid =
    let is_another = !front <> pid in
    let has_known = Option.fold (app_of pid) ~none:true ~some:(fun app -> app.active) in
    if is_another then begin
      Option.iter (fun app -> app.active <- false; app.key <- false) (app_of !front);
      Option.iter (fun app -> app.active <- true; app.main <- main_window app; app.key <- true) (app_of pid)
    end;
    front := pid;
    let floats ((window : window), _) = window.layer > 0 && window.pid <> pid in
    let floating, others = List.partition floats !shown in
    let ours, theirs = List.partition (fun ((window : window), _) -> window.pid = pid) others in
    let works_in = if has_known then None else Option.bind (app_of pid) main_window in
    let come_first = Option.fold works_in ~none:[] ~some:(fun number -> fst (with_its_sheets number)) in
    let is_first ((window : window), _) =
      List.exists (fun ((first : window), _) -> first.number = window.number) come_first in
    let first, more = List.partition is_first ours in
    put (floating @ first @ (if its_windows_come then more @ theirs else List.filter (Fun.negate is_first) others));
    (* macOS stays where the app has a window, whichever one it works in. *)
    let has_one_here = List.exists (fun ((window : window), _) -> window.pid = pid && window.on_screen) !shown in
    let is_there number = List.mem number !in_the_other_space in
    let works_there = Option.fold (Option.bind (app_of pid) main_window) ~none:false ~some:is_there in
    if !follows_apps && works_there && not has_one_here then turn_to_the_other_space ();
    if is_another then !on_front pid

  let asks_for_a_password app =
    let caret = Option.bind (main_window app) (fun number -> List.assoc_opt number app.carets) in
    let is_for_it it = get it "AXSubrole" = Text "AXSecureTextField" in
    app.active && (!hides_all = Some app.pid || Option.fold caret ~none:false ~some:is_for_it)

  (* Also for an app in the back that takes itself for the one in front. *)
  let hides_what_is_typed () = List.exists asks_for_a_password !apps

  let go_to_app pid = if Option.is_none (app_of pid) then Error Gone else Ok (bring_up pid)

  let write it name value =
    if it.gone then Error Gone
    else match app_with it, name, value with
      | Some _, "AXFrontmost", Flag true when !unheard > 0 -> decr unheard; Ok ()
      (* Nor does any app come up that asks for it itself while the one in front asks for a password. *)
      | Some app, "AXFrontmost", Flag true
        when app.pid <> !front && Option.fold (app_of !front) ~none:false ~some:asks_for_a_password -> Ok ()
      | Some app, "AXFrontmost", Flag true ->
        holds_the_front := !front = app.pid;
        bring_up app.pid;
        Ok ()
      | None, "AXSelectedText", Text text when may_write it name && Option.is_none it.keeps ->
        if !takes_text_after = 0. then write_over it text else after !takes_text_after (fun () -> write_over it text);
        Ok ()
      | _, _, _ when may_write it name ->
        let have () = match it.keeps with
          | Some keep -> keep name value
          | None ->
            set it name value;
            if (name, value) = ("AXFocused", Flag true) then put_caret it in
        Result.map have (!on_write it name)
      | _, _, _ -> Error Not_offered

  (* Of two in the same place the last one lies on top. *)
  let rec deepest spot it =
    let there = List.find_map (deepest spot) (List.rev (inside it)) in
    match there, frame_of it with
    | Some _, _ -> there
    | None, Some frame when holds frame spot -> Some it
    | None, _ -> None

  let there it spot =
    let mine ((window : window), _) = Option.fold (app_with it) ~none:false ~some:(fun app -> app.pid = window.pid) in
    List.find_map (fun (_, root) -> deepest spot root) (List.filter mine !shown)

  let under it spot =
    let there = there it spot in
    Option.iter !on_ask there;
    Option.to_result (!says_is_there spot there) ~none:Not_offered

  let taker spot =
    match List.find_opt (fun (window : window) -> holds window.frame spot) (windows ~on_screen_only:true) with
    | Some window when not (List.mem window.pid !hangs) -> Some window.pid
    | Some _ | None -> None

  (* -- Input. -- *)

  let send it = sent := it :: !sent

  let tell_active ~pid ~window:_ active =
    Option.iter (fun app ->
        if app.hears then begin
          app.active <- active;
          app.key <- false;
          if active then !on_news pid
        end) (app_of pid)

  (* An app takes a press with the left button for one on a thing only in the window with its keyboard. In another one
     the press does nothing but take the keyboard there, and only the app in front does that much. A sheet that hangs
     there has the keyboard. *)
  let begins_in ~pid number =
    Option.fold (app_of pid) ~none:false ~some:(fun app ->
        let has_it = app.active && app.key && main_window app = Some number in
        if app.active then begin
          if !is_macos_26 && not has_it then raise_window ~over_all:true number;
          app.main <- Some (first_of (fst (with_its_sheets number)));
          app.key <- true
        end;
        has_it)

  let is_in number spot = holds (fst (with_number number)).frame spot

  (* A press on the text in a field is one on the field. *)
  let rec field_of it = match get it "AXRole", get it "AXParent" with
    | (Text "AXTextArea" | Text "AXTextField"), _ when may_write it "AXFocused" -> Some it
    | Text "AXStaticText", Element parent -> field_of parent
    | _, _ -> None

  let mouse towards motion ~on_screen ~in_window ~clicks held =
    (match towards, motion with
     | In_front, _ ->
       arrives := not (is_sliding ());
       pointer := { x = Float.min on_screen.x !edge.x; y = Float.min on_screen.y !edge.y }
     | In_the_back { pid; window }, Down Left -> arrives := begins_in ~pid window && is_in window on_screen
     | In_the_back _, (Up Left | Drag Left) -> ()
     | In_the_back { pid = _; window }, (Down (Right | Middle) | Up (Right | Middle) | Drag (Right | Middle) | Move) ->
       arrives := is_in window on_screen);
    if !arrives then begin
      send (Mouse { towards; motion; on_screen; in_window; clicks; held });
      match motion with
      | Down Left ->
        let pressed = match towards with
          | In_front -> there (itself !front) on_screen
          | In_the_back { pid = _; window } -> deepest on_screen (snd (with_number window)) in
        Option.iter (fun field -> match field.keeps with
            | Some keep -> keep "AXFocused" (Flag true)
            | None -> put_caret field) (Option.bind pressed field_of)
      | Up Left -> !on_press on_screen
      | Up (Right | Middle) | Down (Right | Middle) | Move | Drag _ -> ()
    end;
    true

  let wheel towards ~on_screen ~in_window:_ ~right ~down _ =
    send (Wheel { towards; on_screen; right; down });
    !on_wheel ~right ~down;
    true

  let keyboard () = !has_keys

  let key towards ~code ~text ~pressed held =
    if pressed then
      if code = Mac_apps_worker.Keys.command then !on_command ()
      else if not (towards = In_front && is_sliding ()) then begin
        if towards = In_front then last_key := !time;
        send (Key { towards; code; text; held });
        !on_key ~code ~text held
      end;
    true

  let cursor () = !pointer
  let place_cursor at = pointer := at
end
