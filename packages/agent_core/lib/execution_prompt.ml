module Sha = Agent_core_sha256
module Law = Agent_lifecycle_laws.Prompt

type t = { index : int; digest : Sha.t }

let fingerprint run_id index message =
  let payload = `List [`String run_id; `Int index; History.message_to_json message] in
  Sha.digest_string (Yojson.Safe.to_string payload)
;;

let create ~run_id ~index message = {index; digest = fingerprint run_id index message}

let to_yojson input =
  `Assoc ["index", `Int input.index; "sha256", `String (Sha.to_hex input.digest)]
;;

let of_yojson json =
  let open Result.Syntax in
  let* fields = Execution_json.object_fields ~context:"execution prompt"
      ~required:["index"; "sha256"] ~optional:[] json in
  let* index = Execution_json.int_field "index" fields in
  let* hex = Execution_json.string_field "sha256" fields in
  if index < 0 then Error "negative execution prompt position"
  else
    match Sha.consistent_of_hex_opt hex with
    | Some digest when String.equal (Sha.to_hex digest) hex -> Ok {index; digest}
    | Some _ | None -> Error "invalid execution prompt digest"
;;

let verify ~run_id ~first_message ~messages ~supplied input =
  let lookup index =
    let place = index - first_message in
    if place < 0 then None else
    match List.nth_opt messages place with
    | Some (message : Types.message) when Llm_provider.Message_origin_lowering.is_caller_query message ->
      Some message
    | Some _ | None -> None in
  let matches (message : Types.message) blocks = message.content = blocks in
  let binding = Option.map (fun p -> p.index, p.digest) input in
  let invalid detail = Error (Error.Config (Error.InvalidConfig
      { field = "execution_store.resume"; detail })) in
  match Law.verify lookup (fingerprint run_id) Sha.equal matches binding supplied with
  | Valid -> Ok ()
  | Unbound -> invalid "execution locator has no original input"
  | Missing -> invalid "restored checkpoint has no user message at the saved position"
  | Changed -> invalid "restored input no longer matches its run and position"
  | Different -> invalid "resume input differs from the original user prompt"
;;
