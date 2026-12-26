open Masc

(** Simple substring check — avoids Astring dependency. *)
let string_contains haystack needle =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  if nlen > hlen then false
  else
    let found = ref false in
    for i = 0 to hlen - nlen do
      if not !found && String.sub haystack i nlen = needle then found := true
    done;
    !found

(** Build a JSON Schema object with given properties and required list. *)
let make_schema ?(required = []) (props : (string * string) list) : Yojson.Safe.t =
  let prop_entries =
    List.map (fun (name, type_str) ->
      (name, `Assoc [("type", `String type_str)])
    ) props
  in
  `Assoc [
    ("type", `String "object");
    ("properties", `Assoc prop_entries);
    ("required", `List (List.map (fun s -> `String s) required));
  ]

let find_schema_exn name schemas =
  match List.find_opt (fun (schema : Masc_domain.tool_schema) -> String.equal schema.name name) schemas with
  | Some schema -> schema.input_schema
  | None -> failwith ("missing schema: " ^ name)

let masc_transition_schema =
  find_schema_exn "masc_transition" Task.Schemas.schemas

let keeper_model_board_post_schema =
  find_schema_exn
    "masc_board_post"
    (Keeper_tool_descriptor.model_visible_schemas ())

let keeper_model_board_post_get_schema =
  find_schema_exn
    "masc_board_post_get"
    (Keeper_tool_descriptor.model_visible_schemas ())

let tool_execute_schema =
  find_schema_exn "tool_execute" Config.raw_all_tool_schemas

let tool_execute_argv_form args =
  match Keeper_tool_execute_typed_input.of_json args with
  | Ok { source = Argv (program :: arguments); _ } -> program, arguments
  | Ok { source = Argv []; _ } -> Alcotest.fail "expected non-empty argv"
  | Ok { source = Command _; _ } -> Alcotest.fail "expected the argv form"
  | Error msg ->
    Alcotest.failf "expected typed tool_execute parse to pass, got %s" msg

(* One binding for the two tests below, which reach the same producer by
   different routes (validate_args directly, and the registered pre-hook).
   Hand-copying the sentence into both would make a wording change at
   lib/tool_input_contract/tool_input_contract.ml a two-site edit in one file. *)
let retired_alias_rejection_message =
  "Tool 'masc_transition' received retired transition alias field(s): note, \
   to; use action and notes"
;;

(* A Keeper's call of a tool registered with [schema]: the arguments the tool
   received, or the refusal that kept it from running. *)
let call_registered ~schema ~tool_name ~args =
  Tool_dispatch.clear_hooks ();
  let schema : Masc_domain.tool_schema =
    { name = tool_name; description = "test"; input_schema = schema }
  in
  Tool_dispatch.publish ~schema ~tag:Mod_misc ~binding:Tag_dispatch;
  Tool_input_validation.register_pre_hook ();
  let received = ref None in
  let result =
    Tool_dispatch.guarded_keeper_dispatch
      ~route:(Result.get_ok (Tool_dispatch.resolve ~name:tool_name))
      ~args
      ~before_handler:(fun ~name:_ -> None)
      ~tag_handler:(fun ~name ~args ->
        received := Some args;
        Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ~data:args ())
  in
  Option.to_result !received ~none:result

let received ~schema ~tool_name ~args =
  match call_registered ~schema ~tool_name ~args with
  | Ok received -> received
  | Error refusal -> Alcotest.failf "%s refused: %s" tool_name (Tool_result.message refusal)

let refusal ~schema ~tool_name ~args =
  match call_registered ~schema ~tool_name ~args with
  | Error refusal -> refusal
  | Ok received ->
    Alcotest.failf "%s ran with %s" tool_name (Yojson.Safe.to_string received)
