let path = "/api/v1/runtime/models/logins/remove"

let body ~service ~login : Yojson.Safe.t =
  `Assoc [ ("service", `String service); ("kept_login", `String login) ]

let claude_code = "claude-code"
let leaves_token ~service = String.equal service claude_code
