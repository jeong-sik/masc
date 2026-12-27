open Masc_tui_core

let info ~now say m = (Model.with_toast ~now ~level:Model.Toast_info say m, [])
let warn ~now say m = (Model.with_toast ~now ~level:Model.Toast_warning say m, [])
let denied ~now reason m = warn ~now (Rbac.deny_reason_say reason) m

let if_allowed ~now access (m : Model.t) act =
  match Rbac.decide m.auth_session access with
  | Rbac.Allowed -> act m
  | Rbac.Denied reason -> denied ~now reason m
