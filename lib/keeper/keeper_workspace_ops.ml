(* Grep operation handler.

   The Grep tool (tool_search_files) is ripgrep pattern search only.
   Read opens files. Execute lists directories and runs find or Git.
   The rg search implementation lives in
   Keeper_workspace_read_ops. *)

open Keeper_meta_contract

(* TEL-OK: handler rename only. *)
let handle_tool_search_files_with_read_authority
      ~read_authority
      ~(turn_sandbox_factory : Keeper_sandbox_factory.t option)
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(args : Yojson.Safe.t)
  =
  let raw_path = Safe_ops.json_string ~default:"" "path" args |> String.trim in
  (* tool_search_files is rg-only. A present non-rg op must fail closed
     BEFORE rg-specific argument validation, so the requested operation is
     preserved in the error instead of being silently reclassified as rg
     (boundary contract: #22334 review). *)
  let requested_op = Safe_ops.json_string_opt "op" args in
  match requested_op with
  | None | Some "" | Some "rg" ->
    Keeper_workspace_read_ops.try_handle_with_authority ~read_authority ~turn_sandbox_factory ~config ~meta
      ~args ~raw_path
  | Some other ->
    (* Fail closed: preserve the caller-requested op in both the echoed
       [op] field and the error message so policy/audit see the real
       request, never a silent rewrite to rg. *)
    Keeper_tool_execution.failure
      ~class_:Tool_result.Policy_rejection
      (Yojson.Safe.to_string
         (`Assoc
             [ "ok", `Bool false
             ; "op", `String other
             ; ( "error"
               , `String
                   (Printf.sprintf
                      "tool_search_files does not support op %S. Use Grep for a pattern, \
                       Read for file contents and Execute for directory listings or Git."
                      other) )
             ]))
;;

let handle_tool_search_files_with_outcome ~turn_sandbox_factory ~config ~meta ~args =
  handle_tool_search_files_with_read_authority ~read_authority:None ~turn_sandbox_factory ~config ~meta ~args

let handle_tool_search_files_with_authority ~read_authority ~turn_sandbox_factory ~config ~meta ~args =
  handle_tool_search_files_with_read_authority ~read_authority:(Some read_authority) ~turn_sandbox_factory ~config ~meta ~args

let handle_tool_search_files ~turn_sandbox_factory ~config ~meta ~args =
  (handle_tool_search_files_with_outcome
     ~turn_sandbox_factory
     ~config
     ~meta
     ~args).raw_output
;;
