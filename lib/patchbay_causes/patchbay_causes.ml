type cable_visit = { patch_id : string; cable_id : string; recipient : string } [@@deriving yojson, show]
type causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list } [@@deriving yojson, show]
let text s = String.trim s <> ""
let unique values = List.compare_lengths values (List.sort_uniq Stdlib.compare values) = 0
let valid_root root =
  text root.root_event_id && text root.revision_digest && unique root.visits
  && List.for_all (fun v -> Result.is_ok (Patchbay_first_class.validate_slug v.patch_id)
                    && text v.cable_id && text v.recipient) root.visits
let roots_to_yojson roots = `List (List.map causal_root_to_yojson roots)
let roots_of_yojson = function
  | `List rows ->
      let rec loop acc = function
        | [] -> if unique acc then Ok (List.rev acc) else Error "duplicate causal root"
        | raw :: rest ->
            (match causal_root_of_yojson raw with
             | Ok root when valid_root root -> loop (root :: acc) rest
             | Ok _ -> Error "invalid cable visit or causal root identity"
             | Error detail -> Error detail) in
      loop [] rows
  | _ -> Error "causal roots must be an array"

