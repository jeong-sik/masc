open Result.Syntax

type creation = {
  id : string;
  name : string;
  description : string;
  instructions : string;
  goals : string list;
}

type outcome = Created | Refused of string

let path = "/graphql"

(* Only the server can decide if the id is free. A roster cannot see
   groups without members or a creation racing this request. *)
let mutation = {|
mutation TuiCreateKeeperGroup(
  $id: String!, $name: String!, $description: String!,
  $instructions: String!, $goals: [String!]!
) {
  saveKeeperGroup(
    id: $id, name: $name, description: $description,
    instructions: $instructions, goals: $goals, createOnly: true
  ) {
    __typename
    ... on SaveKeeperGroupSuccess { group { id } }
    ... on KeeperGroupValidationFailure { reason }
  }
}
|}

let encode creation =
  let variables =
    `Assoc
      [ "id", `String creation.id;
        "name", `String creation.name;
        "description", `String creation.description;
        "instructions", `String creation.instructions;
        "goals", `List (List.map (fun id -> `String id) creation.goals) ]
  in
  `Assoc [ "query", `String mutation; "variables", variables ]

let decode ~expected_id json =
  let open Json_decode_fields in
  let* data = Planning_graphql_normalize.extract_data json in
  let* saved = required_object_field data "saveKeeperGroup" in
  let* kind = required_string_field saved "__typename" in
  match kind with
  | "SaveKeeperGroupSuccess" ->
      let* group = required_object_field saved "group" in
      let* id = required_string_field group "id" in
      if String.equal expected_id id then Ok Created
      else Error "saveKeeperGroup confirmed a different group"
  | "KeeperGroupValidationFailure" ->
      let+ reason = Wire_common.required_nonblank_string saved "reason" in
      Refused reason
  | other -> Error (Printf.sprintf "unknown saveKeeperGroup result %S" other)
