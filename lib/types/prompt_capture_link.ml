type t =
  | Legacy_prompt_link
  | No_prompt_receipt
  | Prompt_receipt of Agent_core_sha256.t

let of_receipt = function
  | None -> No_prompt_receipt
  | Some id -> Prompt_receipt id
;;

let fields = function
  | Legacy_prompt_link -> []
  | No_prompt_receipt -> [ "prompt_capture_id", `Null ]
  | Prompt_receipt id -> [ "prompt_capture_id", `String (Agent_core_sha256.to_hex id) ]
;;

let of_json = function
  | `Null -> Ok No_prompt_receipt
  | `String raw ->
    (match Agent_core_sha256.of_hex raw with
     | Ok id when String.equal (Agent_core_sha256.to_hex id) raw -> Ok (Prompt_receipt id)
     | Ok _ | Error _ -> Error "invalid prompt capture id")
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    Error "prompt capture id must be null or a SHA-256 digest"
;;
