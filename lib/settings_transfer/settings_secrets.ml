open Result.Syntax

type group =
  | Keeper_values
  | Provider_keys
  | Connector_tokens

let groups = [ Keeper_values; Provider_keys; Connector_tokens ]

let group_to_string = function
  | Keeper_values -> "keeper_values"
  | Provider_keys -> "provider_keys"
  | Connector_tokens -> "connector_tokens"
;;

let group_of_string text =
  List.find_opt (fun group -> String.equal (group_to_string group) text) groups
;;

type scope =
  | Every_keeper
  | One_keeper of string

type secret =
  | Env of
      { scope : scope
      ; name : string
      ; value : string
      }
  | File of
      { scope : scope
      ; path : string
      ; value : string
      }
  | References of
      { scope : scope
      ; text : string
      }
  | Provider_key of
      { provider : string
      ; key : string
      }
  | Discord_token of string
  | Telegram_token of string
  | Slack_app of
      { keeper : string
      ; app_id : string
      ; app_token : string
      ; bot_token : string
      }

let group = function
  | Env _ | File _ | References _ -> Keeper_values
  | Provider_key _ -> Provider_keys
  | Discord_token _ | Telegram_token _ | Slack_app _ -> Connector_tokens
;;

let slack_app_name keeper = "slack app: " ^ keeper

let name secret =
  let within scope rest =
    match scope with
    | Every_keeper -> "every Keeper: " ^ rest
    | One_keeper keeper -> keeper ^ ": " ^ rest
  in
  match secret with
  | Env { scope; name; value = _ } -> within scope name
  | File { scope; path; value = _ } -> within scope path
  | References { scope; text = _ } -> within scope Keeper_secret_ref.refs_file_name
  | Provider_key { provider; key = _ } -> "provider " ^ provider
  | Discord_token (_ : string) -> "discord"
  | Telegram_token (_ : string) -> "telegram"
  | Slack_app { keeper; app_id = _; app_token = _; bot_token = _ } -> slack_app_name keeper
;;

(* The rows. A value is any bytes, so each is written in Base64. *)

let env = "env"
let file = "file"
let references = "references"
let provider_key = "provider_key"
let discord_token = "discord_token"
let telegram_token = "telegram_token"
let slack_app = "slack_app"

let to_yojson secret =
  let row kind fields = `Assoc (("kind", `String kind) :: fields) in
  let text value = `String value in
  let bytes value = `String (Base64.encode_string value) in
  let keeper = function
    | Every_keeper -> `Null
    | One_keeper keeper -> text keeper
  in
  match secret with
  | Env { scope; name; value } ->
    row env [ "keeper", keeper scope; "name", text name; "value", bytes value ]
  | File { scope; path; value } ->
    row file [ "keeper", keeper scope; "path", text path; "value", bytes value ]
  | References { scope; text } -> row references [ "keeper", keeper scope; "text", bytes text ]
  | Provider_key { provider; key } ->
    row provider_key [ "provider", text provider; "key", bytes key ]
  | Discord_token token -> row discord_token [ "token", bytes token ]
  | Telegram_token token -> row telegram_token [ "token", bytes token ]
  | Slack_app { keeper; app_id; app_token; bot_token } ->
    row
      slack_app
      [ "keeper", text keeper
      ; "app_id", text app_id
      ; "app_token", bytes app_token
      ; "bot_token", bytes bot_token
      ]
;;

(* No reason repeats what was read: it may be a value. *)
let fields names json =
  match json with
  | `Assoc fields
    when List.equal
           String.equal
           (List.sort String.compare names)
           (List.sort String.compare (List.map fst fields)) ->
    Ok (fun name -> List.assoc name fields)
  | _ -> Error ("a row must have exactly: " ^ String.concat ", " names)
;;

let text name = function
  | `String value when String.is_valid_utf_8 value && not (String.equal value "") -> Ok value
  | _ -> Error (name ^ " must be a text")
;;

let bytes name = function
  | `String value ->
    Base64.decode value |> Result.map_error (fun (`Msg (_ : string)) -> name ^ " is not Base64")
  | _ -> Error (name ^ " must be a text")
;;

let scope = function
  | `Null -> Ok Every_keeper
  | json ->
    let* keeper = text "keeper" json in
    if Keeper_config.validate_name keeper
    then Ok (One_keeper keeper)
    else Error "keeper is not a Keeper name"
;;

let of_yojson json =
  let* kind =
    match json with
    | `Assoc row -> List.assoc_opt "kind" row |> Option.value ~default:`Null |> text "kind"
    | _ -> Error "a row must be an object"
  in
  let read names = fields ("kind" :: names) json in
  if String.equal kind env
  then
    let* field = read [ "keeper"; "name"; "value" ] in
    let* scope = scope (field "keeper") in
    let* name = text "name" (field "name") in
    let+ value = bytes "value" (field "value") in
    Env { scope; name; value }
  else if String.equal kind file
  then
    let* field = read [ "keeper"; "path"; "value" ] in
    let* scope = scope (field "keeper") in
    let* path = text "path" (field "path") in
    let+ value = bytes "value" (field "value") in
    File { scope; path; value }
  else if String.equal kind references
  then
    let* field = read [ "keeper"; "text" ] in
    let* scope = scope (field "keeper") in
    let+ text = bytes "text" (field "text") in
    References { scope; text }
  else if String.equal kind provider_key
  then
    let* field = read [ "provider"; "key" ] in
    let* provider = text "provider" (field "provider") in
    let+ key = bytes "key" (field "key") in
    Provider_key { provider; key }
  else if String.equal kind discord_token
  then
    let* field = read [ "token" ] in
    let+ token = bytes "token" (field "token") in
    Discord_token token
  else if String.equal kind telegram_token
  then
    let* field = read [ "token" ] in
    let+ token = bytes "token" (field "token") in
    Telegram_token token
  else if String.equal kind slack_app
  then
    let* field = read [ "keeper"; "app_id"; "app_token"; "bot_token" ] in
    let* keeper = text "keeper" (field "keeper") in
    let* app_id = text "app_id" (field "app_id") in
    let* app_token = bytes "app_token" (field "app_token") in
    let+ bot_token = bytes "bot_token" (field "bot_token") in
    Slack_app { keeper; app_id; app_token; bot_token }
  else Error "this release does not know one of its kinds"
;;

let all_of_yojson = function
  | `List rows ->
    let* secrets =
      List.fold_right
        (fun row rest ->
          let* rest = rest in
          let+ secret = of_yojson row in
          secret :: rest)
        rows
        (Ok [])
    in
    let names = List.map name secrets in
    if List.compare_lengths names (List.sort_uniq String.compare names) = 0
    then Ok secrets
    else Error "one secret is in it twice"
  | _ -> Error "it must hold a list"
;;

(* The seal *)

type passphrase = string

let shortest_passphrase = 12

let passphrase_of_string text =
  if String.length text < shortest_passphrase
  then Error (Printf.sprintf "the passphrase must have at least %d characters" shortest_passphrase)
  else Ok text
;;

type open_error =
  | Not_this_file of string
  | Not_opened

let open_error_to_string = function
  | Not_this_file reason -> "this is not a file of masc secrets that this release reads: " ^ reason
  | Not_opened -> "the passphrase is another one, or the file was changed"
;;

let file_kind = "masc.settings_secrets"
let schema_version = 1

(* The first of the scrypt settings in the OWASP Password Storage Cheat Sheet.
   They belong to [schema_version] and are not read from the file, where a
   changed one could ask for any amount of memory. *)
let scrypt_n = 1 lsl 17
let scrypt_r = 8
let scrypt_p = 1
let key_bytes = 32l
let salt_bytes = 16
let nonce_bytes = 12

module Aead = Mirage_crypto.Chacha20

let key passphrase ~salt =
  Scrypt.scrypt
    ~password:passphrase
    ~salt
    ~n:scrypt_n
    ~r:scrypt_r
    ~p:scrypt_p
    ~dk_len:key_bytes
  |> Aead.of_secret
;;

let header = [ "kind", `String file_kind; "schema_version", `Int schema_version ]
let adata = Yojson.Safe.to_string (`Assoc header)

let seal passphrase secrets =
  let salt = Crypto_rng.generate salt_bytes in
  let nonce = Crypto_rng.generate nonce_bytes in
  let sealed =
    `List (List.map to_yojson secrets)
    |> Yojson.Safe.to_string
    |> Aead.authenticate_encrypt ~key:(key passphrase ~salt) ~nonce ~adata
  in
  let bytes value = `String (Base64.encode_string value) in
  `Assoc (header @ [ "salt", bytes salt; "nonce", bytes nonce; "sealed", bytes sealed ])
;;

let unseal passphrase json =
  let refuse result = Result.map_error (fun reason -> Not_this_file reason) result in
  let* field = fields (List.map fst header @ [ "salt"; "nonce"; "sealed" ]) json |> refuse in
  let* () =
    if List.for_all (fun (name, value) -> Yojson.Safe.equal (field name) value) header
    then Ok ()
    else Error (Not_this_file "another kind or version")
  in
  let sized name expected =
    let* value = bytes name (field name) in
    if String.length value = expected then Ok value else Error (name ^ " has another length")
  in
  let* salt = sized "salt" salt_bytes |> refuse in
  let* nonce = sized "nonce" nonce_bytes |> refuse in
  let* sealed = bytes "sealed" (field "sealed") |> refuse in
  match Aead.authenticate_decrypt ~key:(key passphrase ~salt) ~nonce ~adata sealed with
  | None -> Error Not_opened
  | Some rows ->
    (match Yojson.Safe.from_string rows with
     | json -> all_of_yojson json |> refuse
     | exception Yojson.Json_error (_ : string) -> Error (Not_this_file "its rows do not read"))
;;
