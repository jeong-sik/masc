open Result.Syntax
module Pull = Lane_webhook_public_pull

type get = Pull.get
type batch = Pull.batch
let batch = Pull.batch

type field = { pointer : Json_pointer.t; allowed : string list }
type t = Fields of field list | Public_pull of Pull.repository

let parse ~protocol ~installation ~deliver_when = function
  | `String "github_public_pull_request" ->
      if not installation || protocol <> Webhook_protocol.Github_v1 then
        Error "github_public_pull_request requires an installation-owned github_v1 input"
      else
        let+ repo = Pull.repository deliver_when in
        Public_pull repo
  | `List (_ :: _ as items) ->
      let parse_field = function
        | `String path ->
            let+ pointer = Json_pointer.parse path in
            {pointer; allowed = Lane_webhook_condition.allowed_strings deliver_when path}
        | _ -> Error "turn_context fields must be JSON pointers" in
      let* fields = Masc_result_list.map parse_field items in
      let paths = List.map (fun field -> field.pointer) fields in
      if List.length paths <> List.length (List.sort_uniq Json_pointer.compare paths) then
        Error "turn_context names a JSON pointer twice"
      else Ok (Fields fields)
  | _ -> Error "turn_context requires a nonempty list of JSON pointers or github_public_pull_request"

let to_json = function
  | Fields fields ->
      `List (List.map (fun f -> `String (Json_pointer.to_string f.pointer)) fields)
  | Public_pull _ -> `String "github_public_pull_request"

(* A field carrying arbitrary outside text must stay behind the evidence
   tool. A string can only select one of the operator's literal choices. *)
let describe (batch : batch) context ~after_read ~event ~payload =
  match context with
  | Public_pull repo ->
      `Assoc ["github_pull_request", Pull.describe batch repo ~after_read ~event ~payload]
  | Fields fields ->
      let describe_field {pointer; allowed} =
        let value = match Json_pointer.find pointer payload with
          | Some ((`Bool _ | `Int _) as v) -> v
          | Some (`String v) when List.exists (String.equal v) allowed -> `String v
          | None -> `Assoc ["status", `String "missing"]
          | Some _ -> `Assoc ["status", `String "withheld"]
        in
        Json_pointer.to_string pointer, value in
      `Assoc ["fields", `Assoc (List.map describe_field fields)]
