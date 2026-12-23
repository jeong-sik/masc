[@@@warning "-26-27-32-33-34-35-37-39-60-66-67-69-70"]

(* Scratch: what the seat answer said before the change, and what it says now. *)

open Machine_pad_laws

type answer = Unreadable | Seat of { connected : bool; can : bool; says : string }

(* The page's own rule and the server's, as they stood on main. *)
let before e ~worker ~me game =
  let participation = if worker then Ok true else match e.seat_of me with
    | Connected -> Ok true | Departed -> Ok false | Seat_unreadable why -> Error why in
  match participation with
  | Error _ -> Unreadable
  | Ok connected ->
    let machine = game <> None in
    let controller = Option.join game in
    let recoverable = match controller with None -> false | Some holder -> Option.is_some (gone e holder) in
    let can = connected && machine && (controller = None || controller = Some me || recoverable) in
    let says = if not machine then "no game" else if controller = None then "nobody"
      else if controller = Some me then "you" else if recoverable then "departed" else "another" in
    Seat { connected; can; says }

let now e ~worker ~me game =
  match screen_for e (if worker then Named_only else Checked_seat) me game with
  | Not_shown _ -> Unreadable
  | Shown { here; turn_now; can_move } ->
    Seat { connected = here; can = can_move; says = (match turn_now with
      | None -> "no game" | Some Nobodys -> "nobody" | Some Yours -> "you"
      | Some Left_behind -> "departed" | Some Anothers -> "another") }

(* What the machine then does with a key. *)
let key_works e ~worker ~me pad =
  let standing = if worker then Named_only else Checked_seat in
  match check e standing (Some me) Play (fun () -> Seen pad) with
  | Refuse _ -> false
  | Send word ->
    (match recheck (Some me) Play (Some word) (fun () -> Seen pad) with
     | Stop _ -> false
     | Go -> held_by_another pad me = None
     | Free_first holder -> held_by_another (if holds pad holder then None else pad) me = None)

let table = Hashtbl.create 16
let count name = Hashtbl.replace table name (1 + Option.value ~default:0 (Hashtbl.find_opt table name))
let ( let* ) list f = List.iter f list

let compare_all () =
  let phases = [ None; Some Offline; Some Running; Some Draining; Some Paused; Some Stopped; Some Crashed; Some Restarting ] in
  let keepers = [ Keeper_on_file; No_such_keeper; Keepers_unreadable ] in
  let accounts = [ No_accounts; No_such_account; Browser_account; Other_account; Expired_account; Accounts_unreadable "?" ] in
  let seats = [ Connected; Departed; Seat_unreadable "?" ] in
  let* worker = [ false; true ] in
  let* my_account = accounts in
  let* my_seat = seats in
  let* phase = phases in
  let* keeper = keepers in
  let* account = accounts in
  let* seat = seats in
  let by mine theirs name = if String.equal name "me" then mine else theirs in
  let e = { phase_of = by None phase; keeper_of = by No_such_keeper keeper; account_of = by my_account account;
            seat_of = by my_seat seat; people_here = (fun () -> People []) } in
  let* game = [ None; Some None; Some (Some "me"); Some (Some "holder") ] in
  let was = before e ~worker ~me:"me" game and is = now e ~worker ~me:"me" game in
  let who = if worker then "worker credential" else "play seat" in
  count (who ^ ": compared");
  (match game with
   | None -> ()
   | Some pad ->
     let works = key_works e ~worker ~me:"me" pad in
     let offers = function Seat { can; _ } -> can | Unreadable -> false in
     if offers is <> works then Alcotest.fail "the page now offers a key that the machine refuses";
     if offers was <> works then count (who ^ ": the page used to offer a key that the machine refuses"));
  if was <> is then begin
    count (who ^ ": another answer");
    if not worker then Alcotest.fail "a play seat reads another answer";
    match my_account, my_seat with
    | Browser_account, (Departed | Seat_unreadable _) | Accounts_unreadable _, _ -> ()
    | _ -> Alcotest.fail "another answer that nobody expected"
  end

let () =
  Alcotest.run "seat answers" [ "old and new", [ Alcotest.test_case "every fact" `Quick (fun () ->
    compare_all ();
    Hashtbl.iter (Printf.printf "RESULT %s: %d\n%!") table) ] ]
