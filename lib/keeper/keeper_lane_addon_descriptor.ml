(* Ephemeron keys retain neither unowned export data nor turn descriptors. The
   mutex protects only non-yielding ephemeron-table operations across domains. *)
module Export_key = struct
  type t = Lane_addon_tool_export.t
  let equal left right = left == right
  let hash export = Hashtbl.hash
      (export.Lane_addon_tool_export.instance_id,export.tool.Mcp_protocol.Mcp_types.name)
end

module Descriptors = Ephemeron.K1.Make (Export_key)
let descriptors : Keeper_tool_descriptor.t Descriptors.t = Descriptors.create 0
let descriptors_mutex = Mutex.create ()
let with_descriptors f =
  Mutex.lock descriptors_mutex;
  Fun.protect ~finally:(fun () -> Mutex.unlock descriptors_mutex) f

(** Dynamic descriptors carry a frozen owner/schema export. Runtime dispatch
    revalidates that generation instead of resolving by a Tool name alone. *)
let make (export : Lane_addon_tool_export.t) : Keeper_tool_descriptor.t =
  let open Keeper_tool_descriptor in
  let tool = export.tool in
  let id = "lane-addon:" ^ Agent_core_sha256.(to_hex (digest_string
    (Yojson.Safe.to_string (`List [`String export.instance_id; `String tool.name])))) in
  (* The mark of a stored file is for masc. A provider may refuse a whole request
     for one word of a schema that it does not know, so what a model reads of a
     marked tool goes without it. A worker whose marks are wrong was never
     started. *)
  let input_schema =
    match Lane_addon_stored_file.of_input_schema tool.input_schema with
    | Ok (_ :: _, unmarked) -> unmarked
    | Ok ([], (_ : Yojson.Safe.t)) | Error (_ : string) -> tool.input_schema
  in
  let descriptor = { id
  ; capability_id = id
  ; keeper_model_projection = Preferred_public_name
  ; input_schema_source = Descriptor_owned
  ; public_name = tool.name
  ; internal_name = tool.name
  ; description = Option.value ~default:"" tool.description
  ; input_schema
  ; schema_check = check_input_schema ~tool_name:tool.name input_schema
  ; model_output_projection = Tool_output.default_model_projection
  ; execution = Ordinary Serial
  ; policy = { readonly_of_input = (fun _ -> None); readonly_hint = None;
      cwd_scope = None; leaves_masc = true }
  ; executor = In_process
  ; backend = Ocaml_runtime
  ; sandbox = No_sandbox
  ; runtime_handler = Tool_lane_addon export
  ; input_translation = Identity Validate_once_before_translation
  ; receipt_labels = ["descriptor_id", id; "capability_id", id;
      "lane_addon_instance_id", export.instance_id; "runtime_handler", "tool_lane_addon"]
  ; eval_tags = []
  ; examples = []
  }

  in
  descriptor

let create export =
  with_descriptors (fun () ->
    match Descriptors.find_opt descriptors export with
    | Some descriptor -> descriptor
    | None ->
      Descriptors.clean descriptors;
      let descriptor = make export in
      Descriptors.add descriptors export descriptor;
      descriptor)
;;
