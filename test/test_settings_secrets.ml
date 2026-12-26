module Secrets = Masc.Settings_secrets

let passphrase text =
  match Secrets.passphrase_of_string text with
  | Ok passphrase -> passphrase
  | Error reason -> Alcotest.fail reason
;;

let secrets =
  [ Secrets.Env { scope = Every_keeper; name = "SHARED"; value = "shared value" }
  ; Secrets.Env { scope = One_keeper "alpha"; name = "OWN"; value = "" }
  ; Secrets.Env { scope = One_keeper "slack"; name = "alpha"; value = "own" }
    (* The server that wrote the file had a Keeper of this name. *)
  ; Secrets.Env { scope = One_keeper "docker"; name = "OWN"; value = "refused here" }
  ; Secrets.File { scope = One_keeper "alpha"; path = "/run/key"; value = "\255\001\n" }
  ; Secrets.References { scope = Every_keeper; text = "[env]\nA = \"op://v/i/f\"\n" }
  ; Secrets.Provider_key { provider = "fixture"; key = "fixture-key" }
  ; Secrets.Discord_token "fixture-discord"
  ; Secrets.Telegram_token "fixture-telegram"
  ; Secrets.Slack_app
      { keeper = "alpha"; app_id = "A1"; app_token = "fixture-app"; bot_token = "fixture-bot" }
  ]
;;

let opened = function
  | Ok (_ : Secrets.secret list) -> "opened"
  | Error Secrets.Not_opened -> "not opened"
  | Error (Secrets.Not_this_file (_ : string)) -> "not this file"
;;

(* The key takes seconds to derive, so one sealed file serves every check. *)
let test_seal () =
  let mine = passphrase "correct horse battery" in
  let file = Secrets.seal mine secrets in
  (match Secrets.unseal mine file with
   | Ok read -> Alcotest.(check bool) "every secret comes back as it was" true (read = secrets)
   | Error error -> Alcotest.fail (Secrets.open_error_to_string error));
  Alcotest.(check (list string))
    "outside the seal there is the kind, the version and what opens it"
    [ "kind"; "schema_version"; "salt"; "nonce"; "sealed" ]
    (match file with
     | `Assoc fields -> List.map fst fields
     | _ -> []);
  Alcotest.(check string)
    "another passphrase opens nothing"
    "not opened"
    (opened (Secrets.unseal (passphrase "correct horse batterz") file));
  let with_field name value =
    match file with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (field, was) -> field, if String.equal field name then value was else was)
           fields)
    | other -> other
  in
  let flipped = function
    | `String text ->
      `String ((if text.[0] = 'A' then "B" else "A") ^ String.sub text 1 (String.length text - 1))
    | other -> other
  in
  Alcotest.(check string)
    "a changed file opens nothing"
    "not opened"
    (opened (Secrets.unseal mine (with_field "sealed" flipped)));
  Alcotest.(check string)
    "another version is not tried"
    "not this file"
    (opened (Secrets.unseal mine (with_field "schema_version" (fun _ -> `Int 2))))
;;

let test_names () =
  let names = List.map Secrets.name secrets in
  Alcotest.(check int)
    "each has a name of its own"
    (List.length names)
    (List.length (List.sort_uniq String.compare names));
  Alcotest.(check bool)
    "a short passphrase is refused"
    true
    (Result.is_error
       (Secrets.passphrase_of_string (String.make (Secrets.shortest_passphrase - 1) 'a')))
;;

let () =
  Alcotest.run
    "Settings_secrets"
    [ ( "secrets"
      , [ Alcotest.test_case "names and passphrase" `Quick test_names
        ; Alcotest.test_case "seal" `Quick test_seal
        ] )
    ]
;;
