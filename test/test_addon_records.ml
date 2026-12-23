[@@@warning "-a"]
module O = Old_checkpoint
module N = Machine_checkpoint
let seen : (string, int) Hashtbl.t = Hashtbl.create 97
let count name = Hashtbl.replace seen name (1 + Option.value ~default:0 (Hashtbl.find_opt seen name))
let same what show old fresh = count ("COMPARED " ^ what); if old <> fresh then Alcotest.failf "DIFFERENT %s\nold: %s\nnew: %s" what (show old) (show fresh)
let state = ref 11l
let next () =
  state := Int32.add !state 0x6D2B79F5l; let t = !state in
  let t = Int32.mul (Int32.logxor t (Int32.shift_right_logical t 15)) (Int32.logor t 1l) in
  let t = Int32.logxor t (Int32.add t (Int32.mul (Int32.logxor t (Int32.shift_right_logical t 7)) (Int32.logor t 61l))) in
  Int32.to_int (Int32.logxor t (Int32.shift_right_logical t 14)) land 0x3fffffff
let ok = function Ok v -> v | Error message -> Alcotest.fail message
let id s = s
let result f = function Ok v -> "ok " ^ f v | Error message -> "error " ^ message
let cursor = O.cursor_of_position ~machine:O.Dos { O.at_modified = 12.5; at_slot = "b" }
let values : Yojson.Safe.t list = [ `String "a"; `String "bad name"; `String cursor; `Int 5; `Int 0; `Int 201; `Null; `List []; `Assoc []; `Bool true ]
let names = [ "slot"; "cursor"; "limit"; "discard"; "other" ]
let fields = List.concat_map (fun n -> List.map (fun v -> (n, v)) values) names
let few = List.concat_map (fun n -> List.map (fun v -> (n, v)) [ `String "a"; `Int 5; `Null ]) names
let position (m, s) = Printf.sprintf "%Lx/%s" (Int64.bits_of_float m) s
let call args =
  let kind what r = count (what ^ (match r with Ok _ -> " taken" | Error e -> " refused: " ^ (if String.length e > 60 then String.sub e 0 60 else e))); r in
  List.iter (fun default -> same "save" id (result O.slot_to_string (O.slot_of_arguments ~default args)) (result N.slot_to_string (kind "save" (N.slot_of_arguments ~default args)))) [ "scratch"; "not a name" ];
  same "delete" id (result O.slot_to_string (O.slot_to_remove_of_arguments args)) (result N.slot_to_string (kind "delete" (N.slot_to_remove_of_arguments args)));
  List.iter (fun restore_only ->
    let old = O.restore_call_of_arguments ~machine:O.Dos ~restore_only args |> result (function
      | O.Restore s -> "restore " ^ O.slot_to_string s
      | O.List_slots { after; limit } -> Printf.sprintf "list %d %s" limit (match after with None -> "-" | Some p -> position (p.at_modified, p.at_slot))) in
    let fresh = kind "restore" (N.restore_call_of_arguments ~machine:N.Dos ~restore_only args) |> result (function
      | N.Restore s -> "restore " ^ N.slot_to_string s
      | N.List_slots { after; limit } -> Printf.sprintf "list %d %s" (limit :> int) (match after with None -> "-" | Some p -> 
          (match O.position_of_cursor ~machine:O.Dos (N.cursor_of_position ~machine:N.Dos p) with Ok p -> position (p.at_modified, p.at_slot) | Error e -> e))) in
    same "restore" id old fresh) [ []; [ "discard" ] ]
let test_calls () =
  List.iter call [ `Null; `Int 1; `List []; `String "a"; `Bool true; `Float 1.; `Assoc [] ];
  List.iter (fun a -> call (`Assoc [ a ]); List.iter (fun b -> call (`Assoc [ a; b ])) fields) fields;
  List.iter (fun a -> List.iter (fun b -> List.iter (fun c -> call (`Assoc [ a; b; c ])) few) few) few
let test_room () =
  let dir = Filename.temp_dir "saves" "" in
  let touch n = Out_channel.with_open_bin (Filename.concat dir n) (fun _ -> ()) in
  let check () = List.iter (fun cap -> List.iter (fun there -> List.iter (fun (own : string -> bool) ->
      let old = if there then Ok () else O.room (ok (O.slot_cap_of_int cap)) ~dir ~suffix:".ckpt" ~counted:own in
      let fresh = N.room (ok (N.slot_cap_of_int cap)) ~there ~dir ~suffix:".ckpt" ~counted:(fun s -> own (N.slot_to_string s)) in
      let old = match old with Ok () -> "fits" | Error (O.Full full) -> Printf.sprintf "full %d %d %d" full.kept full.cap (O.to_free full) | Error (O.Uncounted e) -> "uncounted " ^ e in
      let fresh = match fresh with Ok () -> count "room"; "fits" | Error (N.Full { kept; cap; to_free }) -> count "no room"; Printf.sprintf "full %d %d %d" kept (cap :> int) to_free
        | Error (N.Uncounted e) -> count "not counted"; "uncounted " ^ e in
      same "room" id old fresh) [ (fun _ -> true); (fun s -> s <> "s3") ]) [ true; false ]) [ 1; 2; 3; 5; 8; 100 ] in
  check (); List.iter (fun n -> touch n; check ()) [ "s1.ckpt"; "s2.ckpt"; "s3.ckpt"; "notes.txt"; "s4.ckpt"; "bad name.ckpt"; "s5.ckpt"; "s6.ckpt"; "s7.ckpt"; "s8.ckpt"; "s9.ckpt" ];
  Unix.symlink "loop.ckpt" (Filename.concat dir "loop.ckpt"); check ()
let test_pages () =
  let limits = List.map (fun n -> (ok (O.limit_of_int n), ok (N.limit_of_int n))) [ 1; 2; 3; 5; 50; 200 ] in
  let times = [| 1.; 2.; 2.5; 3.; 1e9; 0. |] in
  let compare_ slots =
    let olds = List.map (fun (s, m) -> { O.slot = ok (O.slot_of_string s); size = 1; modified = m }) slots
    and news = List.map (fun (s, m) -> { N.slot = ok (N.slot_of_string s); size = 1; modified = m }) slots in
    let rows_o (p : O.entry O.page) = List.map (fun (e : O.entry) -> position (e.modified, O.slot_to_string e.slot)) p.rows, Option.map (O.cursor_of_position ~machine:O.Dos) p.next in
    let rows_n (p : N.entry N.page) = List.map (fun (e : N.entry) -> position (e.modified, N.slot_to_string e.slot)) p.rows, Option.map (N.cursor_of_position ~machine:N.Dos) p.next in
    let show (rows, next) = String.concat " " rows ^ " -> " ^ Option.value next ~default:"-" in
    let cursors = None :: List.map (fun p -> Some (O.cursor_of_position ~machine:O.Dos p)) ({ O.at_modified = 2.2; at_slot = "m" } :: List.map (fun (s, m) -> { O.at_modified = m; at_slot = s }) slots) in
    List.iter (fun (lo, ln) -> List.iter (fun c ->
      let old = rows_o (O.page { O.after = Option.map (fun c -> ok (O.position_of_cursor ~machine:O.Dos c)) c; limit = lo } olds) in
      let fresh = rows_n (N.page { N.after = Option.map (fun c -> ok (N.position_of_cursor ~machine:N.Dos c)) c; limit = ln } news) in
      count (match snd fresh with None -> "last page" | Some _ -> "a page with more"); same "page" show old fresh) cursors) limits in
  compare_ [];
  for _ = 1 to 15_000 do
    let n = next () mod 9 in
    let slots = List.sort_uniq compare (List.init n (fun _ -> Printf.sprintf "s%d" (next () mod 14))) in
    compare_ (List.sort (fun _ _ -> (next () mod 3) - 1) (List.map (fun s -> (s, times.(next () mod 6))) slots))
  done;
  let many = List.init 3000 (fun i -> (Printf.sprintf "n%d" i, float_of_int (next () mod 700))) in
  let news = List.map (fun (s, m) -> { N.slot = ok (N.slot_of_string s); size = 1; modified = m }) many in
  let started = Unix.gettimeofday () in
  let rec read pages after all = let p = N.page { N.after; limit = ok (N.limit_of_int 200) } news in
    let all = all @ List.map (fun (e : N.entry) -> N.slot_to_string e.slot) p.rows in
    match p.next with None -> (pages + 1, all) | next -> read (pages + 1) next all in
  let pages, all = read 0 None [] in
  Printf.printf "RESULT 3000 saves in %d pages: %.3f s\n" pages (Unix.gettimeofday () -. started);
  if List.sort compare all <> List.sort compare (List.map fst many) then Alcotest.fail "a save is missing or came twice"
let finish () =
  Hashtbl.fold (fun k v l -> (k, v) :: l) seen [] |> List.sort compare |> List.iter (fun (k, v) -> Printf.printf "RESULT %s: %d\n" k v);
  List.iter (fun name -> if not (Hashtbl.mem seen name) then Alcotest.failf "never happened: %s" name) [ "room"; "no room"; "not counted"; "last page"; "a page with more"; "save taken"; "delete taken"; "restore taken" ]
let () = Alcotest.run "saves compared" [ "compared", [ Alcotest.test_case "calls" `Quick test_calls; Alcotest.test_case "room" `Quick test_room; Alcotest.test_case "pages" `Quick test_pages; Alcotest.test_case "all happened" `Quick finish ] ]
