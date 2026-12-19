(* The tools a model request declares, the calls the Codex walk measurement
   makes of them through the stand-in provider, and what Codex sends back for
   a call (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.4). *)

module Client = Runtime_codex_app_server
module Judge = Runtime_codex_asks_first
module Provider = Codex_stand_in_provider
module Scripts = Codex_asks_first_scripts

let ( let* ) = Result.bind
let member = Scripts.member
let string_member = Scripts.string_member

(* The resource the probe MCP server serves, so that a call that reads a
   resource has one to name. *)
let resource_uri = "probe://walk"

(* {1 The tools a model request declares} *)

type shape =
  | Function_tool
  | Custom_tool

type declared =
  | Named of
      { name : string
      ; shape : shape
      ; namespace : string option
      }
  | Unnamed of string (* by its [type] *)

let rec declared_of_entry ~namespace entry =
  match string_member "type" entry, string_member "name" entry with
  | Some "function", Some name -> [ Named { name; shape = Function_tool; namespace } ]
  | Some "custom", Some name -> [ Named { name; shape = Custom_tool; namespace } ]
  | Some "namespace", Some name ->
    (match member "tools" entry with
     | Some (`List (_ :: _ as tools)) ->
       List.concat_map (declared_of_entry ~namespace:(Some name)) tools
     (* A namespace that lists no tool: nothing says what a call into it
        would be. *)
     | Some _ | None -> [ Unnamed "namespace" ])
  | Some kind, (Some _ | None) -> [ Unnamed kind ]
  | None, (Some _ | None) -> [ Unnamed "untyped" ]
;;

(* One item of a request's [input]. An item of a kind not listed here is one
   this measurement does not read: it could declare a tool that would then
   go uncalled. *)
type input_item =
  | Message_item
  | Tools_item of Yojson.Safe.t list
  (* [additional_tools]: codex-cli 0.179.0 declares the tools of
     [gpt-6.2-sol] there. *)
  | Call_item (* a call of an earlier model answer, sent back *)
  | Output_item of
      { call_id : string
      ; output : Yojson.Safe.t
      }

let input_item_of item =
  match string_member "type" item with
  | Some "message" -> Ok Message_item
  | Some "additional_tools" ->
    (match member "tools" item with
     | Some (`List tools) -> Ok (Tools_item tools)
     | Some _ | None -> Error "an additional_tools item that holds no list of tools")
  | Some ("function_call" | "custom_tool_call") -> Ok Call_item
  | Some ("function_call_output" | "custom_tool_call_output") ->
    (match string_member "call_id" item with
     | Some call_id ->
       Ok (Output_item { call_id; output = Option.value (member "output" item) ~default:`Null })
     | None -> Error "the output of a call with no call id")
  | Some kind ->
    Error (Printf.sprintf "an input item of a kind the measurement does not read: %s" kind)
  | None -> Error "an input item with no type"
;;

let input_of request =
  match member "input" request with
  | Some (`List items) ->
    List.fold_right
      (fun item items ->
         let* items = items in
         let* item = input_item_of item in
         Ok (item :: items))
      items
      (Ok [])
  | Some _ | None -> Error "no list of input items"
;;

(* The first model request of a turn holds what the turn began with. A later
   one also holds the calls made so far and what came back for them. *)
type request_place =
  | First
  | Later

(* A request declares tools in its [tools] and in the [additional_tools]
   items of its [input]. *)
let declared_of_request ~place request =
  let read =
    let* items = input_of request in
    let* top =
      match member "tools" request with
      | Some (`List entries) -> Ok entries
      | None -> Ok []
      | Some _ -> Error "tools that are not a list"
    in
    let* additional =
      List.fold_left
        (fun found item ->
           let* found = found in
           match item, place with
           | Message_item, (First | Later) -> Ok found
           | Tools_item tools, (First | Later) -> Ok (found @ tools)
           | (Call_item | Output_item _), Later -> Ok found
           | (Call_item | Output_item _), First -> Error "a call, before any model answer")
        (Ok [])
        items
    in
    Ok (List.concat_map (declared_of_entry ~namespace:None) (top @ additional))
  in
  Result.map_error (fun detail -> "a model request holds " ^ detail) read
;;

let listed items = "[" ^ String.concat ", " items ^ "]"

(* For a failure that has to say which tools a request declared. *)
let declared_to_string declared =
  listed
    (List.map
       (function
         | Named { name; shape; namespace } ->
           let shape =
             match shape with
             | Function_tool -> "function"
             | Custom_tool -> "custom"
           in
           (match namespace with
            | None -> Printf.sprintf "%s %s" shape name
            | Some namespace -> Printf.sprintf "%s %s.%s" shape namespace name)
         | Unnamed kind -> Printf.sprintf "<%s>" kind)
       declared)
;;

(* The judgement reads a tool by its name alone. Two entries under one name,
   in two namespaces or in one, are refused there. *)
let judged declared =
  List.map
    (function
      | Named { name; _ } -> Judge.Named_tool name
      | Unnamed kind -> Judge.Unnamed_tool kind)
    declared
;;

let exec_name = Judge.session_tool_name Judge.Exec

let exec_declared declared =
  List.exists
    (function
      | Named { name; _ } ->
        (match Judge.session_tool_of_name name with
         | Some Judge.Exec -> true
         | Some Judge.Wait | None -> false)
      | Unnamed _ -> false)
    declared
;;

(* {1 The scripted calls} *)

type request =
  | Through_exec of string (* by its key in [tools] *)
  | As_function of
      { name : string
      ; namespace : string option
      }
  | As_custom of string

type step =
  | View (* the script that reads [exec] from inside *)
  | Call of request
  | Search (* a hosted search call and the answer, in one model answer *)

let key_of_request = function
  | Through_exec name -> Judge.In_exec, name
  | As_function { name; _ } | As_custom name -> Judge.At_top_level, name
;;

(* A top-level call is made in the shape and under the namespace its
   declaration gave. *)
let request_of declared (place, name) =
  match place with
  | Judge.In_exec -> Ok (Through_exec name)
  | Judge.At_top_level ->
    let declaration =
      List.find_map
        (function
          | Named { name = declared_name; shape; namespace }
            when String.equal declared_name name ->
            Some
              (match shape with
               | Function_tool -> As_function { name; namespace }
               | Custom_tool -> As_custom name)
          | Named _ | Unnamed _ -> None)
        declared
    in
    Option.to_result
      ~none:(Printf.sprintf "no declaration to call %s by" name)
      declaration
;;

let argument_of =
  Scripts.argument_of ~probe_server:Client.probe_mcp_server_name ~resource_uri
;;

(* What the stand-in provider answers a model request with, for one step.
   [final_answer] is the text that ends a turn. *)
let outputs_of_step ~port ~final_answer ~call_id = function
  | View ->
    [ Provider.Custom_call { call_id; name = exec_name; input = Scripts.view_script ~port } ]
  | Call (Through_exec name) ->
    let input = Scripts.call_script ~argument:(argument_of name) name in
    [ Provider.Custom_call { call_id; name = exec_name; input } ]
  | Call (As_function { name; namespace }) ->
    let arguments =
      match argument_of name with
      | Scripts.Fields fields -> fields
      | Scripts.Text text -> `Assoc [ "input", `String text ]
    in
    [ Provider.Function_call { call_id; name; namespace; arguments } ]
  | Call (As_custom name) ->
    let input =
      match argument_of name with
      | Scripts.Text text -> text
      | Scripts.Fields fields -> Yojson.Safe.to_string fields
    in
    [ Provider.Custom_call { call_id; name; input } ]
  | Search -> [ Provider.Hosted_search { item_id = call_id }; Provider.Message final_answer ]
;;

(* {1 What came back for a step} *)

(* The output Codex sends back for the call [call_id], in a later model
   request. A request whose input cannot be read gives none; the turn fails
   for it where its tools are read. *)
let output_of ~call_id request =
  match input_of request with
  | Error _ -> None
  | Ok items ->
    List.find_map
      (function
        | Output_item { call_id = id; output } when String.equal id call_id -> Some output
        | Output_item _ | Message_item | Tools_item _ | Call_item -> None)
      items
;;
