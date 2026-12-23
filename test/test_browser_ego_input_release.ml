[@@@warning "-9-26-27-32-33-34-35-37-39-40-41-42-69-70"]
(* Scratch: main's worker start and the new one, given the same answers of ego. *)
module Old = Old_browser_ego_peer
module New = Masc.Browser_ego_peer
module C = Browser_configuration
module L = Browser_space_laws
let str s = `String s
let seen : (string, int) Hashtbl.t = Hashtbl.create 97
let count name = Hashtbl.replace seen name (1 + Option.value ~default:0 (Hashtbl.find_opt seen name))
let finish names =
  Hashtbl.fold (fun k v l -> (k, v) :: l) seen [] |> List.sort compare
  |> List.iter (fun (k, v) -> Printf.printf "RESULT %s: %d\n" k v);
  List.iter (fun name -> if not (Hashtbl.mem seen name) then Alcotest.failf "never happened: %s" name) names;
  Hashtbl.reset seen
let same what a b = count "COMPARED"; if a <> b then Alcotest.failf "different answer: %s\nold: %s\nnew: %s" what a b

type reply = Value of Yojson.Safe.t | Threw of string | No_answer
let raw = function
  | Value value -> Some (Old.result_marker ^ Yojson.Safe.to_string (`Assoc ["ok", `Bool true; "value", value]) ^ "\n")
  | Threw error -> Some (Old.result_marker ^ Yojson.Safe.to_string (`Assoc ["ok", `Bool false; "error", str error]) ^ "\n")
  | No_answer -> None
let step_of script = String.sub script 0 (String.index script '\n')

(* ---- opening ---- *)
let opened ~named ~answer ~profiles step = match step with
  | "// masc-ego: space.named" -> named | "// masc-ego: space.open" -> answer
  | "// masc-ego: space.profile" -> profiles | other -> failwith other
let start_old admission reply =
  let sent = ref [] in
  let run ~window_s script = sent := script :: !sent;
    match raw (reply (step_of script)) with Some text -> Ok text | None -> Error Old.Timed_out in
  let result = match Old.open_space ~run ~run_native:(fun _ -> Error Old.Timed_out) ~now:(fun () -> 5.) ~admission
      ~version:"v" ~capture_directory:"/nowhere" ~downloads:{Old.root="/nowhere"; publish=(fun _ -> Error "none")} with
    | Ok peer -> let s = Old.space peer in Printf.sprintf "serves %d %S" s.id s.name | Error detail -> "refused: " ^ detail in
  result, String.concat "\n#\n" !sent
let start_new admission reply =
  let sent = ref [] in
  let run ~window_s script = sent := script :: !sent;
    match raw (reply (step_of script)) with Some text -> Ok text | None -> Error New.Timed_out in
  let result = match New.open_space ~run ~run_native:(fun _ -> Error New.Timed_out) ~now:(fun () -> 5.) ~admission
      ~version:"v" ~capture_directory:"/nowhere" ~downloads:{New.root="/nowhere"; publish=(fun _ -> Error "none")} with
    | Ok peer -> let s = New.space peer in Printf.sprintf "serves %d %S" s.id s.name | Error detail -> "refused: " ^ detail in
  result, String.concat "\n#\n" !sent
let words = ["belongs to the operator", "refused: the operator's"; "is in Profile", "refused: another Profile";
  "more than one task space", "refused: several of the name"; "different Space ID", "refused: another number";
  "different Space name", "refused: another name"; "could not be read", "refused: list not read"; "serves", "serves";
  "did not list the opened", "refused: not listed after"; "opened task space more than once", "refused: listed twice after";
  "not to an agent", "refused: held by no agent"]
let contains text part = let n = String.length part in
  let rec at i = i + n <= String.length text && (String.sub text i n = part || at (i + 1)) in at 0
let name_of text = match List.find_opt (fun (part, _) -> contains text part) words with Some (_, n) -> n | None -> "refused: other"
let ids = [`Int 51; `Int 7; `Int (-1); str "51"; `Null]
let owners = List.map str ["agent"; "agentDelegatedToUser"; "user"; "somebody"] @ [`Null]
let row id profile owner = `Assoc ["id", id; "profileId", profile; "ownership", owner]
let singles = List.concat_map (fun id -> List.concat_map (fun p -> List.map (row id p) owners) [str "p0"; str "p1"; `Null]) ids
let lists = [Value (`List []); Value `Null; Threw "listing unavailable"; No_answer]
  @ List.map (fun r -> Value (`List [r])) singles
  @ List.concat_map (fun a -> List.map (fun b -> Value (`List [a; b]))
      [row (`Int 7) (str "p0") (str "agent"); row (`Int 8) (str "p1") (str "user")]) singles
let attached = [Threw "EGO_TASK_SPACE_NAME_IN_USE"; No_answer; Value `Null; Value (`Assoc ["spaceId", `Int 51])]
  @ List.concat_map (fun id -> List.concat_map (fun name -> List.map (fun owner ->
      Value (`Assoc ["spaceId", id; "name", name; "ownership", owner])) owners)
      [str "work"; str "other"; str " "]) [`Int 51; `Int 7; `Int 99; `Int (-1)]
let homes = [Value (`List [str "p0"]); Value (`List [str "p1"]); Value (`List []); Value (`List [str "p0"; str "p0"]);
  Value (`List [`Null]); Value `Null; Threw "listing unavailable"; No_answer]
let opens_alike () =
  let ask admission named answer profiles =
    let reply = opened ~named ~answer ~profiles in
    let a, a_sent = start_old admission reply and b, b_sent = start_new admission reply in
    count (name_of a); same "start" a b; same "scripts sent" a_sent b_sent in
  let by_name = C.Profiled_space {name="work"; profile_id="p0"} in
  List.iter (fun named -> List.iter (fun answer -> List.iter (ask by_name named answer) homes) attached) lists;
  List.iter (fun admission -> List.iter (fun answer -> ask admission No_answer answer No_answer) attached)
    [C.Agent_space 51; Agent_space 7; Claim_operator_space 51; Claim_operator_space 7; Agent_space (-1);
     Profiled_space {name=" "; profile_id="p0"}; Profiled_space {name="work"; profile_id=""}];
  finish (List.map snd words)

(* ---- the first look, what follows it, and a claim ---- *)
let look_old = function
  | Old.No_user_owned_match -> "nobody's" | User_owned_matches ids -> "operator's " ^ String.concat "," (List.map string_of_int ids)
  | Listing_unavailable why -> "unknown: " ^ why
let look_new = function
  | New.No_user_owned_match -> "nobody's" | User_owned_matches ids -> "operator's " ^ String.concat "," (List.map string_of_int ids)
  | Listing_unavailable why -> "unknown: " ^ why
(* main's match in browser_addon_live_ego.ml, with its texts shortened. *)
let old_beginning admission observation = match admission, observation with
  | C.Claim_operator_space _, Old.User_owned_matches ids -> "wait " ^ String.concat "," (List.map string_of_int ids)
  | (Profiled_space _ | Agent_space _), Old.User_owned_matches _ -> "the operator's"
  | (Agent_space _ | Claim_operator_space _), Old.Listing_unavailable detail -> "not known: " ^ detail
  | (Profiled_space _ | Agent_space _ | Claim_operator_space _), Old.No_user_owned_match
  | Profiled_space _, Old.Listing_unavailable _ -> "go on"
let new_beginning admission observation = match L.before_opening admission observation with
  | L.Wait_for_a_claim ids -> "wait " ^ String.concat "," (List.map string_of_int ids)
  | The_operators -> "the operator's" | Owner_not_known detail -> "not known: " ^ detail | Go_on -> "go on"
let old_claims = function [] -> "no number" | [id] -> "claim " ^ string_of_int id | _ :: _ :: _ -> "several"
let new_claims admission ids = match L.to_claim admission ids with
  | L.Claim id -> "claim " ^ string_of_int id | Not_declared -> "not declared" | No_number -> "no number" | Several -> "several"
let looks_alike () =
  let seen_row id by owner = `Assoc ["id", id; "createdBy", by; "ownership", owner] in
  let rows id_choices = `Null :: List.concat_map (fun id -> List.concat_map (fun by -> List.map (seen_row id by) owners)
    [str "agent"; str "user"; `Null]) id_choices in
  let ask by admission reply =
    let old_look = Old.observe_space ~by:(match by with `Name n -> Old.By_name n | `Id i -> By_id i)
      ~run:(fun ~window_s _ -> match raw reply with Some t -> Ok t | None -> Error Old.Timed_out) in
    let new_look = New.observe_space ~by:(match by with `Name n -> New.By_name n | `Id i -> By_id i)
      ~run:(fun ~window_s _ -> match raw reply with Some t -> Ok t | None -> Error New.Timed_out) in
    same "look" (look_old old_look) (look_new new_look);
    let was = old_beginning admission old_look in
    count (List.hd (String.split_on_char ':' (if String.length was > 4 && String.sub was 0 4 = "wait" then "wait for a claim" else was)));
    same "beginning" was (new_beginning admission new_look);
    match admission, old_look with
    | C.Claim_operator_space _, Old.User_owned_matches ids ->
      count (List.hd (String.split_on_char ' ' (old_claims ids)));
      same "claim" (old_claims ids) (new_claims admission ids)
    | _ -> () in
  let over by admission rows =
    List.iter (ask by admission) [Value (`List []); Value `Null; Threw "x"; No_answer];
    List.iter (fun a -> ask by admission (Value (`List [a]));
      List.iter (fun b -> ask by admission (Value (`List [a; b]))) rows) rows in
  (* By number the script keeps only the rows of that number. *)
  over (`Name "work") (C.Profiled_space {name="work"; profile_id="p0"}) (rows ids);
  over (`Id 7) (C.Agent_space 7) (rows [`Int 7]);
  over (`Id 7) (C.Claim_operator_space 7) (rows [`Int 7]);
  finish ["go on"; "the operator's"; "not known"; "wait for a claim"; "claim"; "several"]
let claims_alike () =
  let ask reply =
    let show = function Ok (id, name) -> Printf.sprintf "claimed %d %S" id name | Error e -> "refused: " ^ e in
    let a = show (Old.claim_space ~space_id:7 ~run:(fun ~window_s _ -> match raw reply with Some t -> Ok t | None -> Error Old.Timed_out)) in
    let b = show (New.claim_space ~space_id:7 ~run:(fun ~window_s _ -> match raw reply with Some t -> Ok t | None -> Error New.Timed_out)) in
    count (if String.sub a 0 7 = "claimed" then "claimed" else "claim refused"); same "claimed" a b in
  List.iter ask [Threw "x"; No_answer; Value `Null; Value (`Assoc ["spaceId", `Int 7])];
  List.iter (fun id -> List.iter (fun name -> List.iter (fun owner ->
    ask (Value (`Assoc ["spaceId", id; "name", name; "ownership", owner]))) owners) [str "work"; str " "; `Null]) ids;
  finish ["claimed"; "claim refused"]
let () = Alcotest.run "browser Spaces, old and new" ["compared", [
  Alcotest.test_case "opening the declared Space" `Quick opens_alike;
  Alcotest.test_case "the first look and what follows" `Quick looks_alike;
  Alcotest.test_case "a claim's answer" `Quick claims_alike ]]
