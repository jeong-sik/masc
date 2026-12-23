[@@@warning "-a"]
module Stub = struct
  module Play = Msx_play_laws
  type error = Invalid_request of string | Unreadable of string | Effect_unknown of string
  type medium = Cartridge of string | Disk of string
  let same_medium one other = match one, other with
    | Cartridge one, Cartridge other | Disk one, Disk other -> String.equal one other | Cartridge _, Disk _ | Disk _, Cartridge _ -> false
  type transition = { before : medium option; after : medium option }
  let trace : string list ref = ref []
  let note s = trace := s :: !trace
  module Msx = struct
    type t = { mutable down : string list; mutable image : string option; mutable frames : int; copied : bool }
    let unmapped k = String.length k > 0 && k.[0] = '?'
    let set_key t k ~pressed = if unmapped k then false else begin t.down <- List.filter (fun o -> o <> k) t.down; if pressed then t.down <- List.sort compare (k :: t.down); true end
    let serialize t = t
    let restore ~state = if state.frames mod 7 = 5 then Error "will not copy" else Ok { state with copied = true }
    let disk_image t = t.image
    let change_disk t image = if String.length image > 0 && image.[0] = '!' then Error "not a floppy" else begin t.image <- Some image; Ok () end
  end
  type entry = { at_frame : int; who : string; key_name : string; down : bool }
  type machine = { m : Msx.t; mutable pixels : int option; mutable frame : int; disk : string option; disk_id : string option; media : (string * string) list; mutable entries : entry list; sound : string }
  let state : machine option ref = ref None
  let max_frames_per_call = 300
  let require_activity () = Ok ()
  let with_machine f = match !state with None -> Error (Invalid_request "no machine") | Some st -> f st
  let key_to_string k = k
  let fail_at = ref max_int and written = ref 0
  let append_entry st e = incr written; if !written = !fail_at then raise (Sys_error "disk full"); if !written = !fail_at - 1000 then raise (Unix.Unix_error (Unix.EIO, "write", "ledger")); st.entries <- e :: st.entries
  let advance st n = note (Printf.sprintf "run %d with %s" n (String.concat "+" st.m.Msx.down)); st.m.Msx.frames <- st.m.Msx.frames + n; st.frame <- st.frame + n
  let observe st = Printf.sprintf "frame %d disk %s (%s) shelf %s sound %s" st.frame (Option.value st.disk ~default:"-") (Option.value st.m.Msx.image ~default:"-")
    (String.concat "," (List.map (fun (a, b) -> a ^ "=" ^ b) st.media)) st.sound
  let files : (string, string) Hashtbl.t = Hashtbl.create 9
  let read_file path = match Hashtbl.find_opt files path with Some s -> s | None -> raise (Sys_error (path ^ ": gone"))
  let media_id bytes = "id-" ^ bytes
  let backup_fails = ref false
  let atomic_write path contents = if !backup_fails then Error (Effect_unknown "backup") else begin note ("backup " ^ contents); Ok () end
  let checkpoint_json st = `String (observe st)
  let start_sound (m : Msx.t) = "from " ^ string_of_int m.Msx.frames
  let mark_change () = note "changed"
  open Result.Syntax
end
module Old = struct
  open Stub
  open Result.Syntax
let check_frames ~what n =
  if n < 1 || n > max_frames_per_call then
    Error
      (Invalid_request
         (Printf.sprintf "%s must be 1..%d, got %d" what max_frames_per_call n))
  else Ok ()
;;

(* Press everything or nothing: a key without a matrix place is refused
   before any key goes down, and a refusal releases whatever went down. *)
let press_all st keys =
  let rec go pressed = function
    | [] -> Ok ()
    | k :: rest ->
      if Msx.set_key st.m k ~pressed:true then go (k :: pressed) rest
      else begin
        (* See Msx.set_key: a key that went down has a matrix place, so its release cannot miss. *)
        List.iter (fun p -> ignore (Msx.set_key st.m p ~pressed:false : bool)) pressed;
        Error
          (Invalid_request
             (Printf.sprintf "the keyboard matrix has no key for %S" (key_to_string k)))
      end
  in
  go [] keys
;;

let tap_one st ~who ~hold_frames ~step_frames k =
  (* Tap [k] in its own frame window: down, hold, up, then the rest idle. *)
  (* See Msx.set_key: press_all checked [k]'s matrix place, so this edge cannot miss. *)
  ignore (Msx.set_key st.m k ~pressed:true : bool);
  append_entry st { at_frame = st.frame; who; key_name = key_to_string k; down = true };
  advance st hold_frames;
  (* See Msx.set_key: the key just went down, so its release cannot miss. *)
  ignore (Msx.set_key st.m k ~pressed:false : bool);
  append_entry st { at_frame = st.frame; who; key_name = key_to_string k; down = false };
  advance st (step_frames - hold_frames)
;;

(* Keys go down only inside a press. When recording an edge raises, the keys
   still go up before the exception leaves: a key left held would be in the
   next checkpoint, and the next refusal that releases its own keys would
   release this one too while reporting that nothing changed. The body runs no
   Eio operation, so nothing can cancel it between the press and this release. *)
let releasing_on_raise st keys body =
  match body () with
  | result -> result
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (* Releasing a key that is already up changes nothing. *)
    (* See Msx.set_key: press_all placed every key, so no release can miss. *)
    List.iter (fun k -> ignore (Msx.set_key st.m k ~pressed:false : bool)) keys;
    Printexc.raise_with_backtrace exn backtrace
;;

(* An edge the ledger file would not take (ENOSPC, EIO, a replaced path). The
   call may already have run frames and written earlier edges, so the effect
   is unknown rather than refused: the ledger can then hold a key-down with no
   key-up. The keys are already released when this runs. *)
let ledger_write_failed detail =
  Error (Effect_unknown ("input ledger write failed after the press began: " ^ detail))
;;

let recording_ledger body =
  try body () with
  | Sys_error message -> ledger_write_failed message
  | Unix.Unix_error (error, fn, arg) ->
    ledger_write_failed (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error))
;;

let press ~who ~keys ~hold_frames ~step_frames ~sequence =
  let* () = require_activity () in
  with_machine (fun st ->
    if keys = [] then Error (Invalid_request "keys must name at least one key")
    else
      match check_frames ~what:"hold_frames" hold_frames, check_frames ~what:"frames" step_frames with
      | Error e, _ | _, Error e -> Error e
      | Ok (), Ok () when hold_frames > step_frames ->
        Error
          (Invalid_request
             (Printf.sprintf "hold_frames (%d) cannot exceed frames (%d)" hold_frames step_frames))
      | Ok (), Ok () -> (
        (* [press_all] validates every key against the matrix up front, so a
           bad key in a sequence is refused before any tap advances time. *)
        match press_all st keys with
        | Error e -> Error e
        | Ok () when sequence ->
          (* [press_all] left the keys down with no frame advanced; release them
             and tap each in turn, so ["down"; "return"] is a menu sequence, not
             a chord held together. *)
          (* See Msx.set_key: press_all just checked every key, so these cannot miss. *)
          List.iter (fun k -> ignore (Msx.set_key st.m k ~pressed:false : bool)) keys;
          recording_ledger (fun () ->
            releasing_on_raise st keys (fun () ->
              List.iter (tap_one st ~who ~hold_frames ~step_frames) keys;
              Ok (observe st)))
        | Ok () ->
          recording_ledger (fun () ->
            releasing_on_raise st keys (fun () ->
              List.iter
                (fun k ->
                  append_entry st
                    { at_frame = st.frame; who; key_name = key_to_string k; down = true })
                keys;
              advance st hold_frames;
              List.iter
                (fun k ->
                  (* See Msx.set_key: the key went down a moment ago, so its release cannot miss. *)
                  ignore (Msx.set_key st.m k ~pressed:false : bool);
                  append_entry st
                    { at_frame = st.frame; who; key_name = key_to_string k; down = false })
                keys;
              advance st (step_frames - hold_frames);
              Ok (observe st)))))
;;

let change_disk ~path ~backup_path =
  let* () = require_activity () in
  try
    let original = read_file path in
    let target_id = media_id original in
    with_machine (fun st ->
      match st.disk_id, Msx.disk_image st.m with
      | Some current_id, Some current_bytes -> (
        let media = (current_id, current_bytes) :: List.remove_assoc current_id st.media in
        let target_bytes = match List.assoc_opt target_id media with
          | Some retained -> retained | None -> original in
        match Msx.restore ~state:(Msx.serialize st.m) with
        | Error message -> Error (Unreadable ("cannot checkpoint current machine: " ^ message))
        | Ok m -> (
          match Msx.change_disk m target_bytes with
          | Error message -> Error (Invalid_request message)
          | Ok () ->
            let* () = atomic_write backup_path (Yojson.Safe.to_string (checkpoint_json st)) in
            (* The copy's sound is off (Msx.restore), so its recording starts
               at this frame. Samples still waiting for an observation go:
               they and the copy's samples cannot share one clip's range. *)
            let next = {st with m; pixels = None; disk = Some (Filename.basename path); disk_id = Some target_id; media = List.remove_assoc target_id media;
                                sound = start_sound m} in
            state := Some next;
            mark_change ();
            Ok (observe next)))
      | _ -> Error (Invalid_request "load a disk game before changing disks"))
  with
  | Sys_error message -> Error (Unreadable message)
  | Unix.Unix_error (error, operation, path) ->
      Error (Unreadable (operation ^ " " ^ path ^ ": " ^ Unix.error_message error))
;;

let arcade_announcement ~agent_name
    ({ before; after } : transition) =
  if before = after then None
  else
    match after with
    | None -> None
    | Some medium ->
      let name, kind =
        match medium with
        | Disk name -> (name, "디스크")
        | Cartridge name -> (name, "카트리지")
      in
      Some
        (Printf.sprintf
           "%s 님이 %s (%s) 를 아케이드에 올렸습니다 — MSX 화면에서 관전하세요"
           agent_name name kind)
;;

end
module New = struct
  open Stub
  open Result.Syntax
let out_of_range ~what n =
  Printf.sprintf "%s must be 1..%d, got %d" what max_frames_per_call n
;;

let check_frames ~what n =
  if n < 1 || n > max_frames_per_call then Error (Invalid_request (out_of_range ~what n))
  else Ok ()
;;

(* One deed of a press, as the proved rules list them
   (proofs/msx_play/MsxPlayLaws.v). *)
let do_deed st ~who = function
  | Play.Press k ->
    (* See Msx.set_key: [press] asked every key for its place, so this edge cannot miss. *)
    ignore (Msx.set_key st.m k ~pressed:true : bool);
    append_entry st { at_frame = st.frame; who; key_name = key_to_string k; down = true }
  | Play.Release k ->
    (* See Msx.set_key: the key went down before, so its release cannot miss. *)
    ignore (Msx.set_key st.m k ~pressed:false : bool);
    append_entry st { at_frame = st.frame; who; key_name = key_to_string k; down = false }
  | Play.Run frames -> advance st frames
;;

let why_not_pressed ~hold_frames ~step_frames = function
  | Play.No_keys -> "keys must name at least one key"
  | Play.Hold_out_of_range -> out_of_range ~what:"hold_frames" hold_frames
  | Play.Frames_out_of_range -> out_of_range ~what:"frames" step_frames
  | Play.Held_longer_than_the_call ->
    Printf.sprintf "hold_frames (%d) cannot exceed frames (%d)" hold_frames step_frames
  | Play.No_such_key k ->
    Printf.sprintf "the keyboard matrix has no key for %S" (key_to_string k)
;;

(* Keys go down only inside a press. When recording an edge raises, the keys
   still go up before the exception leaves: a key left held would be in the
   next checkpoint, and the next refusal that releases its own keys would
   release this one too while reporting that nothing changed. The body runs no
   Eio operation, so nothing can cancel it between the press and this release. *)
let releasing_on_raise st keys body =
  match body () with
  | result -> result
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (* Releasing a key that is already up changes nothing. *)
    (* See Msx.set_key: [press] asked every key for its place, so no release can miss. *)
    List.iter (fun k -> ignore (Msx.set_key st.m k ~pressed:false : bool)) keys;
    Printexc.raise_with_backtrace exn backtrace
;;

(* An edge the ledger file would not take (ENOSPC, EIO, a replaced path). The
   call may already have run frames and written earlier edges, so the effect
   is unknown rather than refused: the ledger can then hold a key-down with no
   key-up. The keys are already released when this runs. *)
let ledger_write_failed detail =
  Error (Effect_unknown ("input ledger write failed after the press began: " ^ detail))
;;

let recording_ledger body =
  try body () with
  | Sys_error message -> ledger_write_failed message
  | Unix.Unix_error (error, fn, arg) ->
    ledger_write_failed (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error))
;;

let press ~who ~keys ~hold_frames ~step_frames ~sequence =
  let* () = require_activity () in
  with_machine (fun st ->
    (* Releasing a key that is up changes nothing and says whether the machine
       has it (Msx.set_key). *)
    let has_a_place k = Msx.set_key st.m k ~pressed:false in
    match Play.press max_frames_per_call sequence hold_frames step_frames has_a_place keys with
    | Play.Refused why -> Error (Invalid_request (why_not_pressed ~hold_frames ~step_frames why))
    | Play.Do_all deeds ->
      recording_ledger (fun () ->
        releasing_on_raise st keys (fun () ->
          List.iter (do_deed st ~who) deeds;
          Ok (observe st))))
;;

let change_disk ~path ~backup_path =
  let* () = require_activity () in
  try
    let original = read_file path in
    let target_id = media_id original in
    with_machine (fun st ->
      let in_the_drive =
        match st.disk_id, Msx.disk_image st.m with
        | Some inside, Some written -> Some { Play.inside; written; shelf = st.media }
        | (Some _ | None), (Some _ | None) -> None
      in
      match Play.change String.equal target_id original in_the_drive with
      | None -> Error (Invalid_request "load a disk game before changing disks")
      | Some (image, and_then) -> (
        match Msx.restore ~state:(Msx.serialize st.m) with
        | Error message -> Error (Unreadable ("cannot checkpoint current machine: " ^ message))
        | Ok copy -> (
          match Msx.change_disk copy image with
          | Error message -> Error (Invalid_request message)
          | Ok () ->
            let rec go_on st = function
              | [] -> Ok (observe st)
              | Play.Back_up :: rest ->
                let* () = atomic_write backup_path (Yojson.Safe.to_string (checkpoint_json st)) in
                go_on st rest
              | Play.Go_on_with (m, (now : (string, string) Play.disks)) :: rest ->
                (* The copy's sound is off (Msx.restore), so its recording starts
                   at this frame. Samples still waiting for an observation go:
                   they and the copy's samples cannot share one clip's range. *)
                let next =
                  { st with m; pixels = None; disk = Some (Filename.basename path)
                  ; disk_id = Some now.inside; media = now.shelf; sound = start_sound m }
                in
                state := Some next;
                mark_change ();
                go_on next rest
            in
            go_on st (and_then copy))))
  with
  | Sys_error message -> Error (Unreadable message)
  | Unix.Unix_error (error, operation, path) ->
      Error (Unreadable (operation ^ " " ^ path ^ ": " ^ Unix.error_message error))
;;

let arcade_announcement ~agent_name
    ({ before; after } : transition) =
  Msx_play_laws.announced same_medium before after
  |> Option.map (fun medium ->
       let name, kind =
         match medium with
         | Disk name -> (name, "디스크")
         | Cartridge name -> (name, "카트리지")
       in
       Printf.sprintf
         "%s 님이 %s (%s) 를 아케이드에 올렸습니다 — MSX 화면에서 관전하세요"
         agent_name name kind)
;;

end
open Stub
let seen : (string, int) Hashtbl.t = Hashtbl.create 97
let count name = Hashtbl.replace seen name (1 + Option.value ~default:0 (Hashtbl.find_opt seen name))
let rand = ref 11l
let next () =
  rand := Int32.add !rand 0x6D2B79F5l; let t = !rand in
  let t = Int32.mul (Int32.logxor t (Int32.shift_right_logical t 15)) (Int32.logor t 1l) in
  let t = Int32.logxor t (Int32.add t (Int32.mul (Int32.logxor t (Int32.shift_right_logical t 7)) (Int32.logor t 61l))) in
  Int32.to_int (Int32.logxor t (Int32.shift_right_logical t 14)) land 0x3fffffff
let show = function
  | Ok o -> "ok " ^ o | Error (Invalid_request e) -> "invalid " ^ e | Error (Unreadable e) -> "unreadable " ^ e | Error (Effect_unknown e) -> "unknown " ^ e
let whole () = match !state with None -> "none" | Some st -> observe st ^ " down " ^ String.concat "+" st.m.Msx.down ^ " ledger " ^
  String.concat " " (List.rev_map (fun e -> Printf.sprintf "%d%s%s%s" e.at_frame e.who e.key_name (if e.down then "v" else "^")) st.entries)
let copy = function None -> None | Some st -> Some { st with m = { st.m with Msx.down = st.m.Msx.down } }
let either what f =
  let start = copy !state in
  let one g = state := copy start; trace := []; written := 0; let answer = show (g ()) in (answer, whole (), !trace, !state) in
  let a, b, c, _ = one (fun () -> f `Old) in let x, y, z, after = one (fun () -> f `New) in
  count ("COMPARED " ^ what);
  if (a, b, c) <> (x, y, z) then Alcotest.failf "DIFFERENT %s\nold: %s | %s | %s\nnew: %s | %s | %s" what a b (String.concat "; " c) x y (String.concat "; " z);
  state := after; x
let fresh_machine () = { m = { Msx.down = []; image = Some "A"; frames = 0; copied = false }; pixels = Some 1; frame = 0; disk = Some "a.dsk"; disk_id = Some "id-A"; media = []; entries = []; sound = "start" }
let test_press () =
  let keys = [ "a"; "b"; "up"; "?f9" ] in
  let lists = [] :: List.concat_map (fun a -> [ a ] :: List.concat_map (fun b -> [ a; b ] :: List.map (fun c -> [ a; b; c ]) keys) keys) keys in
  List.iter (fun ks -> List.iter (fun hold_frames -> List.iter (fun step_frames -> List.iter (fun sequence -> List.iter (fun fail ->
    state := Some (fresh_machine ()); fail_at := fail;
    let answer = either "press" (function `Old -> Old.press ~who:"w" ~keys:ks ~hold_frames ~step_frames ~sequence | `New -> New.press ~who:"w" ~keys:ks ~hold_frames ~step_frames ~sequence) in
    (match !state with Some { m = { Msx.down = []; _ }; _ } -> () | _ -> Alcotest.fail "a key stayed down");
    count (if String.starts_with ~prefix:"ok" answer then "pressed" else if String.starts_with ~prefix:"unknown" answer then "press: ledger failed" else "press refused: " ^ String.sub answer 8 (min 20 (String.length answer - 8))))
    [ max_int; 1; 2; 3; 4; 5; 1001; 1003 ]) [ true; false ]) [ -4; 0; 1; 5; 30; 300; 301; 1_000_000_000 ]) [ -4; 0; 1; 5; 30; 300; 301; 1_000_000_000 ]) lists;
  fail_at := max_int
let test_disks () =
  List.iter (fun s -> Hashtbl.replace files (String.lowercase_ascii s ^ ".dsk") s) [ "A"; "B"; "C"; "!bad" ];
  let names = [| "a.dsk"; "b.dsk"; "c.dsk"; "!bad.dsk"; "gone.dsk" |] in
  for story = 1 to 40_000 do
    state := Some (match next () mod 12 with 0 -> { (fresh_machine ()) with disk = None; disk_id = None } | 1 -> { (fresh_machine ()) with m = { Msx.down = []; image = None; frames = 0; copied = false } } | _ -> fresh_machine ());
    for turn = 1 to 8 do
      (match next () mod 3, !state with
       | 0, Some st -> st.m.Msx.frames <- st.m.Msx.frames + 1; st.frame <- st.frame + 1; st.m.Msx.image <- Option.map (fun i -> i ^ string_of_int (next () mod 9)) st.m.Msx.image
       | _ -> ());
      backup_fails := next () mod 9 = 0;
      let path = names.(next () mod 5) in
      let answer = either "disk change" (function `Old -> Old.change_disk ~path ~backup_path:"backup" | `New -> New.change_disk ~path ~backup_path:"backup") in
      count (if String.starts_with ~prefix:"ok" answer then "disk changed" else "disk change refused: " ^ String.sub answer 0 (min 34 (String.length answer)))
    done
  done
let test_board () =
  let media = [ None; Some (Disk "a"); Some (Disk "b"); Some (Cartridge "a"); Some (Cartridge "b") ] in
  List.iter (fun before -> List.iter (fun after ->
    let old = Old.arcade_announcement ~agent_name:"w" { before; after } and fresh = New.arcade_announcement ~agent_name:"w" { before; after } in
    count "COMPARED announcement"; count (match fresh with None -> "the board hears nothing" | Some _ -> "the board hears of it"); if old <> fresh then Alcotest.fail "DIFFERENT announcement") media) media
let finish () =
  Hashtbl.fold (fun k v l -> (k, v) :: l) seen [] |> List.sort compare |> List.iter (fun (k, v) -> Printf.printf "RESULT %s: %d\n" k v);
  List.iter (fun name -> if not (Hashtbl.mem seen name) then Alcotest.failf "never happened: %s" name) [ "pressed"; "press: ledger failed"; "disk changed"; "the board hears nothing"; "the board hears of it" ]
let () = Alcotest.run "msx compared" [ "compared", [ Alcotest.test_case "press" `Quick test_press; Alcotest.test_case "disks" `Quick test_disks; Alcotest.test_case "board" `Quick test_board; Alcotest.test_case "all happened" `Quick finish ] ]
