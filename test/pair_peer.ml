[@@@warning "-9-26-27-32-33-34-35-37-39-40-41-42-69-70"]
(* Scratch: every command goes to the new peer, which talks to the test's ego.
   What ego was sent and what it answered is then played to main's peer, and the
   two answers are compared. *)
module New = Masc.Browser_ego_peer
module Old = Old_browser_ego_peer
module Live = Masc.Browser_live_peer
type run_failure = New.run_failure = Exited of { code : int; output : string } | Signaled of int | Timed_out
  | Output_exceeded | Unobserved of string | Unstarted of string
type downloads = New.downloads = { root : string; publish : string -> (Yojson.Safe.t, string) result }
type space_target = New.space_target = By_name of string | By_id of int
type 'why look = 'why New.look = No_user_owned_match | User_owned_matches of int list | Listing_unavailable of 'why
let result_marker = New.result_marker
let observe_space = New.observe_space
let claim_space = New.claim_space

let seen : (string, int) Hashtbl.t = Hashtbl.create 97
let count name = Hashtbl.replace seen name (1 + Option.value ~default:0 (Hashtbl.find_opt seen name))
let () = at_exit (fun () ->
  Hashtbl.fold (fun k v l -> (k, v) :: l) seen [] |> List.sort compare
  |> List.iter (fun (k, v) -> Printf.printf "RESULT %s: %d\n" k v); flush stdout)

(* UUIDs and nonces are drawn anew by each peer. They are matched by place. *)
let tokens text =
  let n = String.length text in
  let hex c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') in
  let rec at i acc = if i >= n then List.rev acc else if not (hex text.[i]) then at (i + 1) acc else
    let j = ref i in
    while !j < n && (hex text.[!j] || text.[!j] = '-') do incr j done;
    let run = String.sub text i (!j - i) in
    let uuid = String.length run = 36 && List.map String.length (String.split_on_char '-' run) = [8;4;4;4;12] in
    let nonce = String.length run = 32 && not (String.contains run '-') in
    at !j (if uuid || nonce then (i, run) :: acc else acc) in
  at 0 []
let rewrite f text =
  let b = Buffer.create (String.length text) in
  let last = List.fold_left (fun from (i, run) ->
    Buffer.add_string b (String.sub text from (i - from)); Buffer.add_string b (f run); i + String.length run) 0 (tokens text) in
  Buffer.add_string b (String.sub text last (String.length text - last)); Buffer.contents b

exception Different of string
type answer = Gave of (string, New.run_failure) result | Raised of exn
type ran = { native : bool; window : float; script : string; answer : answer }
type tape = { runs : ran Queue.t; clock : float Queue.t; mutable last : float; saved : (string * (Yojson.Safe.t, string) result) Queue.t;
  names : (string, string) Hashtbl.t; mutable depth : int; mutable lost : bool; mutable problem : string option }
type t = { fresh : New.t; was : Old.t; tape : tape }
let differ tape why = if tape.problem = None then tape.problem <- Some why; raise (Different why)
let old_failure : New.run_failure -> Old.run_failure = function
  | Exited { code; output } -> Exited { code; output } | Signaled n -> Signaled n | Timed_out -> Timed_out
  | Output_exceeded -> Output_exceeded | Unobserved d -> Unobserved d | Unstarted d -> Unstarted d
let translate tape = rewrite (fun run -> Option.value ~default:run (Hashtbl.find_opt tape.names run))
let align tape fresh was = if not (String.equal fresh was) then begin
  if rewrite (fun _ -> "<id>") fresh <> rewrite (fun _ -> "<id>") was then differ tape (Printf.sprintf "another script\nnew: %s\nold: %s" fresh was);
  List.iter2 (fun (_, a) (_, b) -> Hashtbl.replace tape.names a b) (tokens fresh) (tokens was) end
let replay tape native window script = match Queue.take_opt tape.runs with
  | None -> differ tape "the old one ran one more script"
  | Some ran ->
    if ran.native <> native || Float.abs (ran.window -. window) > 1e-9 then differ tape "another runner or window";
    align tape ran.script script;
    match ran.answer with Raised e -> raise e | Gave (Ok text) -> Ok (translate tape text)
      | Gave (Error failure) -> Error (old_failure failure)

let show_yojson json = Yojson.Safe.to_string json
let show_result = function
  | Ok value -> "ok " ^ show_yojson value
  | Error (Live.Before_effect m) -> "before " ^ m
  | Error (Live.Outcome_unknown m) -> "unknown " ^ m
  | Error (Live.Partial_failure { tab_id; message; receipt }) -> Printf.sprintf "partial %d %s %s" tab_id message (show_yojson receipt)
  | Error (Live.Observed_failure { disposition; message; receipt }) -> Printf.sprintf "observed %s %s %s"
      (match disposition with Not_started -> "not started" | Uncertain -> "uncertain") message (show_yojson receipt)
let kind text = match String.index_opt text ' ' with Some i when String.length text > 9 && String.sub text 0 8 = "observed" ->
    if String.sub text 9 3 = "not" then "observed, not started" else "observed, uncertain"
  | Some i -> String.sub text 0 i | None -> text

(* [files]: the answer rests on a file that the new peer already took. *)
let both ?(files=false) t what ~fresh ~was =
  let tape = t.tape in
  tape.depth <- tape.depth + 1;
  let first = Fun.protect ~finally:(fun () -> tape.depth <- tape.depth - 1) (fun () ->
    match fresh t.fresh with value -> Ok value | exception e -> Error e) in
  let give () = match first with Ok value -> value | Error e -> raise e in
  if tape.depth > 0 then (tape.lost <- true; count "not compared: a command inside a command"; give ())
  else if tape.lost then (Queue.clear tape.runs; count "not compared: after a command inside a command"; give ())
  else begin
    tape.problem <- None;
    let second = match was t.was with value -> Ok value | exception e -> Error e in
    let left = Queue.length tape.runs in
    Queue.clear tape.runs; Queue.clear tape.clock; Queue.clear tape.saved;
    let status_new = New.input_status t.fresh and status_old = Old.input_status t.was in
    let show_status s = match s with
      | Masc.Browser_ego_input.Ready Command_settled -> "settled"
      | Ready (Release_uncertain p) -> String.concat " / " ["uncertain"; p.generation; p.command_id; p.page_label]
      | Uncertain p -> String.concat " / " ["pending"; p.generation; p.command_id; p.page_label] in
    (* Each peer draws its own number for an input. The first time they meet they
       are taken as a pair; from then on the pair must hold. *)
    let drawn s = match s with
      | Masc.Browser_ego_input.Ready Command_settled -> None
      | Ready (Release_uncertain p) | Uncertain p -> Some p.generation in
    (match drawn status_new, drawn status_old with
     | Some a, Some b when not (Hashtbl.mem tape.names a) ->
       if Hashtbl.fold (fun _ known found -> found || known = b) tape.names false then
         Alcotest.failf "DIFFERENT input state: %s is another input" b;
       Hashtbl.replace tape.names a b
     | (Some _ | None), (Some _ | None) -> ());
    count (match status_old with Ready Command_settled -> "input: settled" | Ready (Release_uncertain _) -> "input: uncertain" | Uncertain _ -> "input: pending");
    let a = match first with Ok v -> translate tape (what v) | Error e -> "raised " ^ Printexc.to_string e
    and b = match second with Ok v -> what v | Error e -> "raised " ^ Printexc.to_string e in
    if files then (count (if a = b then "COMPARED with files" else "not compared: a file was taken"); give ())
    else begin
      count "COMPARED";
      (match first with Ok _ -> count ("answers: " ^ kind a) | Error _ -> count "answers: raised");
      (match tape.problem with Some why -> Alcotest.failf "DIFFERENT: %s" why | None -> ());
      if left <> 0 then Alcotest.failf "DIFFERENT: the old one ran %d scripts fewer" left;
      if a <> b then Alcotest.failf "DIFFERENT answer\nnew: %s\nold: %s" a b;
      if translate tape (show_status status_new) <> show_status status_old then
        Alcotest.failf "DIFFERENT input state\nnew: %s\nold: %s" (show_status status_new) (show_status status_old);
      give ()
    end
  end

let open_space ~run ~run_native ~now ~admission ~version ~capture_directory ~downloads =
  let tape = { runs = Queue.create (); clock = Queue.create (); last = 0.; saved = Queue.create ();
    names = Hashtbl.create 7; depth = 0; lost = false; problem = None } in
  let record native window script ask = match ask () with
    | answer -> Queue.add { native; window; script; answer = Gave answer } tape.runs; answer
    | exception e -> Queue.add { native; window; script; answer = Raised e } tape.runs; raise e in
  let fresh = New.open_space ~run:(fun ~window_s script -> record false window_s script (fun () -> run ~window_s script))
    ~run_native:(fun script -> record true 0. script (fun () -> run_native script))
    ~now:(fun () -> let at = now () in Queue.add at tape.clock; at) ~admission ~version ~capture_directory
    ~downloads:{ downloads with publish = (fun path -> let r = downloads.publish path in Queue.add (path, r) tape.saved; r) } in
  let was = Old.open_space ~run:(fun ~window_s script -> replay tape false window_s script)
    ~run_native:(fun script -> replay tape true 0. script)
    ~now:(fun () -> (match Queue.take_opt tape.clock with Some at -> tape.last <- at | None -> ()); tape.last)
    ~admission ~version ~capture_directory
    ~downloads:{ Old.root = downloads.root; publish = (fun path -> match Queue.take_opt tape.saved with
      | Some (known, r) when known = path -> r | Some _ | None -> differ tape "another file was published") } in
  count "COMPARED";
  Queue.clear tape.runs; Queue.clear tape.clock;
  match fresh, was with
  | Ok fresh, Ok was -> Ok { fresh; was; tape }
  | Error a, Error b -> if a <> b then Alcotest.failf "DIFFERENT opening\nnew: %s\nold: %s" a b; Error a
  | Ok _, Error b -> Alcotest.failf "DIFFERENT opening: the old one refused: %s" b
  | Error a, Ok _ -> Alcotest.failf "DIFFERENT opening: the new one refused: %s" a

let space_id t = New.space_id t.fresh
let space t = New.space t.fresh
let space_observation t = New.space_observation t.fresh
let space_presence t = New.space_presence t.fresh
let input_status t = New.input_status t.fresh
let unit_shown = function Ok () -> "ok" | Error d -> "error " ^ d
let finish t = both t unit_shown ~fresh:New.finish ~was:Old.finish
let retirement_settlement t = both t unit_shown ~fresh:New.retirement_settlement ~was:Old.retirement_settlement
let next = ref 0
let dispatch ?command_id ?actor t ~verb args =
  let command_id = match command_id with Some id -> id | None -> incr next; Printf.sprintf "command-%d" !next in
  let files = match (verb : Live.verb) with Page_capture | Page_downloads -> true
    | Page_native_workflow | Browser_info | Tabs_list | Page_read | Page_elements | Page_scene | Page_interact | Page_act
    | Page_goto | Page_context | Page_snapshot | Page_cookies | Page_network | Page_console -> false in
  both ~files t show_result ~fresh:(fun p -> New.dispatch ~command_id ?actor p ~verb args)
    ~was:(fun p -> Old.dispatch ~command_id ?actor p ~verb args)
let with_session_state t ~sdk_process_started_at result =
  both t show_result ~fresh:(fun p -> New.with_session_state p ~sdk_process_started_at result)
    ~was:(fun p -> Old.with_session_state p ~sdk_process_started_at
      (match result with
       | Ok v -> Ok (Yojson.Safe.from_string (translate t.tape (show_yojson v)))
       | Error (Live.Partial_failure p) -> Error (Live.Partial_failure { p with receipt = Yojson.Safe.from_string (translate t.tape (show_yojson p.receipt)) })
       | Error (Live.Observed_failure p) -> Error (Live.Observed_failure { p with receipt = Yojson.Safe.from_string (translate t.tape (show_yojson p.receipt)) })
       | Error (Live.Before_effect _ | Live.Outcome_unknown _) as e -> e))
