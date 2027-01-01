(* Replays the keys a DOS lane pressed between two of its own checkpoints and
   records, for every key, what the screen and the keyboard do over a long
   stretch with no further input. The records answer one question offline:
   when did a press stop before the screen it was waiting for had arrived?
   See README.md. *)

(* The lane reads the machine once per this many steps, and so does every
   trace here, so a rule read off a trace sees what the lane saw. *)
let chunk = Dos_lane.settle_chunk

(* Dos_lane.checkpoint_format: the lane's own number in the checkpoint
   header. The snapshot inside carries Dos_snapshot.format_version. *)
let format = 1

type entry = { step : int; who : string; key : string }

let entry_of_json : Yojson.Safe.t -> entry option = function
  | `Assoc fields ->
    (match
       ( List.assoc_opt "step" fields
       , List.assoc_opt "who" fields
       , List.assoc_opt "key" fields )
     with
     | Some (`Int step), Some (`String who), Some (`String key) -> Some { step; who; key }
     | _ -> None)
  | _ -> None
;;

let entry_to_json e : Yojson.Safe.t =
  `Assoc [ ("step", `Int e.step); ("who", `String e.who); ("key", `String e.key) ]
;;

(* A checkpoint's keys mean something only for the program they were pressed
   in: its name and the folder its saves are kept under. *)
type run = { program : string; saves : string; steps : int; keys : entry array }

let read_checkpoint ~dir name =
  let slot =
    match Machine_checkpoint.slot_of_string name with
    | Ok slot -> slot
    | Error message -> failwith message
  in
  match Machine_checkpoint.read ~dir slot ~machine:Machine_checkpoint.Dos ~format with
  | Error e -> failwith (name ^ ": " ^ Machine_checkpoint.error_to_string e)
  | Ok c ->
    (* What the meta says (Dos_lane.checkpoint_meta): the lane's step count
       and every key pressed before the save, oldest first. *)
    (match c.meta with
     | `Assoc fields ->
       (match
          ( List.assoc_opt "program" fields
          , List.assoc_opt "saves" fields
          , List.assoc_opt "steps" fields
          , List.assoc_opt "ledger" fields )
        with
        | Some (`String program), Some (`String saves), Some (`Int steps), Some (`List items) ->
          let entries = List.filter_map entry_of_json items in
          if List.length entries <> List.length items
          then failwith (name ^ ": a ledger line does not read")
          else ({ program; saves; steps; keys = Array.of_list entries }, c.machine_bytes)
        | _ -> failwith (name ^ ": the meta has no program, saves, steps or ledger"))
     | _ -> failwith (name ^ ": the meta is not an object"))
;;

(* [a] comes before [b] on one run when they hold the same program, [a]'s keys
   are [b]'s first keys and [a] was saved before [b]'s next key. The machine
   takes no input but keys, so replaying [b]'s remaining keys at their steps
   from [a] passes through [b]'s state. *)
let precedes a b =
  let n = Array.length a.keys in
  (* From the last key back: two runs usually part before it. *)
  let rec same i = i < 0 || (a.keys.(i) = b.keys.(i) && same (i - 1)) in
  a.program = b.program && a.saves = b.saves
  && n <= Array.length b.keys
  && same (n - 1)
  && (n = 0 || a.steps >= a.keys.(n - 1).step)
  && a.steps <= (if n < Array.length b.keys then b.keys.(n).step else b.steps)
;;

let save_exn m =
  match Dos_snapshot.save m with
  | Ok bytes -> bytes
  | Error e -> failwith (Dos_snapshot.save_error_to_string e)
;;

let restore_exn bytes =
  match Dos_snapshot.restore bytes with
  | Ok m -> m
  | Error e -> failwith (Dos_snapshot.error_to_string e)
;;

(* A click is in the ledger as "mouse(x,y,buttons)" and is not a key: the
   lane splits its run in two by what it saw, which the ledger does not say.
   A segment with one is refused. *)
let key_word = function
  | "\n" -> 0x1C0A (* Older ledgers stored Ctrl+Enter as literal LF. *)
  | name ->
    (match Dos_machine.key_of_string name with
     | Ok word -> word
     | Error message -> failwith message)
;;

(* The lane takes the sound a run made after every call (Dos_lane.record_sound),
   and a snapshot holds what was not taken. Taking it after every run keeps
   the replay's machine like the lane's at each save. *)
let drop_sound m = ignore (Dos_machine.take_audio m : Bytes.t option)

(* Runs to [target] in [chunk]-step runs counted from [from], where the
   last key was pressed: the lane cuts a key's run the same way. *)
let run_to m ~steps ~from ~target =
  if !steps > target then failwith (Printf.sprintf "at step %d, past %d" !steps target);
  while !steps < target && not (Dos_machine.exited m) do
    let into = (!steps - from) mod chunk in
    let run = min (chunk - into) (target - !steps) in
    let r = Dos_machine.run_until m ~max_steps:run ~stop:(fun _ -> false) in
    drop_sound m;
    steps := !steps + r.Dos_machine.machine_steps
  done;
  if !steps <> target
  then failwith (Printf.sprintf "the program exited at step %d, before %d" !steps target)
;;

let ranges sorted =
  let close acc = function None -> acc | Some (a, b) -> `List [ `Int a; `Int b ] :: acc in
  let rec go acc current = function
    | [] -> List.rev (close acc current)
    | x :: rest ->
      (match current with
       | Some (a, b) when x = b + 1 -> go acc (Some (a, x)) rest
       | _ -> go (close acc current) (Some (x, x)) rest)
  in
  `List (go [] None sorted)
;;

(* Presses [word] on a copy of the machine and watches it for [window]
   steps in [chunk]-step runs. Per run [i] (0 is the first after the key):
   the screen digest when it changed, whether the guest found the keyboard
   ring empty during it ([input_requests] grew), and whether its last look
   at the keyboard found it empty ([kbd_waiting]). *)
let trace ~window bytes word =
  let m = restore_exn bytes in
  Dos_machine.push_key m word;
  let digest0 = Dos_machine.screen_digest m in
  let previous = ref digest0 in
  let changes = ref [] and asked = ref [] and waiting = ref [] in
  let index = ref 0 and ran = ref 0 and exited = ref None in
  while !ran < window && Option.is_none !exited do
    let before = Dos_machine.input_requests m in
    let r = Dos_machine.run_until m ~max_steps:chunk ~stop:(fun _ -> false) in
    drop_sound m;
    ran := !ran + r.Dos_machine.machine_steps;
    let now = Dos_machine.screen_digest m in
    if now <> !previous then changes := `List [ `Int !index; `Int now ] :: !changes;
    previous := now;
    if Dos_machine.input_requests m > before then asked := !index :: !asked;
    if Dos_machine.kbd_waiting m then waiting := !index :: !waiting;
    if Dos_machine.exited m then exited := Some !index;
    incr index
  done;
  [ ("digest0", `Int digest0)
  ; ("runs", `Int !index)
  ; ("changes", `List (List.rev !changes))
  ; ("asked", ranges (List.rev !asked))
  ; ("waiting", ranges (List.rev !waiting))
  ; ("exited", match !exited with None -> `Null | Some i -> `Int i)
  ]
;;

let emit oc fields =
  output_string oc (Yojson.Safe.to_string (`Assoc fields));
  output_char oc '\n';
  flush oc
;;

let replay ~dir ~from_ ~to_ ~window ~out =
  let a, a_bytes = read_checkpoint ~dir from_ in
  let b, b_bytes = read_checkpoint ~dir to_ in
  if not (precedes a b)
  then failwith (from_ ^ " does not come before " ^ to_ ^ " on one run");
  let first = Array.length a.keys and last = Array.length b.keys - 1 in
  (* Every name is read before the first record, so a refused segment leaves
     no traces behind. *)
  let pressed = List.init (last - first + 1) (fun i ->
    let e = b.keys.(first + i) in
    (first + i, e, key_word e.key))
  in
  let oc = open_out_gen [ Open_append; Open_creat; Open_wronly ] 0o644 out in
  let m = restore_exn a_bytes in
  let steps = ref a.steps and from = ref a.steps in
  List.iter (fun (i, e, word) ->
    run_to m ~steps ~from:!from ~target:e.step;
    let traced = trace ~window (save_exn m) word in
    Dos_machine.push_key m word;
    from := !steps;
    (* The run the lane gave this key and whatever ran after it before the
       next key or the save: a press, then maybe steps or waits. *)
    let until = if i < last then b.keys.(i + 1).step else b.steps in
    emit oc
      ([ ("kind", `String "key")
       ; ("from", `String from_)
       ; ("to", `String to_)
       ; ("index", `Int i)
       ; ("entry", entry_to_json e)
       ; ("ran_before_next", `Int (until - e.step))
       ; ("chunk", `Int chunk)
       ]
       @ traced))
    pressed;
  run_to m ~steps ~from:!from ~target:b.steps;
  (* [b] is the replay's witness: Dos_snapshot gives the same bytes for the
     same machine. [b] is saved again here first: its header names the core
     that wrote it, and the server's core may differ from this build's. *)
  let recorded = restore_exn b_bytes in
  let same = String.equal (save_exn m) (save_exn recorded) in
  let screen_same = Dos_machine.screen_digest m = Dos_machine.screen_digest recorded in
  emit oc
    [ ("kind", `String "witness")
    ; ("from", `String from_)
    ; ("to", `String to_)
    ; ("keys", `Int (List.length pressed))
    ; ("bytes_equal", `Bool same)
    ; ("screen_equal", `Bool screen_same)
    ];
  close_out oc;
  Printf.eprintf "%s -> %s: %d keys, bytes %s, screen %s\n%!" from_ to_
    (List.length pressed)
    (if same then "equal" else "differ")
    (if screen_same then "equal" else "differ")
;;

(* For each named checkpoint, the nearest later one on the same run at most
   [max_keys] keys away. Two checkpoints with the same keys give one pair. A
   checkpoint this core cannot restore is named on stderr and left out. *)
let print_pairs ~dir ~max_keys names =
  let readable =
    List.filter_map
      (fun name ->
        match
          let run, bytes = read_checkpoint ~dir name in
          ignore (restore_exn bytes : Dos_machine.t);
          (name, run)
        with
        | row -> Some row
        | exception Failure reason ->
          Printf.eprintf "left out %s: %s\n%!" name reason;
          None)
      names
  in
  let printed = Hashtbl.create 64 in
  List.iter
    (fun (a_name, a) ->
      let gap b = Array.length b.keys - Array.length a.keys in
      let nearest =
        List.fold_left
          (fun best (b_name, b) ->
            let near =
              gap b > 0 && gap b <= max_keys
              && (match best with None -> true | Some (_, nearer) -> gap b < gap nearer)
            in
            if near && precedes a b then Some (b_name, b) else best)
          None readable
      in
      match nearest with
      | None -> ()
      | Some (b_name, b) ->
        let segment = Digest.string (Marshal.to_string (a.program, a.saves, a.keys, b.keys) []) in
        if not (Hashtbl.mem printed segment) then begin
          Hashtbl.add printed segment ();
          Printf.printf "%s\t%s\t%d\n%!" a_name b_name (gap b)
        end)
    readable
;;

let usage =
  "dos_settle_replay pairs DIR MAX_KEYS < NAMES\n\
   dos_settle_replay replay DIR FROM TO OUT.jsonl WINDOW_STEPS"
;;

let () =
  match Array.to_list Sys.argv with
  | [ _; "pairs"; dir; max_keys ] when Option.is_some (int_of_string_opt max_keys) ->
    print_pairs ~dir ~max_keys:(int_of_string max_keys) (In_channel.input_lines stdin)
  | [ _; "replay"; dir; from_; to_; out; window ]
    when Option.is_some (int_of_string_opt window) ->
    replay ~dir ~from_ ~to_ ~window:(int_of_string window) ~out
  | _ ->
    prerr_endline usage;
    exit 2
;;
