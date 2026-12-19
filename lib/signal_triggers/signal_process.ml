type filter = { target : string; needle : string }

let filter text =
  match Signal_text.strip text with "" -> None | target -> Some { target; needle = Signal_text.lower target }

module Pids = Map.Make (Int)

type processes = string Pids.t

let login_dash = '-'
let path_separator = '/'
let current_directory = "."

(* The Python bridge's own command lines, which name the watched text in
   their arguments. *)
let bridge_scripts = [ "addons/signal-triggers/hub.py"; "addons/signal-triggers/bridge.py" ]

(* The word without its leading dashes; [None] when nothing is left. *)
let without_leading_dashes word =
  let rec go index = if index < String.length word && Char.equal word.[index] login_dash then go (index + 1) else index in
  let start = go 0 in
  if start = String.length word then None else Some (String.sub word start (String.length word - start))

(* Path(word).name: the last part that is neither empty nor [.]; [None]
   when there is none. *)
let path_name word =
  (* The part that ends before [stop], then the ones before it. *)
  let rec from stop =
    if stop <= 0 then None
    else
      let start = match String.rindex_from_opt word (stop - 1) path_separator with Some k -> k + 1 | None -> 0 in
      let part = String.sub word start (stop - start) in
      if String.length part = 0 || String.equal part current_directory then from (start - 1) else Some part in
  from (String.length word)

(* The first word of the command line, its leading dashes dropped when it
   starts with one (a login shell), else its last path part; the word
   itself when that leaves nothing. *)
let command_name args =
  let word = match Signal_text.split_first args with Some (word, _) -> word | None -> args in
  let name = if String.length word > 0 && Char.equal word.[0] login_dash then without_leading_dashes word else path_name word in
  Option.value name ~default:word

let read_line filter ~exclude processes raw =
  match Signal_text.split_first (Signal_text.strip raw) with
  | None -> processes
  | Some (pid, rest) -> (
    match Signal_text.int_of_word pid with
    | None -> processes
    | Some pid when List.mem pid exclude -> processes
    | Some pid ->
      (* The rest starts at a character that is not whitespace, so the
         command line is never empty. *)
      let args = Signal_text.strip rest in
      let lowered = Signal_text.lower args in
      (* Python also looked for the filter in the command's name. The name
         is a piece of the line cut at characters that are neither cased
         nor case-ignorable, so lowering it gives a piece of the lowered
         line: the line holds the filter whenever the name does. *)
      if List.exists (fun script -> Signal_text.occurs ~sub:script lowered) bridge_scripts then processes
      else if Signal_text.occurs ~sub:filter.needle lowered then Pids.add pid (command_name args) processes
      else processes)

let of_ps filter ~exclude output =
  List.fold_left (read_line filter ~exclude) Pids.empty (Signal_text.splitlines (Signal_text.decode_text_mode output))
let count = Pids.cardinal

type event =
  | Started of { pids : int list; commands : string list; active : int }
  | Exited of { pids : int list; commands : string list; active : int }

module Names = Set.Make (String)

let missing from other = Pids.bindings (Pids.filter (fun pid _ -> not (Pids.mem pid other)) from)

let diff ~previous current =
  let active = count current in
  let event make from other =
    match missing from other with
    | [] -> []
    | found -> [ make (List.map fst found) (Names.elements (Names.of_list (List.map snd found))) ] in
  event (fun pids commands -> Started { pids; commands; active }) current previous
  @ event (fun pids commands -> Exited { pids; commands; active }) previous current

let max_pids = 50
let max_commands = 20
let transport = "process_watch"
let first count items = List.filteri (fun index _ -> index < count) items

let signal filter event =
  let name, pids, commands, active, rest =
    match event with
    | Started { pids; commands; active } -> ("process_started", pids, commands, active, [])
    | Exited { pids; commands; active } -> ("process_exited", pids, commands, active, [ ("all_exited", `Bool (active = 0)) ]) in
  ( Signal_kind.Process_watch,
    [
      ("transport", `String transport);
      ("event", `String name);
      ("target", `String filter.target);
      ("pids", `List (List.map (fun pid -> `Int pid) (first max_pids pids)));
      ("commands", `List (List.map (fun command -> `String command) (first max_commands commands)));
      ("active_count", `Int active);
    ]
    @ rest )
