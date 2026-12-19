type t =
  | Count
  | Tokens
  | Pixels
  | Bytes
  | Kibibytes
  | Seconds
  | Seconds_between
  | Days
  | Per_second
  | Multiple
  | Percent
  | Plain
[@@deriving enumerate]

let to_wire = function
  | Count -> "count"
  | Tokens -> "tokens"
  | Pixels -> "pixels"
  | Bytes -> "bytes"
  | Kibibytes -> "kibibytes"
  | Seconds -> "seconds"
  | Seconds_between -> "seconds_between"
  | Days -> "days"
  | Per_second -> "per_second"
  | Multiple -> "multiple"
  | Percent -> "percent"
  | Plain -> "plain"
