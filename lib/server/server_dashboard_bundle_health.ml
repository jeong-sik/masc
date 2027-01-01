(* See the interface. *)

let page = "index.html"

let unreadable_reason ~file : Web_dashboard.asset_load_error -> string = function
  | Web_dashboard.Asset_not_manifested ->
    Printf.sprintf "the dashboard bundle of this server holds no %s" file
  | Web_dashboard.Asset_build_unavailable -> "this launch has no dashboard bundle"
  | Web_dashboard.Asset_binding_invalid (_ : Build_identity.dashboard_asset_invalid_reason) ->
    "the dashboard bundle bound to this launch is not valid"
  | Web_dashboard.Asset_installed_invalid (_ : Installed_dashboard.error) ->
    "the installed dashboard bundle is not valid"
  | Web_dashboard.Asset_exact_read_failed detail -> detail
;;

let unreadable_kind : Web_dashboard.asset_load_error -> string = function
  | Web_dashboard.Asset_not_manifested -> "not_manifested"
  | Web_dashboard.Asset_build_unavailable -> "build_unavailable"
  | Web_dashboard.Asset_binding_invalid _ -> "binding_invalid"
  | Web_dashboard.Asset_installed_invalid _ -> "installed_invalid"
  | Web_dashboard.Asset_exact_read_failed _ -> "exact_read_failed"
;;

let unreadable () =
  match Web_dashboard.load_dashboard_asset page with
  | Ok (_ : Web_dashboard.loaded_asset) -> None
  | Error error -> Some (unreadable_reason ~file:page error)
;;

(** The section for one bundle read. A bundle that cannot be read is an
    operator action wherever the launch is: the read goes through the
    launch assets root, so a launch whose provenance carries no dashboard
    assets ([Asset_build_unavailable]) or with an unbuilt dashboard is a
    broken install that cannot answer the console page. *)
let to_yojson = function
  | Ok _ ->
    `Assoc
      [ "status", `String "ok"
      ; "operator_action_required", `Bool false
      ; "reason_kind", `Null
      ; "status_reasons", `List []
      ]
  | Error error ->
    `Assoc
      [ "status", `String "unavailable"
      ; "operator_action_required", `Bool true
      ; "reason_kind", `String (unreadable_kind error)
      ; "status_reasons", `List [ `String (unreadable_reason ~file:page error) ]
      ; "operator_action_reasons", `List [ `String (unreadable_reason ~file:page error) ]
      ]
;;
