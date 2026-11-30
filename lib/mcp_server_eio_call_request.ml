(** Pure admission for MCP [tools/call] parameters. *)

type t =
  { requested_name : string
  ; arguments : Yojson.Safe.t
  ; request_state : string option
  ; input_responses : Yojson.Safe.t option
  }

type error =
  | Missing_params
  | Expected_object
  | Name_must_be_string
  | Name_must_be_nonempty
  | Name_has_surrounding_whitespace
  | Duplicate_name
  | Arguments_must_be_object of string
  | Duplicate_arguments of string
  | Request_state_must_be_string
  | Duplicate_request_state
  | Input_responses_must_be_object
  | Duplicate_input_responses

type field =
  | Absent
  | Present of Yojson.Safe.t
  | Duplicate

let field name fields =
  match List.filter_map (fun (key, value) -> if String.equal key name then Some value else None) fields with
  | [] -> Absent
  | [ value ] -> Present value
  | _ :: _ :: _ -> Duplicate
;;

let decode = function
  | None -> Error Missing_params
  | Some (`Assoc fields) ->
    (match field "name" fields with
     | Absent -> Error Name_must_be_string
     | Duplicate -> Error Duplicate_name
     | Present (`String requested_name) ->
       let canonical_name = String.trim requested_name in
       if String.equal canonical_name ""
       then Error Name_must_be_nonempty
       else if not (String.equal canonical_name requested_name)
       then Error Name_has_surrounding_whitespace
       else (
         let arguments =
           match field "arguments" fields with
           | Absent -> Ok (`Assoc [])
           | Duplicate -> Error (Duplicate_arguments requested_name)
           | Present (`Assoc _ as arguments) -> Ok arguments
           | Present
               (`Null
               | `Bool _
               | `Int _
               | `Intlit _
               | `Float _
               | `String _
               | `List _) ->
               Error (Arguments_must_be_object requested_name)
         in
         let request_state =
           match field "requestState" fields with
           | Absent -> Ok None
           | Duplicate -> Error Duplicate_request_state
           | Present (`String state) -> Ok (Some state)
           | Present
               (`Null
               | `Bool _
               | `Int _
               | `Intlit _
               | `Float _
               | `Assoc _
               | `List _) ->
               Error Request_state_must_be_string
         in
         let input_responses =
           match field "inputResponses" fields with
           | Absent -> Ok None
           | Duplicate -> Error Duplicate_input_responses
           | Present ((`Assoc _) as responses) -> Ok (Some responses)
           | Present
               (`Null
               | `Bool _
               | `Int _
               | `Intlit _
               | `Float _
               | `String _
               | `List _) ->
               Error Input_responses_must_be_object
         in
         match arguments, request_state, input_responses with
         | Ok arguments, Ok request_state, Ok input_responses ->
             Ok { requested_name; arguments; request_state; input_responses }
         | Error (Duplicate_arguments _ | Arguments_must_be_object _) as error, _, _
         | _, Error (Duplicate_request_state | Request_state_must_be_string) as error, _
         | _, _, Error (Duplicate_input_responses | Input_responses_must_be_object) as error ->
             error)
     | Present
         (`Null
         | `Bool _
         | `Int _
         | `Intlit _
         | `Float _
         | `Assoc _
         | `List _)
       -> Error Name_must_be_string)
  | Some
      (`Null
      | `Bool _
      | `Int _
      | `Intlit _
      | `Float _
      | `String _
      | `List _) ->
    Error Expected_object
;;

let requested_name (request : t) = request.requested_name
let arguments (request : t) = request.arguments
let request_state (request : t) = request.request_state
let input_responses (request : t) = request.input_responses

let error_message = function
  | Missing_params -> "Missing params"
  | Expected_object -> "Invalid params: expected object"
  | Name_must_be_string -> "Invalid params: name must be a string"
  | Name_must_be_nonempty -> "Invalid params: name must be a non-empty string"
  | Name_has_surrounding_whitespace ->
    "Invalid params: name must not contain surrounding whitespace"
  | Duplicate_name -> "Invalid params: duplicate name field"
  | Arguments_must_be_object _ -> "Invalid params: arguments must be an object"
  | Duplicate_arguments _ -> "Invalid params: duplicate arguments field"
  | Request_state_must_be_string ->
    "Invalid params: requestState must be a string"
  | Duplicate_request_state ->
    "Invalid params: duplicate requestState field"
  | Input_responses_must_be_object ->
    "Invalid params: inputResponses must be an object"
  | Duplicate_input_responses ->
    "Invalid params: duplicate inputResponses field"
;;

let error_requested_name = function
  | Arguments_must_be_object requested_name
  | Duplicate_arguments requested_name -> Some requested_name
  | Missing_params
  | Expected_object
  | Name_must_be_string
  | Name_must_be_nonempty
  | Name_has_surrounding_whitespace
  | Duplicate_name
  | Request_state_must_be_string
  | Duplicate_request_state
  | Input_responses_must_be_object
  | Duplicate_input_responses -> None
;;
