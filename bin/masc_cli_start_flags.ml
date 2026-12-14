(* The [masc start] flags that [masc restart] and the terminal's supervisor
   (RFC-0470 §4.2) hand on to the server they start. One spelling each, so
   the flag a command passes is the flag [masc start] parses. *)
let accept_store_quarantine = "accept-store-quarantine"
let wait_for_previous_owner = "wait-for-previous-owner"

(* A flag name as it stands in an argument vector. *)
let argument name = "--" ^ name
