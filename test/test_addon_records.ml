[@@@warning "-a"]
(* Scratch: main's reading rules and the new ones, asked about the same reads. *)
module New = Addon_records.Read
module Request = Addon_records.Request
module Result_ = Addon_records.Read_result
module Grant = Addon_records.Grant
let seen : (string, int) Hashtbl.t = Hashtbl.create 97
let count name = Hashtbl.replace seen name (1 + Option.value ~default:0 (Hashtbl.find_opt seen name))
let finish names =
  Hashtbl.fold (fun k v l -> (k, v) :: l) seen [] |> List.sort compare |> List.iter (fun (k, v) -> Printf.printf "RESULT %s: %d\n" k v);
  List.iter (fun name -> if not (Hashtbl.mem seen name) then Alcotest.failf "never happened: %s" name) names; Hashtbl.reset seen
let grant source_id kind paths = match Grant.of_json (`Assoc [ "source_id", `String source_id; "kind", `String kind; "paths", `List (List.map (fun p -> `String p) paths) ]) with
  | Ok g -> g | Error e -> Alcotest.fail (Addon_records.Errors.message e)
let board = grant "board" "board" [] and repo = grant "masc" "repository" [ "changelog.d/" ] and wiki = grant "wiki" "wiki" []
let zeros = String.make 64 '0'
let positions = Request.[ Since 1.; After (Some "a"); After (Some "b"); After None ]
let page next_cursor complete commits = Result_.Page { sha256 = zeros; next_cursor; complete; commits }
let whole answer = New.Whole { answer; digest = zeros }
let retained = { Result_.source_id = Some "masc"; sha256 = zeros; size = 9 }
let pieces n = List.init n (fun i -> "d", { Result_.offset = i * 3; next_offset = (i + 1) * 3; eof = false })
let in_pieces n result = New.In_pieces { retained; marker = "m"; pieces = pieces n; result }
let ask source_id position = Request.Read_records { request_id = "r"; source_id; position }
let file commit path = Request.Read_file { request_id = "f"; source_id = "masc"; commit; path }
let refused = Result_.Refused { reason = "gone" }
let reads : New.t list =
  let r request delivery = { New.request; delivery } in
  List.concat_map (fun source -> List.concat_map (fun position ->
      r (ask source position) (whole refused)
      :: List.concat_map (fun next -> List.map (fun complete -> r (ask source position) (whole (page next complete []))) [ true; false ]) [ None; Some "a"; Some "b" ])
      (if source = "board" then positions else [ Request.After (Some "a") ])) [ "board"; "masc" ]
  @ List.concat_map (fun commits -> [ r (ask "masc" (Request.Since 1.)) (whole (page (Some "a") true commits)); r (ask "masc" (Request.Since 1.)) (in_pieces 2 (Some (page (Some "b") false commits))) ])
      [ [ "c1", [ "p"; "q" ] ]; [ "c1", [ "p" ]; "c2", [ "p" ] ]; [ "c1", []; "c2", [ "q" ] ] ]
  @ List.concat_map (fun (c, p) -> [ r (file c p) (whole (Result_.File { sha256 = zeros })); r (file c p) (whole refused) ]) [ "c1", "p"; "c1", "q"; "c2", "p" ]
  @ [ r (file "c1" "p") (in_pieces 1 None); r (ask "board" (Request.After None)) (in_pieces 0 None); r (ask "board" (Request.Since 1.)) (in_pieces 3 (Some refused)) ]
let show = function Ok None -> "nothing" | Ok (Some request) -> Yojson.Safe.to_string (Request.to_json request) | Error () -> "error"
let grants = [ [ board ]; [ repo ]; [ board; repo ]; [ repo; wiki; board ] ]
let compare_next grants reads =
  List.iter (fun fails ->
    let asked_old = ref [] and asked_new = ref [] in
    let start asked (g : Grant.t) = asked := g.source_id :: !asked; if fails then Error () else Ok (Request.After (Some ("start " ^ g.source_id))) in
    let old = show (Old_read.next_read ~request_id:"next" grants reads ~start:(start asked_old)) and fresh = show (New.next_read ~request_id:"next" grants reads ~start:(start asked_new)) in
    count "COMPARED next";
    count ("next: " ^ if old = "nothing" || old = "error" then old else if Addon_records.Json.contains old ~sub:"read_file" then "file" else if Addon_records.Json.contains old ~sub:"read_result" then "piece" else "page");
    if old <> fresh || !asked_old <> !asked_new then Alcotest.failf "DIFFERENT next\nold: %s\nnew: %s" old fresh) [ false; true ]
let state = ref 7l
let next () =
  state := Int32.add !state 0x6D2B79F5l; let t = !state in
  let t = Int32.mul (Int32.logxor t (Int32.shift_right_logical t 15)) (Int32.logor t 1l) in
  let t = Int32.logxor t (Int32.add t (Int32.mul (Int32.logxor t (Int32.shift_right_logical t 7)) (Int32.logor t 61l))) in
  Int32.to_int (Int32.logxor t (Int32.shift_right_logical t 14)) land 0x3fffffff
let of_ a = a.(next () mod Array.length a)
let array = Array.of_list reads
let finished = Array.of_list (List.filter (fun (r : New.t) -> New.answer r <> None) reads)
let test_next () =
  let rec sequences n = if n = 0 then [ [] ] else [] :: List.concat_map (fun r -> List.map (fun rest -> r :: rest) (sequences (n - 1))) reads in
  let all = sequences 3 in
  List.iter (fun g -> List.iter (compare_next g) all) grants;
  for _ = 1 to 150_000 do
    let g = List.nth grants (next () mod 4) in
    compare_next g (List.init (4 + (next () mod 6)) (fun _ -> of_ finished))
  done;
  finish [ "next: nothing"; "next: file"; "next: piece"; "next: page"; "next: error" ]
let test_cursor () =
  let compare_cursor sessions =
    let made_old = ref [] and made_new = ref [] in
    let earlier made = List.mapi (fun i (moves, reads) -> moves, fun () -> made := i :: !made; match reads with Some reads -> Ok reads | None -> Error ()) sessions in
    List.iter (fun grant ->
      let old = Old_read.last_cursor grant (earlier made_old) and fresh = New.last_cursor grant (earlier made_new) in
      count "COMPARED cursor";
      count (match old with Ok None -> "cursor: none" | Ok (Some _) -> "cursor: found" | Error () -> "cursor: error");
      if old <> fresh || !made_old <> !made_new then Alcotest.failf "DIFFERENT cursor of %s" grant.Grant.source_id) [ board; repo ] in
  let one = List.concat_map (fun moves -> (moves, None) :: (moves, Some []) :: List.map (fun r -> moves, Some [ r ]) reads) [ true; false ] in
  List.iter (fun a -> compare_cursor [ a ]; List.iter (fun b -> compare_cursor [ a; b ]; List.iter (fun c -> compare_cursor [ a; b; c ]) one) one) one;
  for _ = 1 to 200_000 do
    compare_cursor (List.init (2 + (next () mod 5)) (fun _ ->
      next () mod 4 <> 0, if next () mod 40 = 0 then None else Some (List.init (next () mod 4) (fun _ -> of_ array))))
  done;
  finish [ "cursor: none"; "cursor: found"; "cursor: error" ]
let () = Alcotest.run "reading compared" [ "compared", [ Alcotest.test_case "next" `Quick test_next; Alcotest.test_case "cursor" `Quick test_cursor ] ]
