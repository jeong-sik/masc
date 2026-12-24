module Laws = Runtime_standing_laws

let state : Laws.state -> string = function
  | Blocked_account -> "BLOCKED_ACCOUNT"
  | Deferred -> "DEFERRED"
  | Blocked -> "BLOCKED"
  | Verified -> "VERIFIED"
  | Unverified -> "UNVERIFIED"

let cause : Laws.cause -> string = function
  | Cause_rate -> "RATE"
  | Cause_window -> "WINDOW"
  | Cause_payment -> "PAYMENT"
  | Cause_credential -> "CREDENTIAL"
  | Cause_provider -> "PROVIDER"
  | Cause_connection -> "CONNECTION"
  | Cause_request -> "REQUEST"
  | Cause_key_missing -> "KEY_MISSING"
  | Cause_program_missing -> "PROGRAM_MISSING"

let until_by : Laws.until_by -> string = function
  | By_provider -> "PROVIDER"
  | By_masc -> "MASC"

let named word values name =
  List.find_opt (fun value -> String.equal (word value) name) values

let state_named = named state Laws.all_states
let cause_named = named cause Laws.all_causes
let until_by_named = named until_by Laws.all_until_bys
