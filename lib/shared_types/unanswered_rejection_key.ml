type t =
  | Verification_id
  | Authority
  | Committed_at
  | Delivery

let to_string = function
  | Verification_id -> "verification_id"
  | Authority -> "authority"
  | Committed_at -> "committed_at"
  | Delivery -> "delivery"
