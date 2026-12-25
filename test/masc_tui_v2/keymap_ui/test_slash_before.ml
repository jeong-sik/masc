module Slash = Masc_tui_keymap.Slash
module Say = Masc_tui_core.Say

let subcommands command =
  Slash.complete ~prefix:(command ^ " ")
  |> List.filter_map (fun full ->
         match String.split_on_char ' ' full with [ _; word ] -> Some word | _ -> None)

let commands =
  List.map (fun (spec : Slash.spec) -> spec.name) Slash.all
  @ [ "/boot"; "/paste-img"; "/score"; "/nothing"; "/GATE"; "/Browser" ]

let tokens =
  [ "0"; "1"; "7"; "01"; "0x1"; "-1"; "x"; "a,b"; ","; "all"; "Last"; "content"; "REGIONS";
    "open"; "true"; "manual"; "Auto"; "yolo"; "full"; "ko-kr"; "midnight"; "scroll"; "{\"k\":" ]

let rec sequences n =
  if n = 0 then [ [] ]
  else
    let shorter = sequences (n - 1) in
    let longest = List.filter (fun s -> List.length s = n - 1) shorter in
    shorter @ List.concat_map (fun s -> List.map (fun token -> token :: s) tokens) longest

let kind = function
  | Ok _ -> "ok"
  | Error Slash.Not_a_slash_command -> "not a command"
  | Error Slash.Empty_command -> "empty"
  | Error (Slash.Unknown_command _) -> "unknown"
  | Error (Slash.Unexpected_argument _) -> "unexpected"
  | Error (Slash.Invalid_argument _) -> "invalid"

let shown = function
  | Error (Slash.Unexpected_argument { command; arg }) -> Printf.sprintf "%s + %S" command arg
  | Error (Slash.Invalid_argument { command; expected; got }) ->
      Printf.sprintf "%s wants %s | %s, got %S" command expected.Say.ko expected.Say.en got
  | other -> kind other

let () =
  let tried = ref 0 and same = ref 0 and accepted_apart = ref 0 in
  let apart = Hashtbl.create 64 in
  let try_ where input =
    incr tried;
    let before = Slash_before.parse input and after = Slash.parse input in
    if before = after then incr same
    else begin
      if Result.is_ok before || Result.is_ok after then incr accepted_apart;
      let key = (where, kind before, kind after) in
      match Hashtbl.find_opt apart key with
      | Some (count, example) -> Hashtbl.replace apart key (count + 1, example)
      | None -> Hashtbl.add apart key (1, (input, shown before, shown after))
    end
  in
  let long = sequences 3 and longer = sequences 4 in
  List.iter
    (fun command ->
      List.iter (fun words -> try_ command (String.concat " " (command :: words))) long;
      List.iter
        (fun sub ->
          let sequences = if String.equal command "/addon" then longer else long in
          List.iter
            (fun words ->
              try_ (command ^ " " ^ sub) (String.concat "  " (command :: sub :: words)))
            sequences)
        (subcommands command))
    commands;
  List.iter (try_ "edges") [ ""; "/"; " / "; "gate"; " /help "; "/ help"; "//"; "/help\tx"; "/gate\nmode manual" ];
  Hashtbl.fold (fun key value rows -> (key, value) :: rows) apart []
  |> List.sort compare
  |> List.iter (fun ((where, before, after), (count, (input, was, now))) ->
         Printf.printf "APART %s: %s -> %s, %d inputs, %S\n   was %s\n   now %s\n" where before
           after count input was now);
  Printf.printf "TRIED %d SAME %d ACCEPTED-APART %d\n%!" !tried !same !accepted_apart
