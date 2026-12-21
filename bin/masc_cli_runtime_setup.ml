module Batch = Runtime_setup_batch
open Result.Syntax
let report_refusal ?(runtime_id = `Null) ?(evidence = []) kind message =
  let fields =
    [ "schema", `String "masc.runtime_setup_error.v1"
    ; "kind", `String kind
    ; "runtime_id", runtime_id
    ; "error", `String message
    ] @ evidence
  in
  print_endline (Yojson.Safe.to_string (`Assoc fields));
  1

let report = function
  | Ok json -> print_endline (Yojson.Safe.to_string json); 0
  | Error error ->
    let child completion =
      [ "child_completion", Masc.Exec_core.process_completion_to_json completion ]
    in
    let refusal kind = kind, `Null, [] in
    let kind, runtime_id, evidence = match error with
      | Batch.Verification_failed { runtime_id; code; message; detail } ->
        "verification_failed", `String runtime_id,
        [ "failure", `Assoc [
            "code", `String code; "message", `String message;
            ("detail", match detail with None -> `Null | Some detail -> `String detail)] ]
      | Verification_unreadable { runtime_id; completion; _ } ->
        "verification_unreadable", `String runtime_id, child completion
      | Validation_failed { completion; _ } ->
        "validation_failed", `Null, child completion
      | Changed_configuration -> refusal "changed_configuration"
      | Invalid_selection -> refusal "invalid_selection"
      | Invalid_configuration -> refusal "invalid_configuration"
      | Configuration_unavailable -> refusal "configuration_unavailable"
      | Model_conflict _ -> refusal "model_conflict"
      | Child_not_started _ -> refusal "child_not_started"
      | Commit_refused _ -> refusal "commit_refused"
      | Write_failed _ -> refusal "write_failed"
      | Lock_unavailable -> refusal "lock_unavailable"
      | Commit_unobserved _ -> refusal "commit_unobserved"
    in
    let evidence = match Batch.error_detail error with
      | None -> evidence
      | Some detail -> evidence @ [ "detail", `String detail ]
    in
    report_refusal ~runtime_id ~evidence kind (Batch.error_message error)

let report_server_refusal = report_refusal "server_refused"

let with_catalog run =
  match Runtime_model_catalog_boot.select_standalone () with
  | Ok _ -> run ()
  | Error message -> report_refusal "catalog_unavailable" message

let read_json path =
  try Ok (Yojson.Safe.from_file path)
  with Sys_error _ | Yojson.Json_error _ -> Error Batch.Invalid_selection

let render_selected ~base_path ~spec_path =
  report (let* json = read_json spec_path in
    let* spec = Runtime_setup_spec.of_json json
      |> Result.map_error (fun _ -> Batch.Invalid_selection) in
    let* spec = match base_path with
      | None -> Ok spec
      | Some base_path ->
        Eio_main.run (fun _ -> Eio.Switch.run (fun _ ->
          let* _, observation = Batch.observe_inventory ~base_path in
          let* config = Runtime_toml.parse_string observation.source_text
            |> Result.map_error (fun _ -> Batch.Invalid_configuration) in
          Runtime_setup_spec.resolve_provider spec config.providers
          |> Result.map_error (fun _ -> Batch.Invalid_selection))) in
    Ok (Runtime_setup_spec.render_json (Runtime_setup_spec.render spec)))

let inventory_of_text ~revision text =
  let* config = Runtime_toml.parse_string text
    |> Result.map_error (fun _ -> Batch.Invalid_configuration) in
  match Runtime_wizard_inventory.to_json ~include_credential_references:true config with
  | `Assoc fields -> Ok (`Assoc (("setup_revision", `String (Batch.revision_to_string revision)) :: fields))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Error Batch.Invalid_configuration

(* The inventory is read from the writer the save will go to, so the revision
   it hands out is the one runtime-setup-batch compares (RFC-0482 §3.2). *)
let inventory_selected ~base_path ~port =
  let locally () =
    report (let* revision, observation = Batch.observe_inventory ~base_path in
      inventory_of_text ~revision observation.source_text)
  in
  match Unix.realpath base_path with
  | exception Unix.Unix_error _ -> locally ()
  | real_base_path ->
    let route =
      Masc_cli_runtime_config_remote.with_client (fun ~clock ->
        match Masc_cli_runtime_config_remote.find ~clock ~base_path:real_base_path ~port with
        | Error message -> `Refused message
        | Ok Masc_cli_runtime_config_remote.No_server -> `Local
        | Ok (Masc_cli_runtime_config_remote.Running_server server) ->
          (match Masc_cli_runtime_config_remote.fetch ~clock server with
           | Error message -> `Refused message
           | Ok source ->
             let text = source.Masc_cli_runtime_config_remote.text in
             `Read (inventory_of_text ~revision:(Batch.revision_of_text text) text)))
    in
    match route with
    | `Local -> locally ()
    | `Refused message -> report_server_refusal message
    | `Read result -> report result

type request = {
  revision : Batch.revision;
  specs : Runtime_setup_spec.t list;
  runtime_ids : string list;
  default_runtime_id : string;
  verify : bool;
}

let parse_request = function
  | `Assoc fields when
      List.sort String.compare (List.map fst fields) =
        ["connections"; "default_runtime_id"; "expected_revision"; "runtime_ids"; "verify"] ->
    let field key = List.assoc key fields in
    (match field "connections", field "runtime_ids", field "default_runtime_id",
           field "expected_revision", field "verify" with
     | `List specs, `List ids, `String default_runtime_id, `String revision, `Bool verify ->
       let* revision = Batch.revision_of_string revision in
       let rec parse_specs = function
         | [] -> Ok []
         | spec :: rest ->
           let* spec = Runtime_setup_spec.of_json spec
             |> Result.map_error (fun _ -> Batch.Invalid_selection) in
           let* rest = parse_specs rest in Ok (spec :: rest) in
       let rec parse_ids = function
         | [] -> Ok []
         | `String id :: rest -> let* rest = parse_ids rest in Ok (id :: rest)
         | _ -> Error Batch.Invalid_selection in
       let* specs = parse_specs specs in
       let* runtime_ids = parse_ids ids in
       Ok {revision; specs; runtime_ids; default_runtime_id; verify}
     | _ -> Error Batch.Invalid_selection)
  | _ -> Error Batch.Invalid_selection

let configure_selected ~base_path ~port ~request_path =
  match
    let* json = read_json request_path in
    parse_request json
  with
  | Error error -> report (Error error)
  | Ok request ->
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      Eio_context.set_env env;
      Eio_context.set_switch sw;
      Eio_context.set_net (Eio.Stdenv.net env);
      Eio_context.set_clock (Eio.Stdenv.clock env);
      let clock = Eio.Stdenv.clock env in
      (* With no process holding the workspace lease, the command is the
         writer: then nothing else writes the file and no reader is waiting. *)
      let locally () =
        report
          (Batch.configure ~binary:Sys.executable_name ~base_path
             ~expected_revision:request.revision ~specs:request.specs
             ~runtime_ids:request.runtime_ids ~default_runtime_id:request.default_runtime_id
             ~verify:request.verify ()
           |> Result.map Batch.receipt_json)
      in
      let route =
        match Unix.realpath base_path with
        | exception Unix.Unix_error _ -> `Local
        | real_base_path ->
          Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
            match
              Masc_cli_runtime_config_remote.find ~clock ~base_path:real_base_path ~port
            with
            | Error message -> `Refused message
            | Ok Masc_cli_runtime_config_remote.No_server -> `Local
            | Ok (Masc_cli_runtime_config_remote.Running_server server) ->
              (* RFC-0482 §3.2: the running server is the writer. The save
                 is decided against its text and staged here; only the
                 publication goes to it. *)
              (match Masc_cli_runtime_config_remote.fetch ~clock server with
               | Error message -> `Refused message
               | Ok source ->
                 `Through_server
                   (Batch.configure_text ~binary:Sys.executable_name
                      ~original_text:source.Masc_cli_runtime_config_remote.text
                      ~expected_revision:request.revision ~specs:request.specs
                      ~runtime_ids:request.runtime_ids ~default_runtime_id:request.default_runtime_id
                      ~verify:request.verify
                      ~commit:(fun text ->
                        Masc_cli_runtime_config_remote.publish_setup_text ~clock server source ~text)
                      ())))
      in
      match route with
      | `Local -> locally ()
      | `Refused message -> report_server_refusal message
      | `Through_server result -> report (Result.map Batch.receipt_json result)))

let render ~base_path ~spec_path =
  with_catalog (fun () -> render_selected ~base_path ~spec_path)

let inventory ~base_path ~port =
  with_catalog (fun () -> inventory_selected ~base_path ~port)

let configure ~base_path ~port ~request_path =
  with_catalog (fun () -> configure_selected ~base_path ~port ~request_path)
