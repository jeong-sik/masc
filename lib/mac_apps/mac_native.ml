open Mac_port

type reference
type element = reference
type lens = reference

external start : float -> bool = "masc_mac_start"
external may_record : unit -> bool = "masc_mac_may_record"
external may_control : unit -> bool = "masc_mac_may_control"
external holder : unit -> string option = "masc_mac_holder"
external screen : unit -> screen = "masc_mac_screen"
external displays : unit -> frame array = "masc_mac_displays"
external windows : bool -> window array = "masc_mac_windows"
external numbered : int -> window option = "masc_mac_numbered"
external spaces_of : int -> int array option = "masc_mac_spaces_of"
external spaces_shown : unit -> int array = "masc_mac_spaces_shown"
external app_in_front : unit -> int = "masc_mac_app_in_front"
external hides_what_is_typed : unit -> bool = "masc_mac_hides_what_is_typed"
external go_to_app : int -> int = "masc_mac_go_to_app"
external last_used : unit -> hands = "masc_mac_last_used"
external holds_a_shortcut : unit -> bool = "masc_mac_holds_a_shortcut"
external brings_up_what_is_pressed : unit -> bool = "masc_mac_brings_up_what_is_pressed"
external program : int -> program option = "masc_mac_program"
external installed : unit -> installed array = "masc_mac_installed"
external with_bundle : string -> string option = "masc_mac_with_bundle"
external launch : string -> string option -> (int, string) result = "masc_mac_launch"
external lens : int -> (lens, string) result = "masc_mac_lens"
external sharpness : lens -> (float, string) result = "masc_mac_sharpness"
external shoot : lens -> frame -> int -> int -> bool -> (string, string) result = "masc_mac_shoot"
external same : element -> element -> bool = "masc_mac_same"
external hash : element -> int = "masc_mac_hash"
external app : int -> element = "masc_mac_app"
external read : element -> string array -> (element value array, int) result = "masc_mac_read"
external text_in : element -> int -> int -> (string, int) result = "masc_mac_text_in"
external place_of_text : element -> int -> int -> (frame, int) result = "masc_mac_place_of_text"
external actions : element -> (string array, int) result = "masc_mac_actions"
external perform : element -> string -> int = "masc_mac_perform"
external may_write : element -> string -> bool = "masc_mac_may_write"
external write : element -> string -> element value -> int = "masc_mac_write"
external under : element -> point -> (element, int) result = "masc_mac_under"
external taker : point -> int = "masc_mac_taker"
external window_of : element -> int = "masc_mac_window_of"

(* Only the stubs read these fields, by their place. *)
type aim = { pid : int; window : int; on_screen : point; in_window : point; flags : int } [@@warning "-69"]

external tell_active : int -> int -> bool -> unit = "masc_mac_tell_active"
external mouse : aim -> int -> int -> int -> bool = "masc_mac_mouse"
external wheel : aim -> int -> int -> bool = "masc_mac_wheel"
external keyboard : unit -> writes array = "masc_mac_keyboard"
external key : aim -> int -> string -> bool -> bool = "masc_mac_key"
external cursor : unit -> point = "masc_mac_cursor"
external place_cursor : point -> unit = "masc_mac_place_cursor"

(* -- AXError.h -- *)

let success = 0
let invalid_element = -25202
let cannot_complete = -25204
let attribute_unsupported = -25205
let action_unsupported = -25206
let not_implemented = -25208
let no_value = -25212
let parameterized_unsupported = -25213

let trouble code =
  if code = invalid_element then Gone
  else if code = cannot_complete then No_answer
  else if
    List.mem code
      [ attribute_unsupported; action_unsupported; not_implemented; no_value; parameterized_unsupported ]
  then Not_offered
  else Code code

let answer result = Result.map_error trouble result
let done_ code = if code = success then Ok () else Error (trouble code)

(* An app answers in milliseconds, unless it is busy with a dialog or with work of its own. *)
let longest_answer = 2.0

let start () = start longest_answer

let displays () = Array.to_list (displays ())
let windows ~on_screen_only = Array.to_list (windows on_screen_only)
let spaces_of number = Option.map Array.to_list (spaces_of number)
let spaces_shown () = Array.to_list (spaces_shown ())
let launch ~app ~file = launch app file

let said = function 0 -> None | number -> Some number
let app_in_front () = said (app_in_front ())

(* MacErrors.h: procNotFound. *)
let no_such_app = -600
let go_to_app pid =
  let code = go_to_app pid in
  if code = no_such_app then Error Gone else done_ code

let real_path path = match Unix.realpath path with real -> Some real | exception Unix.Unix_error _ -> None
let real path = Option.value (real_path path) ~default:path

(* Safari is in two of the folders, and in one of them it is a link. *)
let installed () =
  let found = List.map (fun (it : installed) -> { it with path = real it.path }) (Array.to_list (installed ())) in
  List.sort_uniq (fun (one : installed) (other : installed) -> String.compare one.path other.path) found

let with_bundle bundle = Option.map real (with_bundle bundle)
let program pid = Option.map (fun (it : program) -> { it with path = real it.path }) (program pid)

(* -- Pictures. -- *)

let picture lens part ~width ~height = shoot lens part width height true
let glimpse lens part ~width ~height = shoot lens part width height false

(* -- Elements. -- *)

let read element names = Result.map Array.to_list (answer (read element (Array.of_list names)))
let text_in element ~from ~length = answer (text_in element from length)
let place_of_text element ~from ~length = answer (place_of_text element from length)
let actions element = Result.map Array.to_list (answer (actions element))
let perform element action = done_ (perform element action)
let write element name content = done_ (write element name content)
let under element at = answer (under element at)
let taker at = said (taker at)
let window_of element = said (window_of element)

(* -- Input. -- *)

(* CGEventTypes.h: NX_ALPHASHIFTMASK is bit 16. *)
let bit = function Shift -> 1 lsl 17 | Control -> 1 lsl 18 | Option -> 1 lsl 19 | Command -> 1 lsl 20
let flags modifiers = List.fold_left (fun flags modifier -> flags lor bit modifier) 0 modifiers

let nowhere = { x = 0.; y = 0. }

let aim towards ?(on_screen = nowhere) ?(in_window = nowhere) modifiers =
  let flags = flags modifiers in
  match towards with
  | In_the_back { pid; window } -> { pid; window; on_screen; in_window; flags }
  | In_front -> { pid = 0; window = 0; on_screen; in_window; flags }

let tell_active ~pid ~window active = tell_active pid window active

let button = function Left -> 0 | Right -> 1 | Middle -> 2

let mouse towards motion ~on_screen ~in_window ~clicks modifiers =
  let motion, button =
    match motion with
    | Down pressed -> 0, button pressed
    | Up pressed -> 1, button pressed
    | Move -> 2, button Left
    | Drag pressed -> 3, button pressed in
  mouse (aim towards ~on_screen ~in_window modifiers) motion button clicks

let wheel towards ~on_screen ~in_window ~right ~down modifiers =
  wheel (aim towards ~on_screen ~in_window modifiers) right down

(* A program hears that somebody has chosen another keyboard only while it runs the event loop of an app. This one runs
   none and would go by the one that was there at first, so it asks a program that begins now. *)
let asks_for_the_keyboard = "mac-apps-keyboard"

let tell_the_keyboard () =
  Array.iter (fun { alone; with_command } -> Printf.printf "%S %S\n" alone with_command) (keyboard ())

let keyboard () =
  let key line = Scanf.sscanf line "%S %S%!" (fun alone with_command -> { alone; with_command }) in
  match
    let asked = Unix.open_process_args_in Sys.executable_name [| Sys.executable_name; asks_for_the_keyboard |] in
    let lines = In_channel.input_lines asked in
    let ended = Unix.close_process_in asked in
    ended, lines
  with
  | Unix.WEXITED 0, lines -> List.map key lines
  | (WEXITED _ | WSIGNALED _ | WSTOPPED _), _ -> []
  | exception Unix.Unix_error _ -> []

let key towards ~code ~text ~pressed modifiers = key (aim towards modifiers) code text pressed
